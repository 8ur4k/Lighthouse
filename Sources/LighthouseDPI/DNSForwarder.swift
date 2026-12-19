import Foundation
import Darwin
import LighthouseKit

struct DNSSnapshot: Sendable {
    var port = 0
    var provider: DPIDNSProvider = .cloudflare
    var queries = 0
    var viaDoH = 0
    var viaOriginal = 0
    var fallbacks = 0
    var failures = 0
    var avgMs = 0.0
    var dohOK: Bool?
    var lastError: String?
    var degraded = false
}

/// Minimal DNS message handling: enough to route, truncate and fail queries.
enum DNSMessage {
    static func u16(_ b: [UInt8], _ i: Int) -> Int? { i >= 0 && i + 1 < b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : nil }
    static func id(_ b: [UInt8]) -> UInt16 { b.count >= 2 ? UInt16(b[0]) << 8 | UInt16(b[1]) : 0 }
    static func setID(_ b: inout [UInt8], _ id: UInt16) {
        guard b.count >= 2 else { return }
        b[0] = UInt8(id >> 8)
        b[1] = UInt8(id & 0xff)
    }
    static func isResponse(_ b: [UInt8]) -> Bool { b.count >= 12 && b[2] & 0x80 != 0 }
    static func rcode(_ b: [UInt8]) -> Int { b.count >= 4 ? Int(b[3] & 0x0f) : -1 }

    /// Offset after a (possibly compressed) name.
    static func skipName(_ b: [UInt8], _ start: Int) -> Int? {
        var p = start
        var labels = 0
        while p < b.count {
            let l = Int(b[p])
            if l == 0 { return p + 1 }
            if l & 0xc0 == 0xc0 { return p + 2 <= b.count ? p + 2 : nil }
            if l & 0xc0 != 0 { return nil }
            p += 1 + l
            labels += 1
            if labels > 127 { return nil }
        }
        return nil
    }

    static func readName(_ b: [UInt8], _ start: Int) -> String? {
        var labels: [String] = []
        var p = start
        var jumps = 0
        while p < b.count {
            let l = Int(b[p])
            if l == 0 { return labels.joined(separator: ".") }
            if l & 0xc0 == 0xc0 {
                guard p + 1 < b.count, jumps < 16 else { return nil }
                p = (l & 0x3f) << 8 | Int(b[p + 1])
                jumps += 1
                continue
            }
            guard l & 0xc0 == 0, p + 1 + l <= b.count, labels.count < 127 else { return nil }
            labels.append(String(decoding: b[(p + 1)..<(p + 1 + l)], as: UTF8.self))
            p += 1 + l
        }
        return nil
    }

    struct Question {
        var name: String
        var type: Int
        /// Offset after the question.
        var end: Int
    }

    static func question(_ b: [UInt8]) -> Question? {
        guard b.count >= 12, let qd = u16(b, 4), qd >= 1, let name = readName(b, 12), let after = skipName(b, 12),
              let type = u16(b, after), u16(b, after + 2) != nil else { return nil }
        return Question(name: name.lowercased(), type: type, end: after + 4)
    }

    /// The largest UDP answer the client accepts: its EDNS0 OPT record, else 512 bytes.
    static func udpLimit(_ b: [UInt8]) -> Int {
        guard let qd = u16(b, 4), let an = u16(b, 6), let ns = u16(b, 8), let ar = u16(b, 10), ar > 0 else { return 512 }
        var p = 12
        for _ in 0..<qd {
            guard let e = skipName(b, p) else { return 512 }
            p = e + 4
        }
        for _ in 0..<(an + ns) {
            guard let e = skipName(b, p), let rdlen = u16(b, e + 8) else { return 512 }
            p = e + 10 + rdlen
        }
        for _ in 0..<ar {
            guard let e = skipName(b, p), let type = u16(b, e), let cls = u16(b, e + 2), let rdlen = u16(b, e + 8) else { return 512 }
            if type == 41 { return max(512, cls) }
            p = e + 10 + rdlen
        }
        return 512
    }

    /// The header and question of `response` with the TC bit: the client asks again over TCP.
    static func truncated(_ response: [UInt8], query: [UInt8]) -> [UInt8] {
        guard response.count >= 12, let q = question(query) else { return Array(response.prefix(12)) }
        var out = Array(response.prefix(12))
        out[2] |= 0x02
        out[4] = 0; out[5] = 1
        for i in 6..<12 { out[i] = 0 }
        out += query[12..<q.end]
        return out
    }

