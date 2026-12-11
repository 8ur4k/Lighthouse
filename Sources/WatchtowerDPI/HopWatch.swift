import Foundation
import Darwin
import CPcap

/// Works out the fake ClientHello's TTL ("auto TTL"): it must pass the censor's equipment but die before the server.
///
/// Neither distance is fixed, so both are measured, without visiting any site:
///  • The censor sits in the operator's network, right behind the subscriber line. When the network changes, a
///    traceroute finds the first router with a public address (home routers and the operator's private / CGNAT
///    access routers come before it); the fake goes one router further (`edgeTTL`). Measured 2026-12 on Türk Telekom:
///    first public router at hop 4, fake TTL 5 got past the censor and broke none of 70 sites.
///  • The server's SYN-ACK tells an upper bound: it left with a common initial TTL (64, 128 or 255) and arrives with
///    that minus the routers on the way. Some servers start from other values (Meta: 96), which makes them look
///    farther, so this only ever lowers the TTL, for servers inside the operator's own network.
/// libpcap watches only incoming SYN-ACKs on the physical interfaces (kernel filter): nothing during downloads. Root only.
final class HopWatch: @unchecked Sendable {
    static let shared = HopWatch()

    private struct Key: Hashable { let remote: [UInt8]; let remotePort: UInt16; let localPort: UInt16 }

    private let lock = NSLock()
    private let cond = NSCondition()
    private var seen: [Key: (ttl: UInt8, at: Double)] = [:]
    private var readers: [String: Reader] = [:]
    private var timer: DispatchSourceTimer?
    private(set) var lastError: String?
    /// TTL that just passes the operator's first public router; nil until measured (or when no router answered).
    private var _edgeTTL: Int?
    private var networkSignature = ""
    private var probing = false

    var edgeTTL: Int? { lock.lock(); defer { lock.unlock() }; return _edgeTTL }

    /// The fake's TTL for one connection: one router past the operator's edge, never as far as the server.
    /// nil: no fake (the server is too near). `fallback`: the configured TTL, used while the edge is unknown.
    func ttl(local: SockAddr, remote: SockAddr, fallback: Int) -> (ttl: Int?, observed: Int?, edge: Int?) {
        let edge = edgeTTL
        var ttl: Int? = edge ?? fallback
        let observed = observedTTL(local: local, remote: remote)
        if let observed {
            if let limit = Self.fakeTTL(observed: observed) { ttl = min(ttl!, limit) } else { ttl = nil }
        }
        return (ttl, observed, edge)
    }

