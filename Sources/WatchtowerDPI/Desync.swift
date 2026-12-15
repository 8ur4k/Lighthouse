import Foundation
import Darwin
import WatchtowerKit

/// The techniques, fixed for one connection when its first data is sent.
struct DesyncOptions: Sendable, Equatable {
    var splitTLS = true
    var tlsRecordSplit = false
    var disorder = false
    var fake = false
    var fakeHost = "www.google.com"
    var fakeAutoTTL = true
    var fakeTTL = 5
    var fakeBadSeq = false
    /// The fake goes out only with a measured TTL (operator edge known, physical interface); otherwise it is left out.
    var fakeMeasuredOnly = false
    var splitHTTP = true
    var httpHostTricks = false

    init() {}
    init(_ c: DPIConfig) {
        splitTLS = c.splitTLS
        tlsRecordSplit = c.tlsRecordSplit
        disorder = c.disorder
        fake = c.fakeClientHello
        fakeHost = c.fakeHost
        fakeAutoTTL = c.fakeAutoTTL
        fakeTTL = c.fakeTTL
        fakeBadSeq = c.fakeBadSeq
        splitHTTP = c.splitHTTP
        httpHostTricks = c.httpHostTricks
    }
}

/// One write of the first data. `lowTTL`: sent with TTL 1, so it is lost before the censor and the server, and TCP
/// retransmits it later, after the following segments (out of order).
struct Segment {
    var bytes: ArraySlice<UInt8>
    var lowTTL = false
}

struct DesyncPlan {
    var segments: [Segment]
    var method: [String]
    var host: String?
    var isClientHello = false
}

// MARK: - TLS

enum TLSHello {
    /// Total length of the first TLS record (header included) when the header is complete.
    static func firstRecordLength(_ b: [UInt8]) -> Int? {
        guard b.count >= 5, b[0] == 0x16 else { return nil }
        return 5 + (Int(b[3]) << 8 | Int(b[4]))
    }

    /// The first record holds a whole ClientHello handshake message.
    static func isClientHello(_ b: [UInt8]) -> Bool {
        guard let len = firstRecordLength(b), b.count >= len, len >= 9, b[1] == 3, b[5] == 1 else { return false }
        return true
    }

    /// Position (absolute in `b`) and length of the server name in the SNI extension of the first record.
    static func serverName(_ b: [UInt8]) -> (offset: Int, length: Int)? {
        guard let recLen = firstRecordLength(b), b.count >= 9, b[5] == 1 else { return nil }
        let end = min(b.count, recLen)
        func u16(_ i: Int) -> Int? { i + 1 < end ? (Int(b[i]) << 8 | Int(b[i + 1])) : nil }
        var p = 9 + 2 + 32                               // handshake header, client_version, random
        guard p < end else { return nil }
        p += 1 + Int(b[p])                               // session id
        guard let cs = u16(p) else { return nil }
        p += 2 + cs                                      // cipher suites
        guard p < end else { return nil }
        p += 1 + Int(b[p])                               // compression methods
        guard let extTotal = u16(p) else { return nil }
        p += 2
        let extEnd = min(end, p + extTotal)
        while p + 4 <= extEnd {
            guard let type = u16(p), let len = u16(p + 2) else { return nil }
            let body = p + 4
            if type == 0 {
                // server_name_list length (2), name_type (1) = host_name (0), name length (2), name
                guard body + 5 <= extEnd, b[body + 2] == 0, let nameLen = u16(body + 3) else { return nil }
                let start = body + 5
                guard nameLen > 0, start + nameLen <= extEnd else { return nil }
                return (start, nameLen)
            }
            p = body + len
        }
        return nil
    }

    static func hostString(_ b: [UInt8], _ sni: (offset: Int, length: Int)) -> String? {
        String(bytes: b[sni.offset..<(sni.offset + sni.length)], encoding: .ascii)
    }
}