    /// A SERVFAIL answer, so the client does not wait for a reply that will not come.
    static func servfail(_ query: [UInt8]) -> [UInt8] {
        guard query.count >= 12 else { return [] }
        let end = question(query)?.end ?? 12
        var out = Array(query.prefix(end))
        out[2] = 0x80 | (query[2] & 0x79)          // QR, the query's opcode and RD
        out[3] = 0x80 | 2                          // RA, SERVFAIL
        out[4] = 0; out[5] = end > 12 ? 1 : 0
        for i in 6..<12 { out[i] = 0 }
        return out
    }

    /// Names only the local network can answer: they keep going to the network's own DNS server.
    static func isLocalName(_ raw: String) -> Bool {
        let n = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
        if n.isEmpty { return false }
        if !n.contains(".") { return true }
        let suffixes = ["local", "lan", "home", "home.arpa", "internal", "localdomain", "localhost", "intranet", "corp",
                        "private", "resolver.arpa", "fritz.box"]
        for s in suffixes where n == s || n.hasSuffix("." + s) { return true }
        if n.hasSuffix(".in-addr.arpa") {
            let octets = n.dropLast(".in-addr.arpa".count).split(separator: ".").compactMap { Int($0) }.reversed().map { $0 }
            guard let a = octets.first else { return false }
            let b = octets.count > 1 ? octets[1] : -1
            return a == 10 || a == 127 || a == 0 || (a == 169 && b == 254) || (a == 192 && b == 168)
                || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b))
        }
        if n.hasSuffix(".ip6.arpa") {
            let nibbles = n.dropLast(".ip6.arpa".count).split(separator: ".").reversed().map(String.init)
            guard nibbles.count >= 2 else { return false }
            let first = nibbles[0] + nibbles[1]
            if first == "fc" || first == "fd" { return true }
            if first == "fe", nibbles.count >= 3, ["8", "9", "a", "b"].contains(nibbles[2]) { return true }
            return nibbles.count == 32 && nibbles.dropLast().allSatisfy { $0 == "0" } && nibbles.last == "1"
        }
        return false
    }
}

/// Answers the Mac's DNS queries (redirected from port 53 by pf) through DNS-over-HTTPS, so a censor that forges DNS
/// answers is bypassed. Names of the local network, queries sent into a VPN, and everything when the DoH server cannot
/// be reached go to the server the query was meant for.
final class DNSForwarder: @unchecked Sendable {
    let nat: NATLookup?
    private(set) var port = 0
    private var sources: [DispatchSourceRead] = []
    private let rx = DispatchQueue(label: "wt.dpi.dns.rx", qos: .userInitiated)
    private let work = DispatchQueue(label: "wt.dpi.dns.work", qos: .userInitiated, attributes: .concurrent)
    private let blockingSlots = DispatchSemaphore(value: 48)
    private let session: URLSession
    private let log = RateLimitedLog()

    private let lock = NSLock()
    private var providerValue: DPIDNSProvider = .cloudflare
    private var urlIndex = 0
    private var consecutiveFailures = 0
    private var degradedUntil = Date.distantPast
    private var lastProbe = Date.distantPast
    private var stats = DNSSnapshot()
    private var tcpClients = 0
    private var resolvConf: (time: Date, servers: [SockAddr]) = (.distantPast, [])

