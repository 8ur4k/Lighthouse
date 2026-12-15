import Foundation
import Darwin
import CPcap
import WatchtowerKit

private let liveCallback: pcap_handler = { user, hdr, bytes in
    guard let user, let hdr, let bytes else { return }
    Unmanaged<CaptureEngine>.fromOpaque(UnsafeRawPointer(user)).takeUnretainedValue().handle(hdr, bytes)
}

private final class FileCaptureContext {
    let dumper: OpaquePointer
    let pid: Int32?
    var packets = 0
    var bytes = 0
    init(dumper: OpaquePointer, pid: Int32?) {
        self.dumper = dumper
        self.pid = pid
    }
}

private let fileCallback: pcap_handler = { user, hdr, bytes in
    guard let user, let hdr, let bytes else { return }
    let ctx = Unmanaged<FileCaptureContext>.fromOpaque(UnsafeRawPointer(user)).takeUnretainedValue()
    if let want = ctx.pid {
        let b = PacketBytes(p: bytes, count: Int(hdr.pointee.caplen))
        let pid = Int32(bitPattern: b.le32(52) ?? 0)
        let epid = Int32(bitPattern: b.le32(84) ?? 0)
        guard pid == want || epid == want else { return }
    }
    pcap_dump(UnsafeMutablePointer<UInt8>(ctx.dumper), hdr, bytes)
    ctx.packets += 1
    ctx.bytes += Int(hdr.pointee.len)
}

