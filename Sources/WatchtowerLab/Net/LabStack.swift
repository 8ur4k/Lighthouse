import Foundation
import WatchtowerKit
import Network

/// The lab's whole outside world as seen from the guest: an ordinary home router (DHCP, DNS, ARP), the internet behind
/// it (mediated: real servers through this process; fake: answered here) and a clock (NTP, for the time jump).
/// Nothing of the user's own network is reachable: private, link-local and the Mac's own addresses are refused.
final class LabStack {
    let q = DispatchQueue(label: "io.watchtower.lab.net")
    var config: LabNetConfig
    let log: LabNetLog
    var tls: LabTLS?

    // A plain home network: 192.168.1.0/24, router .1, the guest gets .34 for a day.
    let gwIP: UInt32 = IP.parse("192.168.1.1")!
    let guestIP: UInt32 = IP.parse("192.168.1.34")!
    let netmask: UInt32 = 0xffff_ff00
    let gwMAC: Bytes = [0xc0, 0x25, 0xe9, 0x4a, 0x81, 0x1f]
    private(set) var guestMAC: Bytes?

    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var outQueue: [Bytes] = []
    private var writeArmed = false

    var tcp: [TCPKey: TCPConn] = [:]
    private var udp: [UDPKey: UDPFlow] = [:]
    lazy var dns = LabDNS(stack: self)
    private var timer: DispatchSourceTimer?
    /// Names the guest resolved, so connections are logged with the name it asked for.
    var names: [UInt32: String] = [:]
    /// Rate limit against the lab being used to attack others (scans, floods).
    private var recentDestinations: [(Date, UInt32)] = []

    init(config: LabNetConfig, log: LabNetLog, tls: LabTLS?) {
        self.config = config; self.log = log; self.tls = tls
    }

