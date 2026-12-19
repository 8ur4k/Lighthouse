import Foundation
import Network
import Security

/// `LighthouseLab --net-selftest`: drives the lab network with a made-up guest (DHCP, ARP, DNS, NTP, HTTP through
/// the mediated internet, the fake internet's web server, refused home addresses) and checks the certificate maker.
enum NetSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ c: Bool, _ name: String) { print((c ? "✓ " : "✗ ") + name); if !c { ok = false } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wtlab-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        for mode in [LabNetConfig.Mode.mediated, .fake] {
            print("— \(mode.rawValue)")
            var cfg = LabNetConfig(); cfg.mode = mode; cfg.timeOffset = 7 * 86400
            let logURL = tmp.appendingPathComponent("\(mode.rawValue).jsonl")
            let stack = LabStack(config: cfg, log: LabNetLog(url: logURL), tls: nil)
            stack.tls = try? LabTLS(dir: tmp.appendingPathComponent("ca"), queue: stack.q)
            let g = Guest(stack)

            g.send(g.dhcpDiscover())
            let offer = g.wait(3) { f in f.count > 300 && f[23] == 17 && f.u16(36) == 68 }
            check(offer.map { IP.string($0.u32(14 + 28 + 16)) } == "192.168.1.34", "DHCP offers 192.168.1.34")

            g.send(g.arp(for: stack.gwIP))
            check(g.wait(3) { $0.u16(12) == 0x0806 } != nil, "router answers ARP")
            g.send(g.arp(for: IP.parse("192.168.1.20")!))
            check(g.wait(0.3) { $0.u16(12) == 0x0806 } == nil, "no other device at home answers ARP")

            g.send(g.udp(dst: stack.gwIP, srcPort: 5000, dstPort: 123, payload: Bytes(repeating: 0, count: 40) + [1, 2, 3, 4, 5, 6, 7, 8]))
            if let r = g.wait(3, { $0.count > 42 && $0[23] == 17 && $0.u16(34) == 123 }) {
                let ntp = Bytes(r[42...]), secs = Double(ntp.u32(40)) - 2_208_988_800
                check(abs(secs - (Date().timeIntervalSince1970 + 7 * 86400)) < 5, "NTP answers with the time jump (+7 days)")
                check(Bytes(ntp[24..<32]) == [1, 2, 3, 4, 5, 6, 7, 8], "NTP echoes the client's time")
            } else { check(false, "NTP answers") }

            var q: Bytes = [0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
            for l in ["example", "com"] { q.append(UInt8(l.count)); q += Bytes(l.utf8) }
            q += [0, 0, 1, 0, 1]
            g.send(g.udp(dst: stack.gwIP, srcPort: 5353 + 1, dstPort: 53, payload: q))
            var addr: UInt32?
            if let r = g.wait(5, { $0.count > 42 && $0[23] == 17 && $0.u16(34) == 53 }) {
                addr = LabDNS.addresses(Bytes(r[42...])).first
                check(addr != nil, "DNS answers example.com (\(addr.map(IP.string) ?? "-"))")
                if mode == .fake, let addr { check(!IP.isPrivate(addr), "fake DNS gives a public-looking address") }
            } else { check(false, "DNS answers") }

            if let addr {
                let s = g.connect(addr, 80)
                check(s != nil, "TCP connects to example.com:80")
                if let s {
                    s.write(Bytes("GET / HTTP/1.1\r\nHost: example.com\r\nUser-Agent: test\r\nConnection: close\r\n\r\n".utf8))
                    let got = s.read(until: { String(decoding: $0, as: UTF8.self).contains("</html>") || $0.count > 200_000 }, timeout: 8)
                    let text = String(decoding: got, as: UTF8.self)
                    check(text.hasPrefix("HTTP/1.1 200"), "HTTP answer arrives (\(got.count) bytes)")
                    s.close()
                }
                // A bigger download exercises windows and segmenting (mediated only).
                if mode == .mediated, let s2 = g.connect(addr, 80) {
                    s2.write(Bytes("GET / HTTP/1.1\r\nHost: example.com\r\n\r\nGET / HTTP/1.1\r\nHost: example.com\r\n\r\nGET / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".utf8))
                    let got = s2.read(until: { String(decoding: $0, as: UTF8.self).components(separatedBy: "</html>").count > 3 }, timeout: 10)
                    check(String(decoding: got, as: UTF8.self).components(separatedBy: "HTTP/1.1 200").count == 4, "three pipelined requests answered in order (\(got.count) bytes)")
                    s2.close()
                }
            }
            check(g.connect(IP.parse("192.168.1.20")!, 80, expectRefused: true) == nil, "the home network is refused")
            check(g.connect(IP.parse("10.0.0.1")!, 22, expectRefused: true) == nil, "private addresses are refused")
            check(g.connect(IP.parse("93.184.215.14")!, 25, expectRefused: true) == nil, "mail ports are refused")

            Thread.sleep(forTimeInterval: 0.5)
            stack.stop()
            let lines = (try? String(contentsOf: logURL, encoding: .utf8))?.split(separator: "\n") ?? []
            let kinds = Set(lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }.compactMap { $0["kind"] as? String })
            check(kinds.isSuperset(of: ["dns", "http", "tcp"]), "network log has dns/http/tcp (\(kinds.sorted().joined(separator: ",")))")
            if let h = lines.first(where: { $0.contains("\"kind\":\"http\"") }) { print("  ", h.prefix(220)) }
        }

