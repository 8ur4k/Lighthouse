import Foundation
import Darwin

// MARK: - Raw bytes

/// Bounds-checked byte access over a captured packet.
struct PacketBytes {
    let p: UnsafePointer<UInt8>
    let count: Int

    @inline(__always) func u8(_ i: Int) -> Int? { (i >= 0 && i < count) ? Int(p[i]) : nil }
    @inline(__always) func be16(_ i: Int) -> Int? { (i >= 0 && i + 1 < count) ? (Int(p[i]) << 8) | Int(p[i + 1]) : nil }

    func le32(_ i: Int) -> UInt32? {
        guard i >= 0, i + 3 < count else { return nil }
        return UInt32(p[i]) | (UInt32(p[i + 1]) << 8) | (UInt32(p[i + 2]) << 16) | (UInt32(p[i + 3]) << 24)
    }

    /// Printable ASCII without spaces (hostnames, DNS labels).
    func ascii(_ i: Int, _ n: Int) -> String? {
        guard i >= 0, n > 0, i + n <= count else { return nil }
        var s = ""
        s.reserveCapacity(n)
        for k in 0..<n {
            let c = p[i + k]
            guard c > 0x20, c < 0x7f else { return nil }
            s.unicodeScalars.append(UnicodeScalar(c))
        }
        return s
    }

    func cString(_ i: Int, max: Int) -> String {
        var bytes: [UInt8] = []
        var k = 0
        while k < max, i + k < count, p[i + k] != 0 { bytes.append(p[i + k]); k += 1 }
        return String(decoding: bytes, as: UTF8.self)
    }

    func ipv4(_ i: Int) -> String? {
        guard i >= 0, i + 3 < count else { return nil }
        return "\(p[i]).\(p[i + 1]).\(p[i + 2]).\(p[i + 3])"
    }

    func ipv6(_ i: Int) -> String? {
        guard i >= 0, i + 15 < count else { return nil }
        var buf = [CChar](repeating: 0, count: 64)
        guard inet_ntop(AF_INET6, p + i, &buf, socklen_t(buf.count)) != nil else { return nil }
        return buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}

// MARK: - pktap / IP / TCP / UDP

struct ParsedPacket {
    var pid: Int32
    var epid: Int32
    var proc: String
    var eproc: String
    var outbound: Bool
    var proto: Int
    var isV6: Bool
    var src: String
    var dst: String
    var sport: Int
    var dport: Int
    var tcpFlags: Int
    var payloadStart: Int
    var payloadEnd: Int
    var length: Int
    /// Offset of the IP header in the captured record (after pktap + link headers).
    var ipStart: Int = 0