    /// Creates the socket pair; the returned handle is the guest's network cable.
    func start() throws -> FileHandle {
        var fds: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        for s in fds {
            var snd: Int32 = 1 << 20, rcv: Int32 = 4 << 20
            setsockopt(s, SOL_SOCKET, SO_SNDBUF, &snd, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(s, SOL_SOCKET, SO_RCVBUF, &rcv, socklen_t(MemoryLayout<Int32>.size))
        }
        fd = fds[0]
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let rs = DispatchSource.makeReadSource(fileDescriptor: fd, queue: q)
        rs.setEventHandler { [weak self] in self?.readFrames() }
        rs.resume()
        readSource = rs
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        return FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    }

    /// A new cable for the same lab network (the guest sees its link go down and up: it asks for the time again).
    func reconnect() throws -> FileHandle {
        q.sync {
            readSource?.cancel(); writeSource?.cancel(); readSource = nil; writeSource = nil
            writeArmed = false; outQueue = []
            for c in tcp.values { c.abort() }
            tcp.removeAll()
            if fd >= 0 { close(fd); fd = -1 }
            timer?.cancel(); timer = nil
        }
        return try start()
    }

    /// Files the router serves at http://192.168.1.1/ (only during the one-time setup).
    var routerFiles: [String: Data] = [:]
    var onRouterRequest: ((String) -> Void)?
    /// The detailed mode's recorder inside the lab Mac sends its lines to the router at `Lab.agentPort`; they go here.
    var agentSink: FileHandle?

    func stop() {
        q.sync {
            timer?.cancel(); readSource?.cancel(); writeSource?.cancel()
            for c in tcp.values { c.abort() }
            for u in udp.values { u.close() }
            tcp.removeAll(); udp.removeAll()
            if fd >= 0 { close(fd); fd = -1 }
        }
        log.close()
    }

    // MARK: frames

    private func readFrames() {
        var buf = Bytes(repeating: 0, count: 65536)
        while true {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, 65536, 0) }
            if n <= 0 { break }
            handle(Bytes(buf[0..<n]))
        }
    }

    /// Feeds a frame as if the guest had sent it (self-test).
    func inject(_ frame: Bytes) { q.async { self.handle(frame) } }
    /// Frames sent to the guest are also handed here (self-test).
    var tap: ((Bytes) -> Void)?

    private func handle(_ frame: Bytes) {
        guard let eth = EthFrame(frame) else { return }
        if guestMAC == nil, eth.src[0] & 1 == 0 { guestMAC = eth.src }
        switch eth.type {
        case 0x0806: handleARP(eth.payload)
        case 0x0800: if let ip = IPv4Packet(eth.payload) { handleIP(ip) }
        default: break     // IPv6 and the rest: an IPv4-only home network
        }
    }

    func sendFrame(_ frame: Bytes) {
        if let tap { tap(frame); return }
        guard fd >= 0 else { return }
        if outQueue.isEmpty, trySend(frame) { return }
        outQueue.append(frame)
        armWrite()
    }

    private func trySend(_ f: Bytes) -> Bool {
        let n = f.withUnsafeBytes { send(fd, $0.baseAddress, f.count, 0) }
        return n == f.count || (n < 0 && errno != ENOBUFS && errno != EAGAIN)
    }

    private func armWrite() {
        guard !writeArmed else { return }
        writeArmed = true
        let ws = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: q)
        ws.setEventHandler { [weak self] in
            guard let self else { return }
            while let f = self.outQueue.first {
                if !self.trySend(f) { return }
                self.outQueue.removeFirst()
            }
            self.writeArmed = false
            self.writeSource?.cancel(); self.writeSource = nil
            for c in self.tcp.values { c.pump() }
        }
        ws.resume()
        writeSource = ws
    }

    var guestBacklogged: Bool { outQueue.count > 256 }

    func sendIP(src: UInt32, dst: UInt32, proto: UInt8, payload: Bytes) {
        let mac = guestMAC ?? [0xff, 0xff, 0xff, 0xff, 0xff, 0xff]
        sendFrame(EthFrame.build(dst: mac, src: gwMAC, type: 0x0800, payload: IPv4Packet.build(src: src, dst: dst, proto: proto, payload: payload, ttl: src == gwIP ? 64 : 54)))
    }

    func sendUDP(src: UInt32, srcPort: UInt16, dst: UInt32, dstPort: UInt16, payload: Bytes) {
        sendIP(src: src, dst: dst, proto: 17, payload: UDPDatagram.build(src: src, dst: dst, srcPort: srcPort, dstPort: dstPort, payload: payload))
    }

    // MARK: ARP

    private var arpSeen: [UInt32: Date] = [:]

    private func handleARP(_ p: Bytes) {
        guard p.count >= 28, p.u16(0) == 1, p.u16(2) == 0x0800, p.u16(6) == 1 else { return }
        let senderMAC = Bytes(p[8..<14]), senderIP = p.u32(14), target = p.u32(24)
        // Only the router answers; the rest of 192.168.1.x is quiet (no other devices at home). Looking for another
        // device is recorded (once a minute per address): that is how an attempt on the home network starts.
        if target != gwIP, senderIP != 0, target != senderIP, isLocal(target) {
            let now = Date()
            if (arpSeen[target].map { now.timeIntervalSince($0) > 60 }) ?? true {
                arpSeen[target] = now
                log.write("arp", ["dst": IP.string(target), "outcome": "refusedLocal"])
            }
        }
        guard target == gwIP, senderIP != 0 else { return }
        var r: Bytes = [0, 1, 8, 0, 6, 4, 0, 2]
        r += gwMAC; r.put32(gwIP); r += senderMAC; r.put32(senderIP)
        sendFrame(EthFrame.build(dst: senderMAC, src: gwMAC, type: 0x0806, payload: r))
    }

    // MARK: IP

    private func handleIP(_ ip: IPv4Packet) {
        switch ip.proto {
        case 1: handleICMP(ip)
        case 17: if let u = UDPDatagram(ip.payload) { handleUDP(ip, u) }
        case 6: if let t = TCPSegment(ip.payload) { handleTCP(ip, t) }
        default: break
        }
    }

    private func handleICMP(_ ip: IPv4Packet) {
        let p = ip.payload
        guard p.count >= 8, p[0] == 8 else { return }
        // A ping gets an answer from the router and from the internet; other home addresses stay silent.
        if ip.dst != gwIP, isLocal(ip.dst) || IP.isPrivate(ip.dst) { return }
        var r = p
        r[0] = 0; r[2] = 0; r[3] = 0
        r.set16(2, Checksum.fold(Checksum.sum(r)))
        let delay = ip.dst == gwIP ? 0.002 : Double.random(in: 0.012...0.030)
        q.asyncAfter(deadline: .now() + delay) { self.sendIP(src: ip.dst, dst: ip.src, proto: 1, payload: r) }
        if ip.dst != gwIP { log.write("ping", ["dst": IP.string(ip.dst), "name": names[ip.dst] ?? ""]) }
    }

    func isLocal(_ a: UInt32) -> Bool { a & netmask == gwIP & netmask }

    private func handleUDP(_ ip: IPv4Packet, _ u: UDPDatagram) {
        switch u.dstPort {
        case 67: handleDHCP(u.payload)
        case 53: dns.query(from: ip.src, srcPort: u.srcPort, to: ip.dst, u.payload)
        case 123: answerNTP(ip, u)
        case 68, 137, 138, 1900, 5353, 5355: return   // local discovery: nobody else at home
        default:
            if ip.dst == 0xffff_ffff || ip.dst >> 28 == 0xe { return }
            guard config.mode == .mediated, !IP.isPrivate(ip.dst) else {
                if !isLocal(ip.dst) { log.write("udp", ["dst": IP.string(ip.dst), "port": Int(u.dstPort), "bytes": u.payload.count,
                                                       "name": names[ip.dst] ?? "", "outcome": config.mode == .fake ? "answeredLocally" : "refused"]) }
                return
            }
            // QUIC cannot be read in the middle; dropping it makes programs fall back to TCP + TLS, which can.
            if u.dstPort == 443, config.tls == .intercept {
                log.write("udp", ["dst": IP.string(ip.dst), "port": 443, "name": names[ip.dst] ?? "", "outcome": "quicDropped"])
                return
            }
            guard allowNewDestination(ip.dst) else { return }
            let key = UDPKey(guestPort: u.srcPort, dst: ip.dst, dstPort: u.dstPort)
            let flow: UDPFlow
            if let f = udp[key] { flow = f } else {
                guard udp.count < 512 else { return }
                flow = UDPFlow(stack: self, key: key)
                udp[key] = flow
                log.write("udp", ["dst": IP.string(ip.dst), "port": Int(u.dstPort), "name": names[ip.dst] ?? "", "outcome": "relayed"])
            }
            flow.send(u.payload)
        }
    }

    func removeUDP(_ key: UDPKey) { udp[key] = nil }

    // MARK: DHCP

    private func handleDHCP(_ p: Bytes) {
        guard p.count >= 240, p[0] == 1, p.u32(236) == 0x6382_5363 else { return }
        var type: UInt8 = 0
        var i = 240
        while i < p.count, p[i] != 255 {
            if p[i] == 0 { i += 1; continue }
            guard i + 1 < p.count else { break }
            let len = Int(p[i + 1])
            if p[i] == 53, len >= 1, i + 2 < p.count { type = p[i + 2] }
            i += 2 + len
        }
        let reply: UInt8
        switch type { case 1: reply = 2; case 3: reply = 5; default: return }
        let chaddr = Bytes(p[28..<34])
        var r = Bytes(repeating: 0, count: 240)
        r[0] = 2; r[1] = 1; r[2] = 6
        r[4] = p[4]; r[5] = p[5]; r[6] = p[6]; r[7] = p[7]
        r[10] = p[10]; r[11] = p[11]
        var y = Bytes(); y.put32(guestIP); r.replaceSubrange(16..<20, with: y)
        var s = Bytes(); s.put32(gwIP); r.replaceSubrange(20..<24, with: s)
        r.replaceSubrange(28..<34, with: chaddr)
        r.replaceSubrange(236..<240, with: [99, 130, 83, 99])
        r += [53, 1, reply]
        r += [54, 4]; r.put32(gwIP)
        r += [51, 4]; r.put32(86400)
        r += [58, 4]; r.put32(43200)
        r += [59, 4]; r.put32(75600)
        r += [1, 4]; r.put32(netmask)
        r += [3, 4]; r.put32(gwIP)
        r += [6, 4]; r.put32(gwIP)
        r += [28, 4]; r.put32(gwIP | ~netmask)
        r += [255]
        guestMAC = chaddr
        sendFrame(EthFrame.build(dst: chaddr, src: gwMAC, type: 0x0800,
                                 payload: IPv4Packet.build(src: gwIP, dst: 0xffff_ffff, proto: 17,
                                                           payload: UDPDatagram.build(src: gwIP, dst: 0xffff_ffff, srcPort: 67, dstPort: 68, payload: r))))
        if reply == 5 { log.write("dhcp", ["ip": IP.string(guestIP)]) }
    }

    // MARK: NTP

    /// Any time server answers with the Mac's clock plus the run's time offset: the guest's clock follows it, so a
    /// "week later" needs nothing inside the guest.
    private func answerNTP(_ ip: IPv4Packet, _ u: UDPDatagram) {
        guard u.payload.count >= 48 else { return }
        let now = Date().timeIntervalSince1970 + config.timeOffset + 2_208_988_800
        func stamp(_ t: Double) -> Bytes {
            var b = Bytes(); b.put32(UInt32(t)); b.put32(UInt32((t - floor(t)) * 4_294_967_296)); return b
        }
        var r: Bytes = [0x24, 2, u.payload[2], 0xec]    // LI 0, version 4, server; stratum 2; client's poll; precision
        r.put32(0x0000_0400); r.put32(0x0000_0600)      // root delay / dispersion
        r += [17, 253, 34, 123]                          // reference id (an upstream server)
        r += stamp(now - 64)
        r += Bytes(u.payload[40..<48])                   // originate = the client's transmit time
        r += stamp(now); r += stamp(now)
        sendUDP(src: ip.dst, srcPort: 123, dst: ip.src, dstPort: u.srcPort, payload: r)
    }

    // MARK: TCP

    private func handleTCP(_ ip: IPv4Packet, _ t: TCPSegment) {
        let key = TCPKey(guestPort: t.srcPort, dst: ip.dst, dstPort: t.dstPort)
        if let c = tcp[key] { c.receive(t); return }
        guard t.flags.contains(.syn), !t.flags.contains(.ack) else {
            if !t.flags.contains(.rst) { reset(ip, t) }
            return
        }
        guard let handler = makeHandler(key) else { reset(ip, t); return }
        let c = TCPConn(stack: self, key: key, syn: t, handler: handler)
        tcp[key] = c
        c.start()
    }

    func removeTCP(_ key: TCPKey) { tcp[key] = nil }

    func reset(_ ip: IPv4Packet, _ t: TCPSegment) {
        let ackNo = t.seq &+ UInt32(t.payload.count) &+ (t.flags.contains(.syn) ? 1 : 0) &+ (t.flags.contains(.fin) ? 1 : 0)
        let seg = TCPSegment.build(src: ip.dst, dst: ip.src, srcPort: t.dstPort, dstPort: t.srcPort,
                                   seq: t.flags.contains(.ack) ? t.ack : 0, ack: ackNo, flags: [.rst, .ack], window: 0)
        sendIP(src: ip.dst, dst: ip.src, proto: 6, payload: seg)
    }

    /// Who answers a new connection. nil = refused (reset), like a closed port.
    private func makeHandler(_ key: TCPKey) -> LabFlowHandler? {
        let name = names[key.dst]
        let base: [String: Any] = ["dst": IP.string(key.dst), "port": Int(key.dstPort), "name": name ?? ""]
        if key.dst == gwIP {
            if key.dstPort == 80, !routerFiles.isEmpty || agentSink != nil { return RouterWebHandler(stack: self) }
            if key.dstPort == Lab.agentPort, let sink = agentSink { return AgentSinkHandler(sink: sink) }
            // The router: DNS over TCP only.
            if key.dstPort == 53, config.mode == .mediated, let r = dns.resolver { return RelayHandler(stack: self, host: .ipv4(IPv4Address(IP.string(r))!), port: 53, logFields: base, quiet: true) }
            return nil
        }
        if IP.isPrivate(key.dst) || isLocal(key.dst) {
            log.write("tcp", base.merging(["outcome": "refusedLocal"]) { a, _ in a })
            return nil
        }
        if [25, 465, 587, 2525].contains(key.dstPort) {
            log.write("tcp", base.merging(["outcome": "refusedMail"]) { a, _ in a })
            return nil
        }
        guard allowNewDestination(key.dst) else {
            log.write("tcp", base.merging(["outcome": "refusedRate"]) { a, _ in a })
            return nil
        }
        guard tcp.count < 400 else { return nil }
        switch config.mode {
        case .fake: return FakeServerHandler(stack: self, key: key, name: name)
        case .mediated: return MediatedHandler(stack: self, key: key, name: name)
        }
    }

    /// At most 60 new destinations a minute (a scan or a flood is stopped; ordinary programs never come close).
    private func allowNewDestination(_ dst: UInt32) -> Bool {
        let now = Date()
        recentDestinations.removeAll { now.timeIntervalSince($0.0) > 60 }
        if recentDestinations.contains(where: { $0.1 == dst }) { return true }
        guard Set(recentDestinations.map(\.1)).count < 60 else { return false }
        recentDestinations.append((now, dst))
        return true
    }

    private func tick() {
        for c in Array(tcp.values) { c.tick() }
        for f in Array(udp.values) { f.tick() }
    }
}