        // Certificates: a TLS client that trusts only the lab's root accepts the lab's server for any name.
        print("— certificates")
        let q = DispatchQueue(label: "t")
        if let tls = try? LabTLS(dir: tmp.appendingPathComponent("ca2"), queue: q) {
            let sem = DispatchSemaphore(value: 0)
            var port: UInt16?
            q.async { tls.serverPort(for: "www.example.org") { p in port = p; sem.signal() } }
            _ = sem.wait(timeout: .now() + 10)
            check(port != nil, "a certificate and TLS server for www.example.org")
            if let port {
                let caData = try! Data(contentsOf: tls.caCert)
                let pem = String(decoding: caData, as: UTF8.self).components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
                let ca = SecCertificateCreateWithData(nil, Data(base64Encoded: pem)! as CFData)!
                let opts = NWProtocolTLS.Options()
                sec_protocol_options_set_tls_server_name(opts.securityProtocolOptions, "www.example.org")
                var trusted = false
                sec_protocol_options_set_verify_block(opts.securityProtocolOptions, { _, t, done in
                    let trust = sec_trust_copy_ref(t).takeRetainedValue()
                    SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
                    trusted = SecTrustEvaluateWithError(trust, nil)
                    done(trusted)
                }, q)
                let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: NWParameters(tls: opts, tcp: .init()))
                let s2 = DispatchSemaphore(value: 0)
                var ready = false
                c.stateUpdateHandler = { st in
                    if case .ready = st { ready = true; s2.signal() }
                    if case .failed = st { s2.signal() }
                }
                q.async { tls.claimNext = { sc in sc.start(queue: q) } }
                c.start(queue: q)
                _ = s2.wait(timeout: .now() + 10)
                check(ready && trusted, "a client trusting only the lab root completes the handshake")
                c.cancel()
            }
            let t0 = Date()
            let sem3 = DispatchSemaphore(value: 0)
            q.async { tls.serverPort(for: "api.example.net") { _ in sem3.signal() } }
            _ = sem3.wait(timeout: .now() + 10)
            print("   a new name costs \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
            q.sync { tls.noteRefused("api.apple-cloudkit.com"); tls.noteRefused("updates.evil.example") }
            tls.stop()
            if let again = try? LabTLS(dir: tmp.appendingPathComponent("ca2"), queue: q) {
                check(again.refused.contains("api.apple-cloudkit.com"), "Apple's pinned servers are remembered for later runs")
                check(!again.refused.contains("updates.evil.example"), "other servers are not remembered")
                check(!LabTLS.isApple("apple.com.evil.example") && !LabTLS.isApple("notapple.com"), "look-alike names are not Apple's")
            }
        } else { check(false, "lab root certificate") }

        print(ok ? "OK" : "FAILED")
        return ok
    }
}

/// A made-up guest on the lab's cable.
final class Guest {
    let stack: LabStack
    let mac: Bytes = [0xa4, 0x83, 0xe7, 0x10, 0x20, 0x30]
    let ip: UInt32
    private var frames: [Bytes] = []
    private let lock = NSLock()
    private let sem = DispatchSemaphore(value: 0)

    init(_ s: LabStack) {
        stack = s
        ip = s.guestIP
        s.tap = { [weak self] f in
            guard let self else { return }
            self.lock.lock(); self.frames.append(f); self.lock.unlock(); self.sem.signal()
        }
    }

    func send(_ f: Bytes) { stack.inject(f) }

    /// The first new frame matching `match` (frames that do not match stay for later waits).
    func wait(_ timeout: Double = 3, _ match: (Bytes) -> Bool) -> Bytes? {
        let end = Date().addingTimeInterval(timeout)
        while true {
            lock.lock()
            if let i = frames.firstIndex(where: match) { let f = frames.remove(at: i); lock.unlock(); return f }
            lock.unlock()
            let left = end.timeIntervalSinceNow
            if left <= 0 { return nil }
            _ = sem.wait(timeout: .now() + min(left, 0.1))
        }
    }

    func eth(_ type: UInt16, _ p: Bytes, dst: Bytes? = nil) -> Bytes { EthFrame.build(dst: dst ?? stack.gwMAC, src: mac, type: type, payload: p) }