    /// The app the traffic belongs to: the "effective" (delegating) process when the kernel recorded one,
    /// e.g. the app behind an mDNSResponder DNS query or an nsurlsessiond download.
    var appPid: Int32 { epid > 0 ? epid : pid }
    var appName: String { epid > 0 && !eproc.isEmpty ? eproc : proc }
}

enum PacketParser {
    /// Parses one record captured on a pktap interface: Apple's pktap header (process metadata),
    /// then the original link header, IPv4/IPv6 and TCP/UDP.
    static func parse(_ b: PacketBytes) -> ParsedPacket? {
        guard let hlen32 = b.le32(0), let dlt = b.le32(8) else { return nil }
        let hl = Int(hlen32)
        guard hl >= 108, hl < b.count else { return nil }
        let flags = b.le32(36) ?? 0
        let pid = Int32(bitPattern: b.le32(52) ?? 0)
        let comm = b.cString(56, max: 17)
        let epid = Int32(bitPattern: b.le32(84) ?? 0)
        let ecomm = b.cString(88, max: 17)

        var off = hl
        switch dlt {
        case 1:                       // Ethernet (Wi‑Fi included)
            guard var ethertype = b.be16(off + 12) else { return nil }
            off += 14
            if ethertype == 0x8100, let inner = b.be16(off + 2) { ethertype = inner; off += 4 }
            guard ethertype == 0x0800 || ethertype == 0x86DD else { return nil }
        case 0, 108:                  // loopback / utun (VPN): 4-byte address family
            off += 4
        default:                      // raw IP and others
            break
        }
        if !looksLikeIP(b, off) {
            guard let alt = [hl, hl + 4, hl + 14].first(where: { looksLikeIP(b, $0) }) else { return nil }
            off = alt
        }

        let version = (b.u8(off) ?? 0) >> 4
        var proto = 0, l4 = -1, ipEnd = b.count, length = 0
        let src: String, dst: String
        if version == 4 {
            guard let vihl = b.u8(off), let total = b.be16(off + 2), let pr = b.u8(off + 9),
                  let s = b.ipv4(off + 12), let d = b.ipv4(off + 16) else { return nil }
            proto = pr
            src = s
            dst = d
            length = total
            if total > 0 { ipEnd = min(b.count, off + total) }
            let fragOffset = (b.be16(off + 6) ?? 0) & 0x1fff
            if fragOffset == 0 { l4 = off + (vihl & 0x0f) * 4 }
        } else {
            guard let plen = b.be16(off + 4), var nh = b.u8(off + 6),
                  let s = b.ipv6(off + 8), let d = b.ipv6(off + 24) else { return nil }
            src = s
            dst = d
            var pos = off + 40
            var hops = 0
            while nh == 0 || nh == 43 || nh == 60 || nh == 44, hops < 6 {
                guard let next = b.u8(pos) else { return nil }
                if nh == 44 {
                    pos += 8
                } else {
                    guard let ext = b.u8(pos + 1) else { return nil }
                    pos += 8 * (ext + 1)
                }
                nh = next
                hops += 1
            }
            proto = nh
            l4 = pos
            length = 40 + plen
            if plen > 0 { ipEnd = min(b.count, off + 40 + plen) }
        }

        var sport = 0, dport = 0, tflags = 0
        var payloadStart = ipEnd
        if l4 >= 0, proto == 6, let sp = b.be16(l4), let dp = b.be16(l4 + 2), let doff = b.u8(l4 + 12), let fl = b.u8(l4 + 13) {
            sport = sp
            dport = dp
            tflags = fl
            payloadStart = min(ipEnd, l4 + (doff >> 4) * 4)
        } else if l4 >= 0, proto == 17, let sp = b.be16(l4), let dp = b.be16(l4 + 2) {
            sport = sp
            dport = dp
            payloadStart = min(ipEnd, l4 + 8)
        }
        let outbound = (flags & 0x2) != 0 || (flags & 0x1) == 0
        return ParsedPacket(pid: pid, epid: epid, proc: comm, eproc: ecomm, outbound: outbound, proto: proto, isV6: version == 6,
                            src: src, dst: dst, sport: sport, dport: dport, tcpFlags: tflags,
                            payloadStart: payloadStart, payloadEnd: ipEnd, length: length, ipStart: off)
    }

    private static func looksLikeIP(_ b: PacketBytes, _ off: Int) -> Bool {
        guard let v = b.u8(off) else { return false }
        if v >> 4 == 4 { return (v & 0x0f) >= 5 }
        return v >> 4 == 6
    }
}

// MARK: - DNS

enum DNS {
    struct Message {
        var response: Bool
        var name: String
        var qtype: Int
        var answers: [(type: Int, value: String)]
    }

    static func typeName(_ t: Int) -> String {
        switch t {
        case 1: return "A"
        case 2: return "NS"
        case 5: return "CNAME"
        case 6: return "SOA"
        case 12: return "PTR"
        case 15: return "MX"
        case 16: return "TXT"
        case 28: return "AAAA"
        case 33: return "SRV"
        case 64: return "SVCB"
        case 65: return "HTTPS"
        default: return "TYPE\(t)"
        }
    }

    /// Reads a (possibly compressed) domain name. Returns the name and the offset just after it.
    static func readName(_ b: PacketBytes, base: Int, end: Int, at start: Int) -> (name: String, next: Int)? {
        var labels: [String] = []
        var i = start
        var next = -1
        var jumps = 0
        while true {
            guard i < end, let len = b.u8(i) else { return nil }
            if len == 0 {
                if next < 0 { next = i + 1 }
                break
            }
            if (len & 0xC0) == 0xC0 {
                guard let lo = b.u8(i + 1) else { return nil }
                if next < 0 { next = i + 2 }
                i = base + (((len & 0x3F) << 8) | lo)
                jumps += 1
                if jumps > 16 { return nil }
                continue
            }
            guard len <= 63, i + 1 + len <= end, let label = b.ascii(i + 1, len) else { return nil }
            labels.append(label.lowercased())
            if labels.count > 40 { return nil }
            i += 1 + len
        }
        return (labels.joined(separator: "."), next)
    }

    static func parse(_ b: PacketBytes, start: Int, end: Int) -> Message? {
        guard end - start >= 12, let flags = b.be16(start + 2), let qd = b.be16(start + 4), let an = b.be16(start + 6) else { return nil }
        guard qd == 1, ((flags >> 11) & 0xF) == 0 else { return nil }
        guard let q = readName(b, base: start, end: end, at: start + 12), !q.name.isEmpty, let qtype = b.be16(q.next) else { return nil }
        var msg = Message(response: (flags & 0x8000) != 0, name: q.name, qtype: qtype, answers: [])
        guard msg.response else { return msg }
        var i = q.next + 4
        for _ in 0..<min(an, 48) {
            guard let rr = readName(b, base: start, end: end, at: i), let type = b.be16(rr.next), let rdlen = b.be16(rr.next + 8) else { break }
            let rd = rr.next + 10
            guard rd + rdlen <= end else { break }
            if type == 1, rdlen == 4, let ip = b.ipv4(rd) {
                msg.answers.append((1, ip))
            } else if type == 28, rdlen == 16, let ip = b.ipv6(rd) {
                msg.answers.append((28, ip))
            } else if type == 5, let cn = readName(b, base: start, end: end, at: rd) {
                msg.answers.append((5, cn.name))
            }
            i = rd + rdlen
        }
        return msg
    }