    init(nat: NATLookup?) {
        self.nat = nat
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]          // never through a system proxy
        cfg.timeoutIntervalForRequest = 3
        cfg.timeoutIntervalForResource = 6
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg)
    }

    var provider: DPIDNSProvider {
        get { lock.lock(); defer { lock.unlock() }; return providerValue }
        set {
            lock.lock()
            if newValue != providerValue {
                providerValue = newValue
                urlIndex = 0
                consecutiveFailures = 0
                degradedUntil = .distantPast
                stats.dohOK = nil
                stats.lastError = nil
            }
            lock.unlock()
        }
    }

    func snapshot() -> DNSSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var s = stats
        s.port = port
        s.provider = providerValue
        s.degraded = Date() < degradedUntil
        return s
    }

    // MARK: Start

    /// Listens for UDP and TCP on 127.0.0.1 (and ::1) at the first free port from `preferred`.
    func start(preferred: Int, ipv6: Bool = true) -> Int? {
        for p in preferred..<(preferred + 40) {
            var fds: [(fd: Int32, udp: Bool, local: SockAddr)] = []
            var ok = true
            let families = ipv6 ? [AF_INET, AF_INET6] : [AF_INET]
            for fam in families {
                let local = fam == AF_INET ? SockAddr(family: AF_INET, ip: [127, 0, 0, 1], port: UInt16(p))
                                           : SockAddr(family: AF_INET6, ip: [UInt8](repeating: 0, count: 15) + [1], port: UInt16(p))
                guard let u = Sock.listenLoopback(family: fam, port: p, type: SOCK_DGRAM) else { ok = false; break }
                fds.append((u, true, local))
                guard let t = Sock.listenLoopback(family: fam, port: p) else { ok = false; break }
                fds.append((t, false, local))
            }
            if !ok {
                for f in fds { close(f.fd) }
                continue
            }
            port = p
            for f in fds {
                if f.udp {
                    Sock.setNonBlocking(f.fd)
                    Sock.setInt(f.fd, SOL_SOCKET, SO_RCVBUF, 1 << 20)
                    Sock.setInt(f.fd, SOL_SOCKET, SO_SNDBUF, 1 << 20)
                }
                let src = DispatchSource.makeReadSource(fileDescriptor: f.fd, queue: rx)
                let fd = f.fd, local = f.local
                if f.udp {
                    src.setEventHandler { [weak self] in self?.receiveUDP(fd, local) }
                } else {
                    src.setEventHandler { [weak self] in self?.acceptTCP(fd, local) }
                }
                src.resume()
                sources.append(src)
            }
            return p
        }
        return nil
    }

    // MARK: UDP

    private func receiveUDP(_ fd: Int32, _ local: SockAddr) {
        var buf = [UInt8](repeating: 0, count: 65_536)
        for _ in 0..<64 {
            var ss = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let n = buf.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &ss) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &len) }
                }
            }
            if n <= 0 { return }
            guard n >= 12, let client = SockAddr(storage: ss) else { continue }
            let query = Array(buf[0..<n])
            handle(query, client: client, local: local, tcp: false) { response in
                guard !response.isEmpty else { return }
                var out = response
                if out.count > DNSMessage.udpLimit(query) { out = DNSMessage.truncated(out, query: query) }
                _ = client.withSockaddr { sa, sl in out.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, sl) } }
            }
        }
    }

    // MARK: TCP

    private func acceptTCP(_ lfd: Int32, _ local: SockAddr) {
        for _ in 0..<32 {
            var ss = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let fd = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(lfd, $0, &len) } }
            if fd < 0 { return }
            guard let client = SockAddr(storage: ss) else { close(fd); continue }
            lock.lock()
            let full = tcpClients >= 64
            if !full { tcpClients += 1 }
            lock.unlock()
            if full { close(fd); continue }
            let localAddr = SockAddr.local(fd) ?? local
            work.async {
                self.serveTCP(fd, client, localAddr)
                self.lock.lock()
                self.tcpClients -= 1
                self.lock.unlock()
            }
        }
    }

    private func serveTCP(_ fd: Int32, _ client: SockAddr, _ local: SockAddr) {
        defer { close(fd) }
        BlockingIO.setBlocking(fd)          // accepted sockets inherit O_NONBLOCK on Darwin
        Sock.setInt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        BlockingIO.setTimeouts(fd, seconds: 10)
        for _ in 0..<200 {
            guard let l = BlockingIO.readExact(fd, 2) else { return }
            let n = Int(l[0]) << 8 | Int(l[1])
            guard n >= 12, let query = BlockingIO.readExact(fd, n) else { return }
            let done = DispatchSemaphore(value: 0)
            var answer: [UInt8] = []
            handle(query, client: client, local: local, tcp: true) { r in
                answer = r
                done.signal()
            }
            guard done.wait(timeout: .now() + 12) == .success else { return }
            let resp = answer.isEmpty ? DNSMessage.servfail(query) : answer
            guard !resp.isEmpty, resp.count <= 65_535 else { return }
            guard BlockingIO.writeAll(fd, [UInt8(resp.count >> 8), UInt8(resp.count & 0xff)] + resp) else { return }
        }
    }

    // MARK: Routing

    private func count(_ body: (inout DNSSnapshot) -> Void) {
        lock.lock()
        body(&stats)
        lock.unlock()
    }

    private func handle(_ query: [UInt8], client: SockAddr, local: SockAddr, tcp: Bool, reply: @escaping ([UInt8]) -> Void) {
        count { $0.queries += 1 }
        let q = DNSMessage.question(query)
        let original = originalServer(client: client, local: local, tcp: tcp)
        let boundIf = client.isLoopback ? nil : InterfaceIndex.shared.index(for: client.ip)
        let tunnel = !client.isLoopback && InterfaceIndex.shared.isTunnel(client.ip)
        // Local names, queries sent into a VPN tunnel, and unusual messages (no question, not a standard query)
        // go where they were sent.
        let standard = q != nil && query.count >= 3 && (query[2] & 0x78) == 0
        if let original, !standard || tunnel || DNSMessage.isLocalName(q?.name ?? "") {
            count { $0.viaOriginal += 1 }
            plain(query, server: original, boundIf: boundIf, tcp: tcp) { r in reply(r ?? DNSMessage.servfail(query)) }
            return
        }
        guard useDoH() else {
            count { $0.fallbacks += 1 }
            plainOrFail(query, original, boundIf, tcp, reply)
            return
        }
        doh(query, attempt: 0) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let r):
                self.count { $0.viaDoH += 1 }
                // A name that only the local network knows (the router's own names) does not exist publicly.
                if DNSMessage.rcode(r) == 3, let original, original.isPrivate {
                    self.plain(query, server: original, boundIf: boundIf, tcp: tcp) { r2 in
                        if let r2, DNSMessage.rcode(r2) == 0 { reply(r2) } else { reply(r) }
                    }
                } else {
                    reply(r)
                }
            case .failure:
                self.count { $0.fallbacks += 1 }
                self.plainOrFail(query, original, boundIf, tcp, reply)
            }
        }
    }

    private func plainOrFail(_ query: [UInt8], _ original: SockAddr?, _ boundIf: UInt32?, _ tcp: Bool, _ reply: @escaping ([UInt8]) -> Void) {
        guard let original else {
            count { $0.failures += 1 }
            reply(DNSMessage.servfail(query))
            return
        }
        plain(query, server: original, boundIf: boundIf, tcp: tcp) { [weak self] r in
            if r == nil { self?.count { $0.failures += 1 } }
            reply(r ?? DNSMessage.servfail(query))
        }
    }

    /// The server the query was sent to (pf state), else the system's first resolver.
    private func originalServer(client: SockAddr, local: SockAddr, tcp: Bool) -> SockAddr? {
        if let nat, case .success(let d) = nat.originalDestination(proto: tcp ? IPPROTO_TCP : IPPROTO_UDP, client: client, local: local),
           !d.isLoopback {
            return d
        }
        let servers = systemResolvers()
        return servers.first { $0.family == client.family } ?? servers.first
    }

    private func systemResolvers() -> [SockAddr] {
        lock.lock()
        defer { lock.unlock() }
        if Date().timeIntervalSince(resolvConf.time) < 5 { return resolvConf.servers }
        var out: [SockAddr] = []
        if let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) {
            for line in text.split(separator: "\n") {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard parts.count >= 2, parts[0] == "nameserver" else { continue }
                let ip = parts[1].split(separator: "%").first.map(String.init) ?? ""
                if let a = SockAddr(ip: ip, port: 53), !a.isLoopback { out.append(a) }
            }
        }
        resolvConf = (Date(), out)
        return out
    }

    // MARK: DNS-over-HTTPS

    private func useDoH() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now < degradedUntil else { return true }
        // While degraded, one query every 10 s checks whether the DoH server is back.
        if now.timeIntervalSince(lastProbe) > 10 {
            lastProbe = now
            return true
        }
        return false
    }

    struct DoHFailure: Error { let message: String }

    private func doh(_ query: [UInt8], attempt: Int, completion: @escaping (Result<[UInt8], DoHFailure>) -> Void) {
        lock.lock()
        let urls = providerValue.urls
        let idx = (urlIndex + attempt) % urls.count
        lock.unlock()
        guard let url = URL(string: urls[idx]) else { completion(.failure(DoHFailure(message: "invalid address"))); return }
        var body = query
        let originalID = DNSMessage.id(query)
        DNSMessage.setID(&body, 0)                  // RFC 8484: ID 0, restored in the answer
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.5)
        req.httpMethod = "POST"
        req.httpBody = Data(body)
        req.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        req.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        let t0 = Date()
        session.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let data, data.count >= 12 {
                var r = [UInt8](data)
                if DNSMessage.isResponse(r) {
                    DNSMessage.setID(&r, originalID)
                    self.succeeded(index: idx, ms: Date().timeIntervalSince(t0) * 1000)
                    completion(.success(r))
                    return
                }
            }
            let message = Self.describe(err, status: status)
            if attempt + 1 < urls.count {
                self.doh(query, attempt: attempt + 1, completion: completion)
                return
            }
            self.failed(message)
            completion(.failure(DoHFailure(message: message)))
        }.resume()
    }

    private func succeeded(index: Int, ms: Double) {
        lock.lock()
        consecutiveFailures = 0
        degradedUntil = .distantPast
        urlIndex = index
        stats.dohOK = true
        stats.lastError = nil
        stats.avgMs = stats.avgMs == 0 ? ms : stats.avgMs * 0.9 + ms * 0.1
        lock.unlock()
    }

    private func failed(_ message: String) {
        lock.lock()
        consecutiveFailures += 1
        stats.lastError = message
        if consecutiveFailures >= 3 {
            if Date() >= degradedUntil {
                log.write("doh", every: 120, "DNS-over-HTTPS unreachable (\(message)); answering from the original DNS server for a while")
            }
            degradedUntil = Date().addingTimeInterval(30)
            stats.dohOK = false
        }
        lock.unlock()
    }

    static func describe(_ error: Error?, status: Int) -> String {
        guard let e = error as NSError? else { return status == 0 ? String(localized: "no answer") : "server error (HTTP \(status))" }
        switch e.code {
        case NSURLErrorTimedOut: return "timed out"
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost: return "could not connect to the server"
        case NSURLErrorNetworkConnectionLost: return "connection dropped"
        case NSURLErrorNotConnectedToInternet: return "no internet connection"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid:
            return "secure connection could not be made (may be blocked)"
        default: return "error \(e.code)"
        }
    }

    // MARK: Plain DNS to the original server

    private func plain(_ query: [UInt8], server: SockAddr, boundIf: UInt32?, tcp: Bool, completion: @escaping ([UInt8]?) -> Void) {
        guard blockingSlots.wait(timeout: .now()) == .success else { completion(nil); return }
        work.async {
            defer { self.blockingSlots.signal() }
            var r = tcp ? Self.tcpExchange(query, server: server, boundIf: boundIf, timeout: 4)
                        : Self.udpExchange(query, server: server, boundIf: boundIf, timeout: 2.5)
            if r == nil, boundIf != nil {
                // The interface may be gone (network change): once more through the default route.
                r = tcp ? Self.tcpExchange(query, server: server, boundIf: nil, timeout: 3)
                        : Self.udpExchange(query, server: server, boundIf: nil, timeout: 2)
            }
            completion(r)
        }
    }

    static func udpExchange(_ query: [UInt8], server: SockAddr, boundIf: UInt32?, timeout: Double) -> [UInt8]? {
        let fd = socket(server.family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        BlockingIO.bindInterface(fd, family: server.family, boundIf)
        guard server.withSockaddr({ Darwin.connect(fd, $0, $1) }) == 0 else { return nil }
        guard query.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == query.count else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        let id = DNSMessage.id(query)
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0, BlockingIO.waitReadable(fd, timeout: left) else { return nil }
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n >= 12 && (UInt16(buf[0]) << 8 | UInt16(buf[1])) == id { return Array(buf[0..<n]) }
        }
    }

    static func tcpExchange(_ query: [UInt8], server: SockAddr, boundIf: UInt32?, timeout: Double) -> [UInt8]? {
        let fd = socket(server.family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        Sock.setInt(fd, SOL_SOCKET, SO_NOSIGPIPE, 1)
        BlockingIO.bindInterface(fd, family: server.family, boundIf)
        guard BlockingIO.connect(fd, to: server, timeout: timeout) else { return nil }
        BlockingIO.setTimeouts(fd, seconds: timeout)
        guard BlockingIO.writeAll(fd, [UInt8(query.count >> 8), UInt8(query.count & 0xff)] + query),
              let l = BlockingIO.readExact(fd, 2) else { return nil }
        let n = Int(l[0]) << 8 | Int(l[1])
        guard n >= 12 else { return nil }
        return BlockingIO.readExact(fd, n)
    }
}