    func dhcpDiscover() -> Bytes {
        var b = Bytes(repeating: 0, count: 240)
        b[0] = 1; b[1] = 1; b[2] = 6; b[4] = 0xde; b[5] = 0xad; b[6] = 0xbe; b[7] = 0xef
        b.replaceSubrange(28..<34, with: mac)
        b.replaceSubrange(236..<240, with: [99, 130, 83, 99])
        b += [53, 1, 1, 255]
        let ipP = IPv4Packet.build(src: 0, dst: 0xffff_ffff, proto: 17, payload: UDPDatagram.build(src: 0, dst: 0xffff_ffff, srcPort: 68, dstPort: 67, payload: b))
        return eth(0x0800, ipP, dst: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
    }

    func arp(for target: UInt32) -> Bytes {
        var a: Bytes = [0, 1, 8, 0, 6, 4, 0, 1]
        a += mac; a.put32(ip); a += [0, 0, 0, 0, 0, 0]; a.put32(target)
        return eth(0x0806, a, dst: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
    }

    func udp(dst: UInt32, srcPort: UInt16, dstPort: UInt16, payload: Bytes) -> Bytes {
        eth(0x0800, IPv4Packet.build(src: ip, dst: dst, proto: 17, payload: UDPDatagram.build(src: ip, dst: dst, srcPort: srcPort, dstPort: dstPort, payload: payload)))
    }

    func tcp(dst: UInt32, sport: UInt16, dport: UInt16, seq: UInt32, ack: UInt32, flags: TCPSegment.Flags, payload: Bytes = [], mss: UInt16? = nil) -> Bytes {
        eth(0x0800, IPv4Packet.build(src: ip, dst: dst, proto: 6, payload: TCPSegment.build(src: ip, dst: dst, srcPort: sport, dstPort: dport, seq: seq, ack: ack,
                                                                                             flags: flags, window: 65535, mss: mss, payload: payload)))
    }

    final class Session {
        let g: Guest; let dst: UInt32; let port: UInt16; let sport: UInt16
        var seq: UInt32; var ack: UInt32
        var closedByPeer = false
        init(g: Guest, dst: UInt32, port: UInt16, sport: UInt16, seq: UInt32, ack: UInt32) { self.g = g; self.dst = dst; self.port = port; self.sport = sport; self.seq = seq; self.ack = ack }
        func isMine(_ f: Bytes) -> Bool {
            guard f.count >= 54, f.u16(12) == 0x0800, f[23] == 6, f.u32(26) == dst else { return false }
            let ihl = Int(f[14] & 15) * 4
            return f.u16(14 + ihl) == port && f.u16(14 + ihl + 2) == sport
        }
        func write(_ b: Bytes) {
            var i = 0
            while i < b.count {
                let n = min(1400, b.count - i)
                g.send(g.tcp(dst: dst, sport: sport, dport: port, seq: seq, ack: ack, flags: [.ack, .psh], payload: Bytes(b[i..<(i + n)])))
                seq &+= UInt32(n); i += n
            }
        }
        func read(until done: (Bytes) -> Bool, timeout: Double) -> Bytes {
            var got = Bytes()
            let end = Date().addingTimeInterval(timeout)
            while Date() < end, !done(got), !closedByPeer {
                guard let f = g.wait(max(0.05, end.timeIntervalSinceNow), isMine) else { break }
                guard let ipP = IPv4Packet(Bytes(f[14...])), let t = TCPSegment(ipP.payload) else { continue }
                if t.flags.contains(.rst) { closedByPeer = true; break }
                if !t.payload.isEmpty, t.seq == ack { got += t.payload; ack &+= UInt32(t.payload.count) }
                if t.flags.contains(.fin), t.seq &+ UInt32(t.payload.count) == ack { ack &+= 1; closedByPeer = true }
                g.send(g.tcp(dst: dst, sport: sport, dport: port, seq: seq, ack: ack, flags: .ack))
            }
            return got
        }
        func close() {
            g.send(g.tcp(dst: dst, sport: sport, dport: port, seq: seq, ack: ack, flags: [.fin, .ack]))
            seq &+= 1
        }
    }

    private var nextPort: UInt16 = 50000

    func connect(_ dst: UInt32, _ port: UInt16, expectRefused: Bool = false) -> Session? {
        nextPort += 1
        let sport = nextPort, iss = UInt32.random(in: 0...UInt32.max)
        send(tcp(dst: dst, sport: sport, dport: port, seq: iss, ack: 0, flags: .syn, mss: 1460))
        guard let f = wait(expectRefused ? 2 : 15, { f in
            guard f.count >= 54, f.u16(12) == 0x0800, f[23] == 6, f.u32(26) == dst else { return false }
            let ihl = Int(f[14] & 15) * 4
            return f.u16(14 + ihl + 2) == sport
        }), let ipP = IPv4Packet(Bytes(f[14...])), let t = TCPSegment(ipP.payload), t.flags.contains([.syn, .ack]) else { return nil }
        let s = Session(g: self, dst: dst, port: port, sport: sport, seq: iss &+ 1, ack: t.seq &+ 1)
        send(tcp(dst: dst, sport: sport, dport: port, seq: s.seq, ack: s.ack, flags: .ack))
        return s
    }
}