enum Desync {
    /// HTTPS: cut points and record split for the first data of the connection (normally exactly one ClientHello).
    static func planTLS(_ data: [UInt8], _ o: DesyncOptions) -> DesyncPlan {
        guard TLSHello.isClientHello(data) else {
            return DesyncPlan(segments: [Segment(bytes: data[...])], method: [], host: nil)
        }
        var buf = data
        let sni = TLSHello.serverName(data)
        let host = sni.flatMap { TLSHello.hostString(data, $0) }
        var cuts: [Int] = []
        var method: [String] = []
        let recLen = TLSHello.firstRecordLength(data)!

        if o.tlsRecordSplit {
            // Two records: the first ends in the middle of the server name.
            let at = sni.map { $0.offset + max(1, $0.length / 2) } ?? min(recLen - 1, 5 + 40)
            let p = at - 5
            let payloadLen = recLen - 5
            if p > 0 && p < payloadLen {
                var out: [UInt8] = [0x16, data[1], data[2], UInt8(p >> 8), UInt8(p & 0xff)]
                out.append(contentsOf: data[5..<at])
                let rest = payloadLen - p
                out.append(contentsOf: [0x16, data[1], data[2], UInt8(rest >> 8), UInt8(rest & 0xff)])
                out.append(contentsOf: data[at..<recLen])
                out.append(contentsOf: data[recLen...])
                buf = out
                cuts.append(at)                          // TCP cut on the record boundary as well
                method.append("tlsrec")
            }
        }
        if o.splitTLS {
            cuts.append(1)                               // a lone first byte: not even recognisable as TLS
            if !method.contains("tlsrec"), let s = sni { cuts.append(s.offset + max(1, s.length / 2)) }
            else if !method.contains("tlsrec") { cuts.append(min(buf.count - 1, 5 + 40)) }
            method.append("split")
        }
        var segments = Self.cut(buf, at: cuts)
        if o.disorder && segments.count > 1 {
            segments[0].lowTTL = true
            method.append("disorder")
        }
        return DesyncPlan(segments: segments, method: method, host: host, isClientHello: true)
    }

    /// Plain HTTP: the request is cut inside the method and inside the host name; optionally "Host:" becomes "hoSt:".
    static func planHTTP(_ data: [UInt8], _ o: DesyncOptions) -> DesyncPlan {
        guard let h = hostHeader(data) else {
            return DesyncPlan(segments: [Segment(bytes: data[...])], method: [], host: nil)
        }
        var buf = data
        var valueStart = h.valueStart
        var method: [String] = []
        if o.httpHostTricks {
            buf[h.nameStart] = UInt8(ascii: "h"); buf[h.nameStart + 1] = UInt8(ascii: "o")
            buf[h.nameStart + 2] = UInt8(ascii: "S"); buf[h.nameStart + 3] = UInt8(ascii: "t")
            if h.valueStart > h.nameStart + 5 && buf[h.nameStart + 5] == UInt8(ascii: " ") {
                buf.remove(at: h.nameStart + 5)
                valueStart -= 1
            }
            method.append("hoSt")
        }
        var cuts: [Int] = []
        if o.splitHTTP {
            cuts.append(2)
            cuts.append(valueStart + max(1, h.valueLength / 2))
            method.append("split")
        }
        return DesyncPlan(segments: cut(buf, at: cuts), method: method, host: h.host)
    }

    struct HostHeader {
        var nameStart: Int
        var valueStart: Int
        var valueLength: Int
        var host: String
    }

    static let httpMethods = ["GET ", "POST ", "HEAD ", "PUT ", "OPTIONS ", "DELETE ", "PATCH ", "CONNECT "]

    static func looksLikeHTTP(_ b: [UInt8]) -> Bool {
        httpMethods.contains { m in b.count >= m.utf8.count && b.starts(with: Array(m.utf8)) }
    }

