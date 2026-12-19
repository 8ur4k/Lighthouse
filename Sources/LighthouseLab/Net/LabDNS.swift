import Foundation
import Network

/// The router's DNS. Mediated: real answers through the Mac's own resolver. Fake: made-up but stable public-looking
/// addresses (nothing leaves the Mac, not even the question — names can carry stolen data).
final class LabDNS {
    unowned let stack: LabStack
    let resolver: UInt32?

    init(stack: LabStack) {
        self.stack = stack
        var r: UInt32?
        if let text = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) {
            for line in text.split(separator: "\n") where line.hasPrefix("nameserver") {
                if let a = line.split(separator: " ").last.flatMap({ IP.parse(String($0)) }), a >> 24 != 127 { r = a; break }
            }
        }
        resolver = r ?? IP.parse("1.1.1.1")
    }

    struct Question { let name: String; let type: UInt16; let end: Int }

    static func question(_ q: Bytes) -> Question? {
        guard q.count >= 17, q.u16(4) >= 1 else { return nil }
        var i = 12
        var labels: [String] = []
        while i < q.count {
            let n = Int(q[i])
            if n == 0 { i += 1; break }
            guard n < 64, i + 1 + n <= q.count else { return nil }
            labels.append(String(decoding: q[(i + 1)...(i + n)], as: UTF8.self))
            i += 1 + n
        }
        guard i + 4 <= q.count else { return nil }
        return Question(name: labels.joined(separator: ".").lowercased(), type: q.u16(i), end: i + 4)
    }

    static func typeName(_ t: UInt16) -> String {
        switch t { case 1: "A"; case 28: "AAAA"; case 5: "CNAME"; case 16: "TXT"; case 15: "MX"; case 12: "PTR"; case 65: "HTTPS"; case 33: "SRV"; default: String(t) }
    }

    func query(from guest: UInt32, srcPort: UInt16, to dst: UInt32, _ q: Bytes) {
        guard let question = Self.question(q) else { return }
        // Local names (Bonjour, reverse lookups of the home network) stay at home.
        if question.name.hasSuffix(".local") || question.name.hasSuffix("168.192.in-addr.arpa") {
            reply(guest, srcPort, dst, answer(q, question, addresses: [], rcode: 3))
            return
        }
        if stack.config.mode == .fake || resolver == nil {
            var addrs: [UInt32] = []
            if question.type == 1 { addrs = [Self.fakeAddress(question.name)] }
            for a in addrs { stack.names[a] = question.name }
            stack.log.write("dns", ["name": question.name, "type": Self.typeName(question.type), "answers": addrs.map(IP.string), "outcome": "fake"])
            reply(guest, srcPort, dst, answer(q, question, addresses: addrs, rcode: 0))
            return
        }
        let conn = NWConnection(host: .ipv4(IPv4Address(IP.string(resolver!))!), port: 53, using: .udp)
        var done = false
        conn.stateUpdateHandler = { [weak conn] s in if case .failed = s { conn?.cancel() } }
        conn.start(queue: stack.q)
        conn.send(content: Data(q), completion: .idempotent)
        conn.receiveMessage { [weak self] d, _, _, _ in
            guard let self, let d, !done else { return }
            done = true
            let r = Bytes(d)
            let addrs = Self.addresses(r)
            for a in addrs { self.stack.names[a] = question.name }
            self.stack.log.write("dns", ["name": question.name, "type": Self.typeName(question.type), "answers": addrs.map(IP.string),
                                         "rcode": r.count > 3 ? Int(r[3] & 15) : -1])
            self.reply(guest, srcPort, dst, r)
            conn.cancel()
        }
        stack.q.asyncAfter(deadline: .now() + 5) {
            if !done { done = true; conn.cancel(); self.stack.log.write("dns", ["name": question.name, "type": Self.typeName(question.type), "outcome": "timeout"]) }
        }
    }

    private func reply(_ guest: UInt32, _ port: UInt16, _ from: UInt32, _ r: Bytes) {
        stack.sendUDP(src: from, srcPort: 53, dst: guest, dstPort: port, payload: r)
    }

    /// A stable, ordinary-looking public address for a name (fake internet).
    static func fakeAddress(_ name: String) -> UInt32 {
        var h: UInt32 = 2_166_136_261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        let firsts: [UInt32] = [23, 34, 35, 52, 54, 104, 151, 172, 185]
        var a = firsts[Int(h % UInt32(firsts.count))] << 24 | (h >> 8 & 0x00ff_ffff)
        if a >> 24 == 172 { a = (a & 0xff00_ffff) | (UInt32(64 + (h >> 4) % 32) << 16) }     // stay out of 172.16/12
        if a & 255 == 0 || a & 255 == 255 { a ^= 7 }
        return a
    }

    private func answer(_ q: Bytes, _ question: Question, addresses: [UInt32], rcode: UInt8) -> Bytes {
        var r = Bytes(q[0..<2])
        r += [0x81, 0x80 | rcode]
        r.put16(1); r.put16(UInt16(addresses.count)); r.put16(0); r.put16(0)
        r += q[12..<question.end]
        for a in addresses {
            r += [0xc0, 0x0c]; r.put16(1); r.put16(1); r.put32(300); r.put16(4); r.put32(a)
        }
        return r
    }

    /// A records of a response.
    static func addresses(_ r: Bytes) -> [UInt32] {
        guard r.count >= 12 else { return [] }
        let qd = Int(r.u16(4)), an = Int(r.u16(6))
        var i = 12
        func skipName() -> Bool {
            while i < r.count {
                let n = Int(r[i])
                if n == 0 { i += 1; return true }
                if n & 0xc0 == 0xc0 { i += 2; return true }
                i += 1 + n
            }
            return false
        }
        for _ in 0..<qd { guard skipName() else { return [] }; i += 4 }
        var out: [UInt32] = []
        for _ in 0..<an {
            guard skipName(), i + 10 <= r.count else { break }
            let type = r.u16(i), len = Int(r.u16(i + 8))
            i += 10
            guard i + len <= r.count else { break }
            if type == 1, len == 4 { out.append(r.u32(i)) }
            i += len
        }
        return out
    }
}