    /// Names worth reporting (skips mDNS, reverse lookups and bare labels).
    static func interesting(_ name: String) -> Bool {
        guard name.contains("."), !name.hasSuffix(".local"), !name.hasSuffix(".arpa"), !name.hasSuffix(".localdomain") else { return false }
        return true
    }
}

// MARK: - TLS / HTTP

enum TLSSniffer {
    /// Server name (SNI) from a TLS ClientHello at the start of a TCP payload; nil if absent or cut off.
    static func serverName(_ b: PacketBytes, start: Int, end: Int) -> String? {
        guard b.u8(start) == 0x16, b.u8(start + 1) == 3, b.u8(start + 5) == 1 else { return nil }
        var i = start + 9              // record header (5) + handshake header (4)
        i += 34                        // legacy_version (2) + random (32)
        guard let sid = b.u8(i) else { return nil }
        i += 1 + sid
        guard let suites = b.be16(i) else { return nil }
        i += 2 + suites
        guard let comp = b.u8(i) else { return nil }
        i += 1 + comp
        guard let extLen = b.be16(i) else { return nil }
        i += 2
        let extEnd = min(end, i + extLen)
        while i + 4 <= extEnd {
            guard let type = b.be16(i), let len = b.be16(i + 2) else { return nil }
            let d = i + 4
            if type == 0 {
                guard let nameType = b.u8(d + 2), nameType == 0, let nameLen = b.be16(d + 3), nameLen > 0, nameLen <= 253,
                      let name = b.ascii(d + 5, nameLen) else { return nil }
                let host = name.lowercased()
                return validHostname(host) ? host : nil
            }
            i = d + len
        }
        return nil
    }
}

enum HTTPSniffer {
    private static let methods: [[UInt8]] = ["GET ", "POST ", "PUT ", "HEAD ", "DELETE ", "OPTIONS ", "PATCH "].map { Array($0.utf8) }

    static func request(_ b: PacketBytes, start: Int, end: Int) -> (method: String, host: String, path: String)? {
        guard end - start >= 16 else { return nil }
        var method: [UInt8]?
        for m in methods where start + m.count <= end {
            var same = true
            for k in 0..<m.count where b.p[start + k] != m[k] { same = false; break }
            if same { method = m; break }
        }
        guard let method else { return nil }
        let limit = min(end, start + 3000)
        let text = String(decoding: UnsafeBufferPointer(start: b.p + start, count: limit - start), as: UTF8.self)
        let firstLine = text.prefix { !$0.isNewline }
        let parts = firstLine.split(separator: " ")
        let path = parts.count > 1 ? String(parts[1].prefix(160)) : "/"
        guard let r = text.range(of: "\r\nhost:", options: .caseInsensitive) else { return nil }
        var host = String(text[r.upperBound...].prefix { !$0.isNewline }).trimmed.lowercased()
        if !host.hasPrefix("["), let colon = host.lastIndex(of: ":") { host = String(host[..<colon]) }
        guard validHostname(host) else { return nil }
        return (String(decoding: method.dropLast(), as: UTF8.self), host, path)
    }
}

// MARK: - fs_usage

enum FSUsageParser {
    struct Event {
        var time: Double
        var op: String
        var path: String
        var bytes: Int64
        var process: String
    }

    private static let importantOps: Set<String> = ["write", "pwrite", "writev", "rename", "renameat", "renamex_np", "unlink", "unlinkat",
                                                    "rmdir", "mkdir", "mkdirat", "truncate", "ftruncate", "exchangedata", "clonefile",
                                                    "clonefileat", "fclonefileat", "link", "symlink", "chmod", "chown", "fsync",
                                                    "creat", "copyfile", "fcopyfile", "open_w", "open_c"]

    /// Change calls that carry a path (a plain `write` goes through a descriptor and has none).
    private static let pathChangeOps: Set<String> = ["rename", "renameat", "renamex_np", "unlink", "unlinkat", "rmdir", "mkdir", "mkdirat",
                                                     "truncate", "exchangedata", "clonefile", "clonefileat", "link", "symlink", "chmod",
                                                     "chown", "creat", "copyfile", "open"]