    /// Finds "\r\nHost:" (any case) in the request head.
    static func hostHeader(_ b: [UInt8]) -> HostHeader? {
        guard looksLikeHTTP(b) else { return nil }
        let limit = min(b.count, 16_384)
        var i = 0
        while i + 7 < limit {
            if b[i] == 13 && b[i + 1] == 10 {
                if b[i + 2] == 13 { return nil }          // end of headers
                let n = i + 2
                if n + 5 <= limit, (b[n] | 0x20) == 0x68, (b[n + 1] | 0x20) == 0x6f, (b[n + 2] | 0x20) == 0x73,
                   (b[n + 3] | 0x20) == 0x74, b[n + 4] == 0x3a {
                    var v = n + 5
                    while v < limit && (b[v] == 0x20 || b[v] == 0x09) { v += 1 }
                    var e = v
                    while e < limit && b[e] != 13 { e += 1 }
                    guard e > v else { return nil }
                    let host = String(decoding: b[v..<e], as: UTF8.self)
                    return HostHeader(nameStart: n, valueStart: v, valueLength: e - v, host: host)
                }
            }
            i += 1
        }
        return nil
    }

    static func cut(_ b: [UInt8], at points: [Int]) -> [Segment] {
        let sorted = Array(Set(points.filter { $0 > 0 && $0 < b.count })).sorted()
        var out: [Segment] = []
        var start = 0
        for p in sorted {
            out.append(Segment(bytes: b[start..<p]))
            start = p
        }
        out.append(Segment(bytes: b[start..<b.count]))
        return out
    }
}

// MARK: - Fake ClientHello (SNI spoofing)

enum FakeHello {
    /// A realistic TLS 1.3 ClientHello for `host` (random values, common extensions).
    static func make(host: String) -> [UInt8] {
        func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
        func random(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8.random(in: 0...255) } }
        func ext(_ type: Int, _ body: [UInt8]) -> [UInt8] { u16(type) + u16(body.count) + body }
        let name = Array(host.utf8)
        var exts: [UInt8] = []
        exts += ext(0x0000, u16(name.count + 3) + [0] + u16(name.count) + name)                  // server_name
        exts += ext(0x0017, [])                                                                  // extended_master_secret
        exts += ext(0xff01, [0])                                                                 // renegotiation_info
        exts += ext(0x000a, u16(8) + u16(0x001d) + u16(0x0017) + u16(0x0018) + u16(0x0019))     // supported_groups
        exts += ext(0x000b, [1, 0])                                                              // ec_point_formats
        exts += ext(0x0023, [])                                                                  // session_ticket
        exts += ext(0x0010, u16(14) + [2] + Array("h2".utf8) + [8] + Array("http/1.1".utf8))   // ALPN
        exts += ext(0x0005, [1, 0, 0, 0, 0])                                                     // status_request
        let sigs = [0x0403, 0x0804, 0x0401, 0x0503, 0x0805, 0x0501, 0x0806, 0x0601]
        exts += ext(0x000d, u16(sigs.count * 2) + sigs.flatMap(u16))                             // signature_algorithms
        exts += ext(0x0033, u16(36) + u16(0x001d) + u16(32) + random(32))                        // key_share (x25519)
        exts += ext(0x002d, [1, 1])                                                              // psk_key_exchange_modes
        exts += ext(0x002b, [4] + u16(0x0304) + u16(0x0303))                                     // supported_versions
        let suites = [0x1301, 0x1302, 0x1303, 0xc02b, 0xc02f, 0xc02c, 0xc030, 0xcca9, 0xcca8, 0xc013, 0xc014, 0x009c, 0x009d, 0x002f, 0x0035]
        var hello: [UInt8] = u16(0x0303) + random(32) + [32] + random(32)
        hello += u16(suites.count * 2) + suites.flatMap(u16)
        hello += [1, 0]
        hello += u16(exts.count) + exts
        let hs: [UInt8] = [1, UInt8(hello.count >> 16 & 0xff), UInt8(hello.count >> 8 & 0xff), UInt8(hello.count & 0xff)] + hello
        return [0x16, 3, 1] + u16(hs.count) + hs
    }
}