struct TCPKey: Hashable { let guestPort: UInt16, dst: UInt32, dstPort: UInt16 }
struct UDPKey: Hashable { let guestPort: UInt16, dst: UInt32, dstPort: UInt16 }

/// A relayed UDP conversation (mediated mode): QUIC is dropped earlier when TLS is read in the middle.
final class UDPFlow {
    private weak var stack: LabStack?
    let key: UDPKey
    private let conn: NWConnection
    private var last = Date()

    init(stack: LabStack, key: UDPKey) {
        self.stack = stack; self.key = key
        conn = NWConnection(host: .ipv4(IPv4Address(IP.string(key.dst))!), port: NWEndpoint.Port(rawValue: key.dstPort)!, using: .udp)
        conn.start(queue: stack.q)
        receive()
    }
    func send(_ b: Bytes) { last = Date(); conn.send(content: Data(b), completion: .idempotent) }
    private func receive() {
        conn.receiveMessage { [weak self] d, _, _, err in
            guard let self, let stack = self.stack else { return }
            if let d, !d.isEmpty {
                self.last = Date()
                stack.sendUDP(src: self.key.dst, srcPort: self.key.dstPort, dst: stack.guestIP, dstPort: self.key.guestPort, payload: Bytes(d))
            }
            if err == nil { self.receive() }
        }
    }
    func tick() { if Date().timeIntervalSince(last) > 120 { close(); stack?.removeUDP(key) } }
    func close() { conn.cancel() }
}