    /// The lines of raw fs_usage output whose call changes a file (opens only when opened for writing), picked from
    /// the bytes without decoding the rest.
    static func changeLines(_ data: Data) -> [String] {
        var out: [String] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let n = raw.count
            var start = 0
            while start < n {
                var end = start
                while end < n && base[end] != 0x0A { end += 1 }
                defer { start = end + 1 }
                // Second token = the call.
                var i = start
                while i < end && base[i] == 0x20 { i += 1 }
                while i < end && base[i] != 0x20 { i += 1 }
                while i < end && base[i] == 0x20 { i += 1 }
                let opStart = i
                while i < end && base[i] != 0x20 { i += 1 }
                let opLen = i - opStart
                guard opLen >= 4, opLen <= 12 else { continue }
                let first = base[opStart]
                if first == 0x57 {   // "WrData" / "WrMeta"
                    guard opLen >= 6, base[opStart + 1] == 0x72 else { continue }
                } else {
                    let op = String(decoding: UnsafeBufferPointer(start: base + opStart, count: opLen), as: UTF8.self)
                    guard pathChangeOps.contains(op) else { continue }
                    if op == "open" {
                        // The mode, e.g. "(_WC_T___)": only opens for writing.
                        var j = i, writing = false
                        while j < end && base[j] != 0x28 && base[j] != 0x2F { j += 1 }
                        if j < end && base[j] == 0x28 {
                            j += 1
                            while j < end && base[j] != 0x29 { if base[j] == 0x57 { writing = true; break }; j += 1 }
                        }
                        guard writing else { continue }
                    }
                }
                out.append(String(decoding: UnsafeBufferPointer(start: base + start, count: end - start), as: UTF8.self))
            }
        }
        return out
    }

    static func isImportant(_ op: String) -> Bool {
        importantOps.contains(op) || op.hasPrefix("WrData") || op.hasPrefix("WrMeta")
    }

    private static func isElapsed<S: StringProtocol>(_ t: S) -> Bool {
        guard let dot = t.firstIndex(of: ".") else { return false }
        let whole = t[t.startIndex..<dot], frac = t[t.index(after: dot)...]
        return !whole.isEmpty && frac.count == 6 && whole.allSatisfy(\.isNumber) && frac.allSatisfy(\.isNumber)
    }

    /// Parses one line of `fs_usage -w -f filesys`.
    static func parse<S: StringProtocol>(_ line: S, dayStart: Double = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970) -> Event? {
        let tokens = line.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 4 else { return nil }
        let timeParts = tokens[0].split(separator: ":")
        guard timeParts.count == 3, let h = Double(timeParts[0]), let m = Double(timeParts[1]), let s = Double(timeParts[2]) else { return nil }
        var op = String(tokens[1])
        var elapsedIndex = -1
        var i = tokens.count - 2
        while i >= 2 {
            if isElapsed(tokens[i]) { elapsedIndex = i; break }
            i -= 1
        }
        guard elapsedIndex >= 2 else { return nil }
        var procTokens = tokens[(elapsedIndex + 1)...]
        if procTokens.first == "W" { procTokens = procTokens.dropFirst() }
        var process = procTokens.joined(separator: " ")
        if let dot = process.lastIndex(of: "."), process[process.index(after: dot)...].allSatisfy(\.isNumber) {
            process = String(process[..<dot])
        }
        guard !process.isEmpty else { return nil }
        let middle = Array(tokens[2..<elapsedIndex])
        if middle.contains(where: { $0.hasPrefix("[") }) { return nil }           // failed call (errno shown)
        var bytes: Int64 = 0
        if let b = middle.first(where: { $0.hasPrefix("B=0x") }) { bytes = Int64(b.dropFirst(4), radix: 16) ?? 0 }
        guard var pathIndex = middle.firstIndex(where: { $0.hasPrefix("/") }) else { return nil }
        if middle[pathIndex].hasPrefix("/dev/"), let later = middle[(pathIndex + 1)...].firstIndex(where: { $0.hasPrefix("/") }) {
            pathIndex = later
        }
        let path = middle[pathIndex...].joined(separator: " ")
        // A write happens through a file descriptor (`write F=3`, no path): the path is only on the open. An open for
        // writing ("(_WC_T___)": W = write, C = create) is therefore reported as a change of its own (helper build 2).
        if op == "open", let mode = middle[..<pathIndex].first(where: { $0.hasPrefix("(") && $0.hasSuffix(")") }), mode.contains("W") {
            op = mode.contains("C") ? "open_c" : "open_w"
        }
        var time = dayStart + h * 3600 + m * 60 + s
        if time > Date().timeIntervalSince1970 + 120 { time -= 86_400 }
        return Event(time: time, op: op, path: path, bytes: bytes, process: process)
    }
}
