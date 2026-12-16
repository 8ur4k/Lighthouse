import Foundation

// Byte-level helpers for the lab's own little network (Ethernet, ARP, IPv4, UDP, TCP, ICMP).
// The guest's network card is a datagram socket pair (one datagram = one Ethernet frame); everything on the other
// side — the "home router", DNS, every server — is this code.

typealias Bytes = [UInt8]

enum IP {
    static func string(_ a: UInt32) -> String { "\(a >> 24).\((a >> 16) & 255).\((a >> 8) & 255).\(a & 255)" }
    static func parse(_ s: String) -> UInt32? {
        let p = s.split(separator: ".").compactMap { UInt32($0) }
        guard p.count == 4, p.allSatisfy({ $0 < 256 }) else { return nil }
        return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]
    }
    /// Addresses the lab never lets the guest reach for real: the user's own network, the Mac itself, link-local,
    /// carrier NAT, multicast and reserved space.
    static func isPrivate(_ a: UInt32) -> Bool {
        let b0 = a >> 24, b1 = (a >> 16) & 255
        return b0 == 10 || b0 == 127 || b0 == 0 || b0 >= 224
            || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168)
            || (b0 == 169 && b1 == 254) || (b0 == 100 && (64...127).contains(b1))
            || (b0 == 198 && (18...19).contains(b1))
    }
}

extension Array where Element == UInt8 {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) << 8 | UInt16(self[i + 1]) }
    func u32(_ i: Int) -> UInt32 { UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3]) }
    mutating func put16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 255)) }
    mutating func put32(_ v: UInt32) { append(UInt8(v >> 24)); append(UInt8((v >> 16) & 255)); append(UInt8((v >> 8) & 255)); append(UInt8(v & 255)) }
    mutating func set16(_ i: Int, _ v: UInt16) { self[i] = UInt8(v >> 8); self[i + 1] = UInt8(v & 255) }
}