/// Sends fake TCP segments for an established connection through a raw socket (root only).
///
/// The sequence numbers come from the private `TCP_INFO` socket option (xnu `struct tcp_info`: tcpi_state@0,
/// tcpi_snd_nxt@52, tcpi_rcv_nxt@56). The fake carries the next sequence number the server expects, so the censor
/// takes it for the real ClientHello; a low TTL (and optionally a stale sequence number) keeps it from the server.
final class RawInjector: @unchecked Sendable {
    static let TCP_INFO: Int32 = 0x200
    private let lock = NSLock()
    private var raw4: Int32 = -1
    private(set) var lastError: String?
    private(set) var sent = 0

    struct SeqState { var sndNxt: UInt32; var rcvNxt: UInt32; var state: UInt8 }

    static func tcpState(_ fd: Int32) -> SeqState? {
        var buf = [UInt8](repeating: 0, count: 512)
        var len = socklen_t(buf.count)
        let r = buf.withUnsafeMutableBytes { getsockopt(fd, IPPROTO_TCP, TCP_INFO, $0.baseAddress, &len) }
        guard r == 0, len >= 60 else { return nil }
        func u32(_ o: Int) -> UInt32 { buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) } }
        return SeqState(sndNxt: u32(52), rcvNxt: u32(56), state: buf[0])
    }

    /// Injects `payload` as data of the connection on `fd`. Returns false (and records why) when it cannot.
    @discardableResult
    func inject(on fd: Int32, payload: [UInt8], ttl: Int, badSeq: Bool, boundIf: UInt32?) -> Bool {
        guard let st = Self.tcpState(fd) else { return fail("TCP_INFO could not be read") }
        guard st.state == 4 else { return fail("not connected (state \(st.state))") }     // TCPS_ESTABLISHED
        guard let local = SockAddr.local(fd), let remote = SockAddr.peer(fd), local.family == remote.family else {
            return fail("addresses could not be read")
        }
        let seq = badSeq ? st.sndNxt &- 10_000 : st.sndNxt
        let tcp = Self.tcpSegment(src: local, dst: remote, seq: seq, ack: st.rcvNxt, payload: payload)
        if local.family == AF_INET {
            return sendIPv4(tcp: tcp, src: local, dst: remote, ttl: ttl, boundIf: boundIf)
        }
        return sendIPv6(tcp: tcp, src: local, dst: remote, ttl: ttl, boundIf: boundIf)
    }

    private func fail(_ msg: String) -> Bool {
        lock.lock()
        lastError = msg
        lock.unlock()
        return false
    }

    /// TCP header (20 bytes, PSH|ACK) + payload, with a correct checksum.
    static func tcpSegment(src: SockAddr, dst: SockAddr, seq: UInt32, ack: UInt32, payload: [UInt8]) -> [UInt8] {
        var h = [UInt8](repeating: 0, count: 20)
        h[0] = UInt8(src.port >> 8); h[1] = UInt8(src.port & 0xff)
        h[2] = UInt8(dst.port >> 8); h[3] = UInt8(dst.port & 0xff)
        for i in 0..<4 { h[4 + i] = UInt8(seq >> (24 - 8 * UInt32(i)) & 0xff); h[8 + i] = UInt8(ack >> (24 - 8 * UInt32(i)) & 0xff) }
        h[12] = 0x50                       // data offset 5 words
        h[13] = 0x18                       // PSH | ACK
        h[14] = 0x08; h[15] = 0x04         // window 2052
        var seg = h + payload
        let sum = checksum(pseudo: pseudoHeader(src: src, dst: dst, length: seg.count), seg)
        seg[16] = UInt8(sum >> 8); seg[17] = UInt8(sum & 0xff)
        return seg
    }

    static func pseudoHeader(src: SockAddr, dst: SockAddr, length: Int) -> [UInt8] {
        if src.family == AF_INET {
            return src.ip + dst.ip + [0, UInt8(IPPROTO_TCP), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)]
        }
        return src.ip + dst.ip + [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff), 0, 0, 0, UInt8(IPPROTO_TCP)]
    }

    static func checksum(pseudo: [UInt8], _ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        func add(_ b: [UInt8]) {
            var i = 0
            while i + 1 < b.count { sum &+= UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
            if i < b.count { sum &+= UInt32(b[i]) << 8 }
        }
        add(pseudo)
        add(data)
        while sum >> 16 != 0 { sum = (sum & 0xffff) &+ (sum >> 16) }
        let r = ~UInt16(sum & 0xffff)
        return r == 0 ? 0xffff : r
    }

    private func sendIPv4(tcp: [UInt8], src: SockAddr, dst: SockAddr, ttl: Int, boundIf: UInt32?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if raw4 < 0 {
            raw4 = socket(AF_INET, SOCK_RAW, IPPROTO_RAW)
            guard raw4 >= 0 else { lastError = "raw socket could not be opened: \(errnoMessage())"; return false }
            Sock.setInt(raw4, IPPROTO_IP, IP_HDRINCL, 1)
        }
        // BSD raw sockets take ip_len and ip_off in host byte order; the kernel fills in the header checksum.
        let total = 20 + tcp.count
        var ip = [UInt8](repeating: 0, count: 20)
        ip[0] = 0x45
        withUnsafeBytes(of: UInt16(total)) { ip[2] = $0[0]; ip[3] = $0[1] }
        let id = UInt16.random(in: 1...0xffff)
        ip[4] = UInt8(id >> 8); ip[5] = UInt8(id & 0xff)
        withUnsafeBytes(of: UInt16(0x4000)) { ip[6] = $0[0]; ip[7] = $0[1] }   // don't fragment
        ip[8] = UInt8(max(1, min(255, ttl)))
        ip[9] = UInt8(IPPROTO_TCP)
        for i in 0..<4 { ip[12 + i] = src.ip[i]; ip[16 + i] = dst.ip[i] }
        let packet = ip + tcp
        if let b = boundIf { Sock.setInt(raw4, IPPROTO_IP, IP_BOUND_IF, Int32(b)) } else { Sock.setInt(raw4, IPPROTO_IP, IP_BOUND_IF, 0) }
        let n = dst.with(port: 0).withSockaddr { sa, len in packet.withUnsafeBytes { sendto(raw4, $0.baseAddress, $0.count, 0, sa, len) } }
        guard n == packet.count else { lastError = "fake packet could not be sent: \(errnoMessage())"; return false }
        sent += 1
        return true
    }

    private func sendIPv6(tcp: [UInt8], src: SockAddr, dst: SockAddr, ttl: Int, boundIf: UInt32?) -> Bool {
        let fd = socket(AF_INET6, SOCK_RAW, IPPROTO_TCP)
        guard fd >= 0 else { return fail("raw IPv6 socket could not be opened: \(errnoMessage())") }
        defer { close(fd) }
        Sock.setInt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, Int32(max(1, min(255, ttl))))
        if let b = boundIf { Sock.setInt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, Int32(b)) }
        _ = src.with(port: 0).withSockaddr { bind(fd, $0, $1) }
        let n = dst.with(port: 0).withSockaddr { sa, len in tcp.withUnsafeBytes { sendto(fd, $0.baseAddress, $0.count, 0, sa, len) } }
        guard n == tcp.count else { return fail("fake IPv6 packet could not be sent: \(errnoMessage())") }
        lock.lock()
        sent += 1
        lock.unlock()
        return true
    }
}