    /// Opens a reader on every physical interface with an address, now and every 5 s (interfaces come and go).
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "wt.dpi.hops", qos: .utility))
        t.schedule(deadline: .now(), repeating: 5)
        t.setEventHandler { [weak self] in self?.refresh() }
        t.resume()
        timer = t
    }

    func stop() {
        lock.lock()
        timer?.cancel()
        timer = nil
        let all = readers.values
        readers.removeAll()
        lock.unlock()
        for r in all { r.stop() }
    }

    var interfaces: [String] {
        lock.lock()
        defer { lock.unlock() }
        return readers.keys.sorted()
    }

    /// The TTL the server's SYN-ACK arrived with, waiting up to `wait` seconds for it: the connection may be
    /// reported established a moment before the capture thread has handed over its SYN-ACK.
    func observedTTL(local: SockAddr, remote: SockAddr, wait: Double = 0.02) -> Int? {
        let key = Key(remote: remote.ip, remotePort: remote.port, localPort: local.port)
        let deadline = Date().addingTimeInterval(wait)
        cond.lock()
        defer { cond.unlock() }
        while true {
            if let e = seen[key] { return Int(e.ttl) }
            if !cond.wait(until: deadline) { return seen[key].map { Int($0.ttl) } }
        }
    }

    /// The fake's TTL for a server whose SYN-ACK arrived with `observed`: below the number of routers on the way, so
    /// it never reaches the server, with a larger margin for far servers (routes back and forth may differ by a hop
    /// or two). nil: the server is too near to fit a fake between the censor and it.
    static func fakeTTL(observed: Int) -> Int? {
        guard observed > 0, observed <= 255 else { return nil }
        let initial = observed <= 64 ? 64 : (observed <= 128 ? 128 : 255)
        let routers = initial - observed
        let ttl = routers - min(4, max(1, routers / 4))
        return ttl >= 2 ? ttl : nil
    }

    /// libpcap filter: incoming TCP segments with SYN and ACK set, IPv4 and IPv6 (no extension headers).
    static let filter = "(ip and tcp and tcp[13] & 0x12 = 0x12) or (ip6 and ip6[6] = 6 and ip6[53] & 0x12 = 0x12)"

    fileprivate func record(_ frame: UnsafeRawBufferPointer) {
        guard let (key, ttl) = Self.parse(frame) else { return }
        cond.lock()
        if seen.count > 8192 {
            let cutoff = Date().timeIntervalSince1970 - 60
            seen = seen.filter { $0.value.at > cutoff }
        }
        seen[key] = (ttl, Date().timeIntervalSince1970)
        cond.broadcast()
        cond.unlock()
    }

    /// Ethernet frame → (server address and port, our port; TTL). Parsed by hand: only the few fields needed.
    private static func parse(_ f: UnsafeRawBufferPointer) -> (Key, UInt8)? {
        guard f.count >= 14 else { return nil }
        var off = 12
        var type = Int(f[off]) << 8 | Int(f[off + 1])
        if type == 0x8100, f.count >= 18 { off += 4; type = Int(f[off]) << 8 | Int(f[off + 1]) }   // VLAN tag
        let ip = off + 2
        switch type {
        case 0x0800:
            guard f.count >= ip + 20, f[ip] >> 4 == 4, f[ip + 9] == 6 else { return nil }
            let tcp = ip + Int(f[ip] & 0x0f) * 4
            guard f.count >= tcp + 4 else { return nil }
            let src = Array(f[(ip + 12)..<(ip + 16)])
            return (Key(remote: src, remotePort: UInt16(f[tcp]) << 8 | UInt16(f[tcp + 1]),
                        localPort: UInt16(f[tcp + 2]) << 8 | UInt16(f[tcp + 3])), f[ip + 8])
        case 0x86dd:
            guard f.count >= ip + 44, f[ip] >> 4 == 6, f[ip + 6] == 6 else { return nil }
            let tcp = ip + 40
            let src = Array(f[(ip + 8)..<(ip + 24)])
            return (Key(remote: src, remotePort: UInt16(f[tcp]) << 8 | UInt16(f[tcp + 1]),
                        localPort: UInt16(f[tcp + 2]) << 8 | UInt16(f[tcp + 3])), f[ip + 7])
        default:
            return nil
        }
    }

    /// The network we are on: the IPv4 addresses of the physical interfaces (another Wi-Fi, cable or hotspot changes it).
    private static func signature() -> String {
        var out: [String] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return "" }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            p = cur.pointee.ifa_next
            guard let sa = cur.pointee.ifa_addr, let n = cur.pointee.ifa_name, Int32(sa.pointee.sa_family) == AF_INET,
                  Int32(cur.pointee.ifa_flags) & IFF_UP != 0 else { continue }
            let name = String(cString: n)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var ss = sockaddr_storage()
            withUnsafeMutableBytes(of: &ss) { $0.copyMemory(from: UnsafeRawBufferPointer(start: sa, count: Int(sa.pointee.sa_len))) }
            if let a = SockAddr(storage: ss) { out.append(name + "=" + a.ip.map { String($0) }.joined(separator: ".")) }
        }
        return out.sorted().joined(separator: ",")
    }

    /// Traceroute towards two public resolvers; the hop of the first router with a public address, plus one.
    private static func measureEdge() -> Int? {
        for target in ["1.1.1.1", "8.8.8.8"] {
            let r = run("/usr/sbin/traceroute", ["-n", "-q", "1", "-w", "1", "-m", "12", target], timeout: 30)
            if let hop = firstPublicHop(r.out) { return hop + 1 }
        }
        return nil
    }

    /// From traceroute output ("  4  81.212.73.91  6.1 ms"): the first hop answered by a public address.
    static func firstPublicHop(_ out: String) -> Int? {
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 2, let hop = Int(f[0]) else { continue }
            let ip = f[1].split(separator: ".").compactMap { UInt8($0) }
            guard ip.count == 4 else { continue }
            if isPublic(ip) { return hop }
        }
        return nil
    }

    static func isPublic(_ ip: [UInt8]) -> Bool {
        guard ip.count == 4 else { return false }
        switch (ip[0], ip[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168): return false
        case (172, 16...31): return false
        case (100, 64...127): return false            // carrier-grade NAT
        case (224...255, _): return false
        default: return true
        }
    }

    /// Physical (Ethernet-type) interfaces that are up and have an address: Wi-Fi, Ethernet, USB/Thunderbolt adapters.
    /// Tunnels are left out: a fake inside a VPN never meets the censor.
    private static func candidateInterfaces() -> Set<String> {
        var out = Set<String>()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            p = cur.pointee.ifa_next
            guard let sa = cur.pointee.ifa_addr, let n = cur.pointee.ifa_name else { continue }
            let fam = Int32(sa.pointee.sa_family)
            let flags = Int32(cur.pointee.ifa_flags)
            guard fam == AF_INET || fam == AF_INET6, flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: n)
            if name.hasPrefix("en") || name.hasPrefix("bridge") { out.insert(name) }
        }
        return out
    }

    private func refresh() {
        let sig = Self.signature()
        lock.lock()
        let changed = sig != networkSignature && !probing
        if changed { networkSignature = sig; _edgeTTL = nil; probing = true }
        lock.unlock()
        if changed && !sig.isEmpty {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let edge = Self.measureEdge()
                guard let self else { return }
                self.lock.lock()
                self.probing = false
                // A network change while measuring: measure again on the next refresh.
                if Self.signature() == sig { self._edgeTTL = edge } else { self.networkSignature = "" }
                self.lock.unlock()
                Log.write("auto TTL: " + (edge.map { "operator's first public router at hop \($0 - 1), fake TTL \($0)" }
                                          ?? "no router answered; fixed TTL used"))
            }
        } else if changed {
            lock.lock()
            probing = false
            lock.unlock()
        }
        let want = Self.candidateInterfaces()
        lock.lock()
        let gone = readers.filter { !want.contains($0.key) || !$0.value.alive }
        for k in gone.keys { readers.removeValue(forKey: k) }
        let missing = want.filter { readers[$0] == nil }
        lock.unlock()
        for r in gone.values { r.stop() }
        for name in missing {
            do {
                let r = try Reader(interface: name, owner: self)
                lock.lock()
                readers[name] = r
                lock.unlock()
            } catch {
                lock.lock()
                lastError = "\(name): \(error)"
                lock.unlock()
            }
        }
    }

    // MARK: - One interface

    final class Reader: @unchecked Sendable {
        struct Failure: Error, CustomStringConvertible { let description: String }

        private let handle: OpaquePointer
        private let done = DispatchSemaphore(value: 0)
        private let stateLock = NSLock()
        private var stopping = false
        private var running = true
        fileprivate weak var owner: HopWatch?

        var alive: Bool { stateLock.lock(); defer { stateLock.unlock() }; return running }

        init(interface: String, owner: HopWatch) throws {
            var err = [CChar](repeating: 0, count: Int(PCAP_ERRBUF_SIZE))
            guard let p = pcap_create(interface, &err) else { throw Failure(description: String(cString: err)) }
            pcap_set_snaplen(p, 128)
            pcap_set_promisc(p, 0)
            pcap_set_immediate_mode(p, 1)
            pcap_set_timeout(p, 500)
            guard pcap_activate(p) >= 0 else {
                let msg = String(cString: pcap_geterr(p))
                pcap_close(p)
                throw Failure(description: msg)
            }
            guard pcap_datalink(p) == DLT_EN10MB else {
                pcap_close(p)
                throw Failure(description: "bağlantı türü desteklenmiyor")
            }
            _ = pcap_setdirection(p, PCAP_D_IN)
            var prog = bpf_program()
            guard pcap_compile(p, &prog, HopWatch.filter, 1, PCAP_NETMASK_UNKNOWN) == 0 else {
                let msg = String(cString: pcap_geterr(p))
                pcap_close(p)
                throw Failure(description: msg)
            }
            let ok = pcap_setfilter(p, &prog) == 0
            pcap_freecode(&prog)
            guard ok else {
                let msg = String(cString: pcap_geterr(p))
                pcap_close(p)
                throw Failure(description: msg)
            }
            handle = p
            self.owner = owner
            let t = Thread { [self] in self.loop() }
            t.name = "wt.dpi.hops.\(interface)"
            t.qualityOfService = .userInitiated
            t.start()
        }

        private func loop() {
            let ctx = Unmanaged.passUnretained(self).toOpaque().assumingMemoryBound(to: UInt8.self)
            while true {
                stateLock.lock()
                let stop = stopping
                stateLock.unlock()
                if stop { break }
                if pcap_dispatch(handle, -1, hopCallback, ctx) == -1 { break }
            }
            stateLock.lock()
            running = false
            stateLock.unlock()
            done.signal()
        }

        func stop() {
            stateLock.lock()
            let wasRunning = running
            stopping = true
            stateLock.unlock()
            if wasRunning {
                pcap_breakloop(handle)
                _ = done.wait(timeout: .now() + 2)
            }
            pcap_close(handle)
        }

        fileprivate func packet(_ bytes: UnsafeRawBufferPointer) { owner?.record(bytes) }
    }
}

private func hopCallback(_ user: UnsafeMutablePointer<UInt8>?, _ hdr: UnsafePointer<pcap_pkthdr>?, _ data: UnsafePointer<UInt8>?) {
    guard let user, let hdr, let data else { return }
    let reader = Unmanaged<HopWatch.Reader>.fromOpaque(UnsafeRawPointer(user)).takeUnretainedValue()
    reader.packet(UnsafeRawBufferPointer(start: data, count: Int(hdr.pointee.caplen)))
}