enum Checksum {
    static func sum(_ b: Bytes, _ start: Int = 0, _ end: Int? = nil, initial: UInt32 = 0) -> UInt32 {
        var s = initial
        let e = end ?? b.count
        var i = start
        while i + 1 < e { s &+= UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
        if i < e { s &+= UInt32(b[i]) << 8 }
        return s
    }
    static func fold(_ s: UInt32) -> UInt16 {
        var x = s
        while x >> 16 != 0 { x = (x & 0xffff) &+ (x >> 16) }
        return ~UInt16(x & 0xffff)
    }
    /// TCP/UDP checksum over the pseudo header and the segment.
    static func transport(src: UInt32, dst: UInt32, proto: UInt8, segment: Bytes) -> UInt16 {
        var s: UInt32 = (src >> 16) &+ (src & 0xffff) &+ (dst >> 16) &+ (dst & 0xffff)
        s &+= UInt32(proto) &+ UInt32(segment.count)
        return fold(sum(segment, initial: s))
    }
}

struct EthFrame {
    let dst: Bytes, src: Bytes, type: UInt16, payload: Bytes
    init?(_ f: Bytes) {
        guard f.count >= 14 else { return nil }
        dst = Bytes(f[0..<6]); src = Bytes(f[6..<12]); type = f.u16(12); payload = Bytes(f[14...])
    }
    static func build(dst: Bytes, src: Bytes, type: UInt16, payload: Bytes) -> Bytes {
        var f = dst + src
        f.put16(type)
        return f + payload
    }
}

struct IPv4Packet {
    let src: UInt32, dst: UInt32, proto: UInt8, ttl: UInt8, payload: Bytes
    init?(_ p: Bytes) {
        guard p.count >= 20, p[0] >> 4 == 4 else { return nil }
        let ihl = Int(p[0] & 15) * 4, total = Int(p.u16(2))
        guard ihl >= 20, total >= ihl, total <= p.count else { return nil }
        // Fragments are not reassembled (a home router does not see them either for normal traffic): drop them.
        let frag = p.u16(6)
        guard frag & 0x3fff == 0 else { return nil }
        src = p.u32(12); dst = p.u32(16); proto = p[9]; ttl = p[8]; payload = Bytes(p[ihl..<total])
    }
    private static var ident: UInt16 = UInt16.random(in: 0...UInt16.max)
    static func build(src: UInt32, dst: UInt32, proto: UInt8, payload: Bytes, ttl: UInt8 = 64) -> Bytes {
        ident &+= 1
        var h: Bytes = [0x45, 0]
        h.put16(UInt16(20 + payload.count)); h.put16(ident); h.put16(0x4000); h.append(ttl); h.append(proto); h.put16(0)
        h.put32(src); h.put32(dst)
        h.set16(10, Checksum.fold(Checksum.sum(h)))
        return h + payload
    }
}

struct UDPDatagram {
    let srcPort: UInt16, dstPort: UInt16, payload: Bytes
    init?(_ s: Bytes) {
        guard s.count >= 8 else { return nil }
        let len = Int(s.u16(4))
        guard len >= 8, len <= s.count else { return nil }
        srcPort = s.u16(0); dstPort = s.u16(2); payload = Bytes(s[8..<len])
    }
    static func build(src: UInt32, dst: UInt32, srcPort: UInt16, dstPort: UInt16, payload: Bytes) -> Bytes {
        var u = Bytes(); u.put16(srcPort); u.put16(dstPort); u.put16(UInt16(8 + payload.count)); u.put16(0)
        u += payload
        var c = Checksum.transport(src: src, dst: dst, proto: 17, segment: u)
        if c == 0 { c = 0xffff }
        u.set16(6, c)
        return u
    }
}

struct TCPSegment {
    struct Flags: OptionSet { let rawValue: UInt8
        static let fin = Flags(rawValue: 1), syn = Flags(rawValue: 2), rst = Flags(rawValue: 4), psh = Flags(rawValue: 8), ack = Flags(rawValue: 16)
    }
    let srcPort: UInt16, dstPort: UInt16, seq: UInt32, ack: UInt32, flags: Flags, window: UInt16, mss: Int?, payload: Bytes
    init?(_ s: Bytes) {
        guard s.count >= 20 else { return nil }
        let off = Int(s[12] >> 4) * 4
        guard off >= 20, off <= s.count else { return nil }
        srcPort = s.u16(0); dstPort = s.u16(2); seq = s.u32(4); ack = s.u32(8); flags = Flags(rawValue: s[13] & 0x1f); window = s.u16(14)
        var m: Int?
        var i = 20
        while i < off {
            let kind = s[i]
            if kind == 0 { break }
            if kind == 1 { i += 1; continue }
            guard i + 1 < off else { break }
            let len = Int(s[i + 1])
            guard len >= 2, i + len <= off else { break }
            if kind == 2, len == 4 { m = Int(s.u16(i + 2)) }
            i += len
        }
        mss = m
        payload = Bytes(s[off...])
    }
    static func build(src: UInt32, dst: UInt32, srcPort: UInt16, dstPort: UInt16, seq: UInt32, ack: UInt32,
                      flags: Flags, window: UInt16, mss: UInt16? = nil, payload: Bytes = []) -> Bytes {
        var t = Bytes(); t.put16(srcPort); t.put16(dstPort); t.put32(seq); t.put32(ack)
        let opts: Bytes = mss.map { m in var o: Bytes = [2, 4]; o.put16(m); return o } ?? []
        t.append(UInt8((20 + opts.count) / 4) << 4); t.append(flags.rawValue); t.put16(window); t.put16(0); t.put16(0)
        t += opts
        t += payload
        t.set16(16, Checksum.transport(src: src, dst: dst, proto: 6, segment: t))
        return t
    }
}

/// Sequence number comparisons modulo 2^32.
@inline(__always) func seqLT(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) < 0 }
@inline(__always) func seqLE(_ a: UInt32, _ b: UInt32) -> Bool { Int32(bitPattern: a &- b) <= 0 }