/// Captures on Apple's pktap pseudo-interface (every interface, VPN tunnels included, with the owning
/// process of each packet). In normal operation the kernel filter passes only DNS, TLS ClientHellos
/// and plain-HTTP requests, from which it learns which hostname each remote IP belongs to.
final class CaptureEngine: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var createdInterface: String?
    private var stopRequested = false
    private var finished = DispatchSemaphore(value: 0)
    private var running = false
    private var errorText: String?
    private var watchPids: Set<Int32> = []
    private var filterDirty = false
    private var baseProgram = BPFProgram.normal(snaplen: 2048)
    private var received = 0
    private var parsed = 0
    private var startedAt = Date()

    private var hostByIP: [String: String] = [:]
    private var ipOrder: [String] = []
    private var recentQueries: [String: Double] = [:]
    private var pendingHosts: [JSONValue] = []
    private var pendingDNS: [JSONValue] = []
    private var pendingPackets: [JSONValue] = []
    private var timer: DispatchSourceTimer?
    private let flushQueue = DispatchQueue(label: "wt.capture.flush", qos: .utility)
    private var fileCaptureBusy = false

    var onEvent: ((String, JSONValue) -> Void)?
    var onQueryName: ((String) -> Void)?

    func status() -> (running: Bool, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (running, errorText)
    }

    func host(for ip: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return hostByIP[ip]
    }

    /// The most recent IP → hostname pairs, for clients that connect later.
    func snapshot(limit: Int) -> [JSONValue] {
        lock.lock()
        defer { lock.unlock() }
        return ipOrder.suffix(limit).compactMap { ip -> JSONValue? in
            guard let h = hostByIP[ip] else { return nil }
            return [.string(ip), .string(h), "dns", 0, 0]
        }
    }

    // MARK: Lifecycle

    func start() {
        lock.lock()
        if running { lock.unlock(); return }
        lock.unlock()
        do {
            let (p, ifname) = try Self.openPktap(snaplen: 2048, timeoutMs: 250, bufferMB: 4)
            let dlt = pcap_datalink(p)
            guard dlt == 149 || dlt == 258 else {
                pcap_close(p)
                if let ifname { pcap_cleanup_pktap_interface(ifname) }
                throw HelperFailure("Unexpected link type (\(dlt)); the packets' process info can't be read")
            }
            var program = BPFProgram.normal(snaplen: 2048)
            if let err = BPFProgram.install(p, program) {
                Log.write("capture: kernel filter rejected (\(err)); filtering in user space")
                program = BPFProgram.acceptAll(snaplen: 2048)
                _ = BPFProgram.install(p, program)
            }
            lock.lock()
            handle = p
            createdInterface = ifname
            running = true
            errorText = nil
            stopRequested = false
            baseProgram = program
            received = 0
            parsed = 0
            startedAt = Date()
            finished = DispatchSemaphore(value: 0)
            lock.unlock()
            let t = Thread { [weak self] in self?.loop(p) }
            t.name = "wt.capture"
            t.qualityOfService = .utility
            t.start()
            startTimer()
            Log.write("capture running on \(ifname ?? "pktap") (dlt \(dlt), \(program.count > 1 ? "kernel filter" : "no kernel filter"))")
        } catch {
            let msg = (error as? HelperFailure)?.message ?? error.localizedDescription
            lock.lock()
            errorText = msg
            lock.unlock()
            Log.write("capture failed: \(msg)")
        }
    }

    func stop() {
        lock.lock()
        guard running, let p = handle else { lock.unlock(); return }
        stopRequested = true
        let sem = finished
        lock.unlock()
        pcap_breakloop(p)
        _ = sem.wait(timeout: .now() + 3)
        pcap_close(p)
        lock.lock()
        let ifname = createdInterface
        handle = nil
        createdInterface = nil
        running = false
        lock.unlock()
        if let ifname { pcap_cleanup_pktap_interface(ifname) }
        timer?.cancel()
        timer = nil
    }

    /// Streams every packet of these processes (empty stops it).
    func setWatch(_ pids: Set<Int32>) {
        lock.lock()
        if watchPids != pids {
            let wasWatching = !watchPids.isEmpty
            watchPids = pids
            if wasWatching != !pids.isEmpty { filterDirty = true }
            pendingPackets.removeAll()
        }
        lock.unlock()
    }

    private func loop(_ p: OpaquePointer) {
        let ctx = Unmanaged.passUnretained(self).toOpaque().assumingMemoryBound(to: UInt8.self)
        while true {
            lock.lock()
            let stop = stopRequested
            let dirty = filterDirty
            let watching = !watchPids.isEmpty
            let base = baseProgram
            filterDirty = false
            let silent = received == 0 && base.count > 1 && Date().timeIntervalSince(startedAt) > 25
            lock.unlock()
            if stop { break }
            if silent {
                // Nothing at all passed the kernel filter: the header layout differs from what it expects.
                Log.write("capture: kernel filter passed no packets in 25 s; switching to user-space filtering")
                lock.lock()
                baseProgram = BPFProgram.acceptAll(snaplen: 2048)
                filterDirty = true
                startedAt = Date()
                lock.unlock()
                continue
            }
            if dirty, let err = BPFProgram.install(p, watching ? BPFProgram.acceptAll(snaplen: 2048) : base) {
                Log.write("capture: filter change failed: \(err)")
            }
            let n = pcap_dispatch(p, -1, liveCallback, ctx)
            if n == -1 {
                let msg = String(cString: pcap_geterr(p))
                lock.lock()
                errorText = "Packet capture stopped: \(msg)"
                lock.unlock()
                Log.write("capture error: \(msg)")
                break
            }
        }
        lock.lock()
        running = false
        let sem = finished
        lock.unlock()
        sem.signal()
    }

    // MARK: Packet handling (capture thread)

    fileprivate func handle(_ hdr: UnsafePointer<pcap_pkthdr>, _ bytes: UnsafePointer<UInt8>) {
        let b = PacketBytes(p: bytes, count: Int(hdr.pointee.caplen))
        let pk = PacketParser.parse(b)
        lock.lock()
        received += 1
        if pk != nil { parsed += 1 }
        if received == 500 && parsed == 0 {
            errorText = "Packet headers not recognized (different pktap format); per-process decoding disabled"
            Log.write("capture: 500 packets received, none parsed — unknown pktap header layout")
        }
        lock.unlock()
        guard let pk else { return }
        let ts = Double(hdr.pointee.ts.tv_sec) + Double(hdr.pointee.ts.tv_usec) / 1_000_000
        var info = ""
        var queried: String?
        if pk.proto == 17, pk.sport == 53 || pk.dport == 53, let m = DNS.parse(b, start: pk.payloadStart, end: pk.payloadEnd) {
            if m.response {
                let ips = m.answers.filter { $0.type == 1 || $0.type == 28 }.map(\.value)
                if DNS.interesting(m.name) {
                    for ip in ips { addHost(ip: ip, host: m.name, source: "dns", lport: 0, rport: 0) }
                }
                info = "DNS answer: \(m.name) → \(ips.prefix(2).joined(separator: ", "))\(ips.count > 2 ? " …" : "")"
            } else {
                info = "DNS query: \(DNS.typeName(m.qtype)) \(m.name)"
                if DNS.interesting(m.name) {
                    queried = m.name
                    noteQuery(m, time: ts, packet: pk)
                }
            }
        } else if pk.proto == 6, pk.payloadEnd > pk.payloadStart {
            if let sni = TLSSniffer.serverName(b, start: pk.payloadStart, end: pk.payloadEnd) {
                if pk.outbound { addHost(ip: pk.dst, host: sni, source: "sni", lport: pk.sport, rport: pk.dport) }
                info = "Encrypted connection (TLS) → \(sni)"
            } else if let req = HTTPSniffer.request(b, start: pk.payloadStart, end: pk.payloadEnd) {
                if pk.outbound { addHost(ip: pk.dst, host: req.host, source: "http", lport: pk.sport, rport: pk.dport) }
                info = "Unencrypted HTTP \(req.method) \(req.host)\(req.path)"
            }
        }
        if let queried { onQueryName?(queried) }
        lock.lock()
        let watched = !watchPids.isEmpty && (watchPids.contains(pk.pid) || watchPids.contains(pk.epid))
        lock.unlock()
        if watched { recordPacket(pk, bytes: b, time: ts, info: info) }
    }

    private func noteQuery(_ m: DNS.Message, time: Double, packet pk: ParsedPacket) {
        let key = "\(pk.appPid)|\(m.name)|\(m.qtype)"
        lock.lock()
        defer { lock.unlock() }
        if let last = recentQueries[key], time - last < 3 { return }
        recentQueries[key] = time
        guard pendingDNS.count < 2000 else { return }
        pendingDNS.append([.num(time), .num(pk.pid), .num(pk.appPid), .string(pk.appName), .string(m.name), .string(DNS.typeName(m.qtype))])
    }

    private func addHost(ip: String, host: String, source: String, lport: Int, rport: Int) {
        lock.lock()
        defer { lock.unlock() }
        let previous = hostByIP[ip]
        if previous == nil {
            ipOrder.append(ip)
            if ipOrder.count > 40_000 {
                for old in ipOrder.prefix(8_000) { hostByIP.removeValue(forKey: old) }
                ipOrder.removeFirst(8_000)
            }
        }
        hostByIP[ip] = host
        guard previous != host || lport > 0, pendingHosts.count < 4000 else { return }
        pendingHosts.append([.string(ip), .string(host), .string(source), .num(lport), .num(rport)])
    }

    /// Bytes kept of each watched packet: all headers plus this much payload (the app decodes and explains them).
    static let payloadKeep = 1024

    private func recordPacket(_ pk: ParsedPacket, bytes b: PacketBytes, time: Double, info: String) {
        let quic = pk.proto == 17 && (pk.sport == 443 || pk.dport == 443)
        var detail = info
        if detail.isEmpty {
            if pk.proto == 6 {
                let payload = pk.payloadEnd - pk.payloadStart
                detail = Self.tcpFlags(pk.tcpFlags) + (payload > 0 ? " veri" : "")
            } else if quic {
                detail = "QUIC (HTTP/3)"
            }
        }
        let protoName: String
        switch pk.proto {
        case 6: protoName = "TCP"
        case 17: protoName = quic ? "QUIC" : "UDP"
        case 1: protoName = "ICMP"
        case 58: protoName = "ICMPv6"
        default: protoName = "IP \(pk.proto)"
        }
        let src = Self.endpoint(pk.src, pk.sport, v6: pk.isV6)
        let dst = Self.endpoint(pk.dst, pk.dport, v6: pk.isV6)
        lock.lock()
        let room = pendingPackets.count < 600
        lock.unlock()
        guard room else { return }
        var raw = ""
        let end = min(pk.payloadEnd, max(pk.payloadStart, pk.ipStart) + Self.payloadKeep, b.count)
        if pk.ipStart > 0, end > pk.ipStart {
            raw = Data(bytes: b.p + pk.ipStart, count: end - pk.ipStart).base64EncodedString()
        }
        lock.lock()
        defer { lock.unlock() }
        guard pendingPackets.count < 600 else { return }
        pendingPackets.append([.num(time), .num(pk.appPid), .string(pk.appName), .string(pk.outbound ? "out" : "in"), .string(protoName),
                               .string(src), .string(dst), .num(pk.length), .string(detail), .string(raw)])
    }

    static func endpoint(_ ip: String, _ port: Int, v6: Bool) -> String {
        guard port > 0 else { return ip }
        return v6 ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }

    static func tcpFlags(_ f: Int) -> String {
        var s = ""
        if f & 0x02 != 0 { s += "S" }
        if f & 0x01 != 0 { s += "F" }
        if f & 0x04 != 0 { s += "R" }
        if f & 0x08 != 0 { s += "P" }
        if f & 0x10 != 0 { s += "." }
        return "[\(s)]"
    }

    // MARK: Event batching

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: flushQueue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.flush() }
        t.resume()
        timer = t
    }

    private func flush() {
        lock.lock()
        let hosts = pendingHosts, dns = pendingDNS, packets = pendingPackets
        pendingHosts.removeAll(keepingCapacity: true)
        pendingDNS.removeAll(keepingCapacity: true)
        pendingPackets.removeAll(keepingCapacity: true)
        if recentQueries.count > 5000 {
            recentQueries.removeAll()
        } else if !recentQueries.isEmpty {
            let cutoff = Date().timeIntervalSince1970 - 10
            recentQueries = recentQueries.filter { $0.value > cutoff }
        }
        lock.unlock()
        if !hosts.isEmpty { onEvent?(HelperEvent.hosts, ["map": .array(hosts)]) }
        if !dns.isEmpty { onEvent?(HelperEvent.dns, ["q": .array(dns)]) }
        if !packets.isEmpty { onEvent?(HelperEvent.packets, ["p": .array(packets)]) }
    }

    // MARK: Full capture to a .pcap file (Wireshark shows the process of every packet)

    func captureToFile(path: String, pid: Int32?, seconds: Int) throws -> (packets: Int, bytes: Int) {
        lock.lock()
        if fileCaptureBusy { lock.unlock(); throw HelperFailure("A capture is already running") }
        fileCaptureBusy = true
        lock.unlock()
        defer { lock.lock(); fileCaptureBusy = false; lock.unlock() }
        let (p, ifname) = try Self.openPktap(snaplen: 65535, timeoutMs: 100, bufferMB: 8)
        defer {
            pcap_close(p)
            if let ifname { pcap_cleanup_pktap_interface(ifname) }
        }
        guard let dumper = pcap_dump_open(p, path) else {
            throw HelperFailure("The capture file could not be opened: \(String(cString: pcap_geterr(p)))")
        }
        let ctx = FileCaptureContext(dumper: dumper, pid: pid)
        let user = Unmanaged.passUnretained(ctx).toOpaque().assumingMemoryBound(to: UInt8.self)
        let deadline = Date().addingTimeInterval(Double(seconds))
        while Date() < deadline {
            if pcap_dispatch(p, -1, fileCallback, user) == -1 { break }
        }
        pcap_dump_flush(dumper)
        pcap_dump_close(dumper)
        return withExtendedLifetime(ctx) { (ctx.packets, ctx.bytes) }
    }

    // MARK: libpcap helpers

    static func openPktap(snaplen: Int32, timeoutMs: Int32, bufferMB: Int32) throws -> (OpaquePointer, String?) {
        var err = [CChar](repeating: 0, count: 512)
        var created: String?
        var device = "pktap"
        for spec in ["all", "pktap,all"] {
            if let ifc = pcap_setup_pktap_interface(spec, &err) {
                let name = String(cString: ifc)
                created = name
                device = name
                break
            }
        }
        guard let p = pcap_create(device, &err) else {
            if let created { pcap_cleanup_pktap_interface(created) }
            throw HelperFailure("pktap could not be opened: \(String(cString: err))")
        }
        pcap_set_snaplen(p, snaplen)
        pcap_set_promisc(p, 0)
        pcap_set_timeout(p, timeoutMs)
        pcap_set_buffer_size(p, bufferMB * 1024 * 1024)
        pcap_set_want_pktap(p, 1)
        let rc = pcap_activate(p)
        if rc < 0 {
            let msg = String(cString: pcap_geterr(p))
            pcap_close(p)
            if let created { pcap_cleanup_pktap_interface(created) }
            throw HelperFailure("Packet capture could not be started: \(msg)")
        }
        return (p, created)
    }

}
