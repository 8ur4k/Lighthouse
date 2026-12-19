import Foundation
import LighthouseKit

/// Turns a captured IP packet (headers + up to 1 KB of payload, from the helper's packet watcher) into layers a
/// person can read: what each header says, the application protocol (DNS, TLS handshake, QUIC, plain HTTP), the
/// readable text in the payload and a hex dump. Encrypted content (TLS application data, QUIC 1-RTT) stays
/// encrypted: only what travels in the clear is shown, and the explanation says so.
struct DecodedPacket {
    struct Field: Identifiable {
        let id = UUID()
        var name: String
        var value: String
        var note: String? = nil
    }

    struct Layer: Identifiable {
        let id = UUID()
        var title: String
        var symbol: String
        var fields: [Field]
    }

    var layers: [Layer] = []
    /// One plain sentence for the live list ("Encrypted data received · 1.2 KB").
    var summary: String = ""
    /// A short paragraph about what this packet is and what can / cannot be seen in it.
    var explanation: String = ""
    var encrypted = false
    var payload = Data()
    /// Printable text found in the payload (plain HTTP headers, DNS names, certificate names, …).
    var readableText: String?
    var capturedBytes = 0
}

enum PacketDecoder {
    /// Results are cached per packet: the live list asks for the same summaries every second.
    @MainActor private static var cache: [UUID: DecodedPacket] = [:]

    @MainActor
    static func decode(_ p: PacketEvent) -> DecodedPacket {
        if let c = cache[p.id] { return c }
        let d = decodeUncached(p)
        if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
        cache[p.id] = d
        return d
    }

    static func hostName(_ ip: String) -> String? {
        HostResolver.shared.host(ip: ip)?.host
    }

    static func decodeUncached(_ p: PacketEvent) -> DecodedPacket {
        var out = DecodedPacket()
        let outbound = p.direction != "in"
        let remoteIP = p.remoteAddress
        let remoteName = hostName(remoteIP) ?? remoteIP
        let toward = outbound ? "→ \(remoteName)" : "← \(remoteName)"

        guard let raw = p.raw, !raw.isEmpty else {
            out.summary = fallbackSummary(p, toward: toward)
            out.explanation = String(localized: "This packet's content was not received (the helper service may be an old version). Only the header summary is shown: \(p.info.isEmpty ? p.proto : p.info)")
            return out
        }
        let b = [UInt8](raw)
        out.capturedBytes = b.count
        let r = Bytes(b)

        // MARK: IP
        var proto = 0
        var l4 = 0
        var ipEnd = b.count
        let version = (r.u8(0) ?? 0) >> 4
        if version == 4 {
            let ihl = ((r.u8(0) ?? 0) & 0x0f) * 4
            let total = r.be16(2) ?? b.count
            let flags = (r.be16(6) ?? 0) >> 13
            let frag = (r.be16(6) ?? 0) & 0x1fff
            proto = r.u8(9) ?? 0
            l4 = ihl
            ipEnd = min(b.count, max(ihl, total))
            let ttl = r.u8(8) ?? 0
            out.layers.append(.init(title: String(localized: "IPv4 (addressing)"), symbol: "point.3.connected.trianglepath.dotted", fields: [
                .init(name: String(localized: "Source"), value: r.ipv4(12) ?? "?", note: outbound ? "bu Mac" : hostName(r.ipv4(12) ?? "")),
                .init(name: String(localized: "Destination"), value: r.ipv4(16) ?? "?", note: outbound ? hostName(r.ipv4(16) ?? "") : "bu Mac"),
                .init(name: String(localized: "Total length"), value: String(localized: "\(String(total)) bytes")),
                .init(name: String(localized: "TTL (time to live)"), value: String(ttl), note: ttlNote(ttl, outbound: outbound)),
                .init(name: String(localized: "Protocol"), value: protoName(proto)),
                .init(name: String(localized: "Identification"), value: String(format: "0x%04X", r.be16(4) ?? 0)),
                .init(name: "Bayraklar", value: [flags & 0x2 != 0 ? String(localized: "Don't fragment (DF)") : nil, flags & 0x1 != 0 ? String(localized: "More fragments (MF)") : nil].compactMap { $0 }.joined(separator: ", ").ifEmpty("—"),
                      note: flags & 0x2 != 0 ? String(localized: "the packet must not be split on the way") : nil),
                .init(name: String(localized: "Fragment offset"), value: String(frag * 8)),
                .init(name: "DSCP / ECN", value: "\(String((r.u8(1) ?? 0) >> 2)) / \(String((r.u8(1) ?? 0) & 3))"),
                .init(name: String(localized: "Checksum"), value: String(format: "0x%04X", r.be16(10) ?? 0)),
            ]))
            if frag > 0 { l4 = -1 }
        } else if version == 6 {
            let plen = r.be16(4) ?? 0
            var nh = r.u8(6) ?? 0
            var pos = 40
            var hops = 0
            while [0, 43, 60, 44].contains(nh), hops < 6, let next = r.u8(pos) {
                pos += nh == 44 ? 8 : 8 * ((r.u8(pos + 1) ?? 0) + 1)
                nh = next
                hops += 1
            }
            proto = nh
            l4 = pos
            ipEnd = min(b.count, 40 + plen)
            let hl = r.u8(7) ?? 0
            let tc = ((r.be16(0) ?? 0) >> 4) & 0xff
            let flow = ((r.u8(1) ?? 0) & 0x0f) << 16 | (r.be16(2) ?? 0)
            out.layers.append(.init(title: String(localized: "IPv6 (addressing)"), symbol: "point.3.connected.trianglepath.dotted", fields: [
                .init(name: String(localized: "Source"), value: r.ipv6(8) ?? "?", note: outbound ? "bu Mac" : hostName(r.ipv6(8) ?? "")),
                .init(name: String(localized: "Destination"), value: r.ipv6(24) ?? "?", note: outbound ? hostName(r.ipv6(24) ?? "") : "bu Mac"),
                .init(name: String(localized: "Payload length"), value: String(localized: "\(String(plen)) bytes")),
                .init(name: String(localized: "Hop limit"), value: String(hl), note: ttlNote(hl, outbound: outbound)),
                .init(name: String(localized: "Next header"), value: protoName(proto)),
                .init(name: String(localized: "Traffic class"), value: String(tc)),
                .init(name: String(localized: "Flow label"), value: String(format: "0x%05X", flow)),
            ]))
        } else {
            out.summary = fallbackSummary(p, toward: toward)
            out.explanation = String(localized: "The packet was not recognized as IPv4 or IPv6.")
            out.payload = raw
            return out
        }

        // MARK: Transport
        var payloadStart = ipEnd
        var sport = 0, dport = 0, tcpFlags = 0
        if l4 >= 0, proto == 6, let sp = r.be16(l4), let dp = r.be16(l4 + 2) {
            sport = sp; dport = dp
            let seq = r.be32(l4 + 4) ?? 0, ack = r.be32(l4 + 8) ?? 0
            let doff = ((r.u8(l4 + 12) ?? 5) >> 4) * 4
            tcpFlags = r.u8(l4 + 13) ?? 0
            let win = r.be16(l4 + 14) ?? 0
            payloadStart = min(ipEnd, l4 + doff)
            var fields: [DecodedPacket.Field] = [
                .init(name: String(localized: "Source port"), value: String(sp), note: PortNames.name(sp, udp: false)),
                .init(name: String(localized: "Destination port"), value: String(dp), note: PortNames.name(dp, udp: false)),
                .init(name: "Bayraklar", value: tcpFlagNames(tcpFlags), note: tcpFlagNote(tcpFlags)),
                .init(name: String(localized: "Sequence no."), value: String(seq), note: String(localized: "number of the sender's first byte in this packet")),
                .init(name: String(localized: "Ack no."), value: tcpFlags & 0x10 != 0 ? String(ack) : "—", note: tcpFlags & 0x10 != 0 ? String(localized: "everything up to here was received from the other side") : nil),
                .init(name: String(localized: "Window"), value: "\(String(win))", note: String(localized: "data the receiver can accept right now (before the scale factor)")),
                .init(name: String(localized: "Header length"), value: String(localized: "\(String(doff)) bytes")),
            ]
            let opts = tcpOptions(r, from: l4 + 20, to: min(ipEnd, l4 + doff))
            if !opts.isEmpty { fields.append(.init(name: String(localized: "Options"), value: opts.joined(separator: ", "))) }
            out.layers.append(.init(title: String(localized: "TCP (reliable stream)"), symbol: "arrow.left.arrow.right", fields: fields))
        } else if l4 >= 0, proto == 17, let sp = r.be16(l4), let dp = r.be16(l4 + 2) {
            sport = sp; dport = dp
            payloadStart = min(ipEnd, l4 + 8)
            out.layers.append(.init(title: String(localized: "UDP (fast, connectionless)"), symbol: "paperplane", fields: [
                .init(name: String(localized: "Source port"), value: String(sp), note: PortNames.name(sp, udp: true)),
                .init(name: String(localized: "Destination port"), value: String(dp), note: PortNames.name(dp, udp: true)),
                .init(name: String(localized: "Length"), value: String(localized: "\(String(r.be16(l4 + 4) ?? 0)) bytes")),
            ]))
        } else if l4 >= 0, proto == 1 || proto == 58, let t = r.u8(l4), let c = r.u8(l4 + 1) {
            payloadStart = min(ipEnd, l4 + 8)
            let name = icmpName(type: t, code: c, v6: proto == 58)
            out.layers.append(.init(title: proto == 58 ? String(localized: "ICMPv6 (network message)") : String(localized: "ICMP (network message)"), symbol: "dot.radiowaves.left.and.right", fields: [
                .init(name: String(localized: "Type"), value: "\(String(t)) / \(String(c))", note: name),
            ]))
            out.summary = "\(name) \(toward)"
            out.explanation = String(localized: "The network's own control message (like ping or \"unreachable\" notices). It carries no app data.")
        }

        let payloadEnd = max(payloadStart, min(ipEnd, b.count))
        let payload = Array(b[min(payloadStart, b.count)..<payloadEnd])
        out.payload = Data(payload)
        let fullPayload = max(0, p.length - (payloadStart))
        let sizeText = Fmt.bytes(Int64(max(fullPayload, payload.count)))

        // MARK: Application layer
        let pl = Bytes(payload)
        if proto == 17 && (sport == 53 || dport == 53 || sport == 5353 || dport == 5353), let dns = DNSInfo.parse(pl, from: 0) {
            out.layers.append(dns.layer(mdns: sport == 5353 || dport == 5353))
            out.summary = dns.summary
            out.explanation = String(localized: "DNS is like an address book: the app asks for the IP address of a domain name. DNS usually travels unencrypted, so the site being visited can be read from it.")
        } else if proto == 6 && (sport == 53 || dport == 53), payload.count > 2, let dns = DNSInfo.parse(pl, from: 2) {
            out.layers.append(dns.layer(mdns: false))
            out.summary = dns.summary
            out.explanation = String(localized: "DNS query/answer over TCP.")
        } else if proto == 6, !payload.isEmpty, let tls = TLSInfo.parse(pl) {
            out.layers.append(tls.layer)
            out.encrypted = tls.hasAppData
            out.summary = tls.summary(outbound: outbound, remote: remoteName, size: sizeText)
            out.explanation = tls.explanation
        } else if proto == 6, !payload.isEmpty, let http = HTTPInfo.parse(payload) {
            out.layers.append(http.layer)
            out.summary = http.summary(outbound: outbound, remote: remoteName)
            out.explanation = String(localized: "Unencrypted HTTP: the content travels openly on the network, so all of it can be read. Someone on the same network can see it too.")
        } else if proto == 17 && (sport == 443 || dport == 443), !payload.isEmpty {
            let q = QUICInfo.parse(pl)
            out.layers.append(q.layer)
            out.encrypted = true
            out.summary = (outbound ? String(localized: "Encrypted HTTP/3 data sent") : String(localized: "Encrypted HTTP/3 data received")) + " · \(sizeText) \(toward)"
            if q.longHeader { out.summary = "HTTP/3 (QUIC) \(q.typeName) \(toward)" }
            out.explanation = String(localized: "QUIC carries HTTP/3 and encrypts almost everything; only connection IDs and the version are visible. Even on this Mac the content can't be decrypted without the keys.")
        } else if proto == 6 {
            if payload.isEmpty {
                out.summary = tcpSummary(tcpFlags, outbound: outbound, toward: toward)
                out.explanation = tcpExplanation(tcpFlags)
            } else {
                let encryptedLooking = looksEncrypted(payload)
                out.encrypted = encryptedLooking && (sport == 443 || dport == 443 || sport == 993 || dport == 993 || sport == 5223 || dport == 5223)
                if out.encrypted {
                    out.summary = (outbound ? String(localized: "Encrypted data sent") : String(localized: "Encrypted data received")) + " · \(sizeText) \(toward)"
                    out.explanation = String(localized: "Continuation of an earlier TLS record: the content is encrypted. A record is split across several packets; its header is in the first one.")
                } else {
                    out.summary = (outbound ? String(localized: "Data sent") : String(localized: "Data received")) + " · \(sizeText) \(toward)"
                    out.explanation = encryptedLooking
                        ? String(localized: "The data looks random; most likely encrypted or compressed.")
                        : String(localized: "Data that looks unencrypted: see the readable text below.")
                }
            }
        } else if proto == 17, out.summary.isEmpty {
            let svc = PortNames.name(outbound ? dport : sport, udp: true)
            out.summary = (outbound ? String(localized: "UDP sent") : String(localized: "UDP received")) + "\(svc.map { " (\($0))" } ?? "") · \(sizeText) \(toward)"
            out.explanation = looksEncrypted(payload) ? String(localized: "The data looks random; most likely encrypted (e.g. VPN, voice/video call).") : String(localized: "UDP data that looks unencrypted.")
        }
        if out.summary.isEmpty { out.summary = fallbackSummary(p, toward: toward) }

        out.readableText = readableStrings(payload)
        if out.encrypted && fullPayload > payload.count {
            out.explanation += String(localized: " The first \(Fmt.bytes(Int64(payload.count))) of the packet was received.")
        }
        return out
    }

    // MARK: Helpers

    static func fallbackSummary(_ p: PacketEvent, toward: String) -> String {
        let base = p.info.isEmpty ? (p.direction == "in" ? String(localized: "\(p.proto) received") : String(localized: "\(p.proto) sent")) : p.info
        return "\(base) \(toward)"
    }

    static func protoName(_ p: Int) -> String {
        switch p {
        case 6: return "TCP (6)"
        case 17: return "UDP (17)"
        case 1: return "ICMP (1)"
        case 58: return "ICMPv6 (58)"
        case 50: return "ESP / IPsec (50)"
        case 47: return "GRE (47)"
        default: return String(p)
        }
    }

    static func ttlNote(_ ttl: Int, outbound: Bool) -> String {
        if outbound { return String(localized: "how many routers it may pass") }
        let start = ttl <= 64 ? 64 : (ttl <= 128 ? 128 : 255)
        return String(localized: "came from about \(start - ttl) routers away")
    }

    static func tcpFlagNames(_ f: Int) -> String {
        var s: [String] = []
        if f & 0x02 != 0 { s.append("SYN") }
        if f & 0x10 != 0 { s.append("ACK") }
        if f & 0x08 != 0 { s.append("PSH") }
        if f & 0x01 != 0 { s.append("FIN") }
        if f & 0x04 != 0 { s.append("RST") }
        if f & 0x20 != 0 { s.append("URG") }
        if f & 0x40 != 0 { s.append("ECE") }
        if f & 0x80 != 0 { s.append("CWR") }
        return s.isEmpty ? "—" : s.joined(separator: " ")
    }

    static func tcpFlagNote(_ f: Int) -> String? {
        if f & 0x04 != 0 { return String(localized: "the connection is cut abruptly") }
        if f & 0x02 != 0 { return f & 0x10 != 0 ? String(localized: "the server accepts the connection") : String(localized: "request to open a connection") }
        if f & 0x01 != 0 { return String(localized: "it has no more data to send, closing") }
        if f & 0x08 != 0 { return String(localized: "pass the data to the app right away") }
        return nil
    }

    static func tcpSummary(_ f: Int, outbound: Bool, toward: String) -> String {
        if f & 0x04 != 0 { return (outbound ? String(localized: "Cut the connection abruptly (RST)") : String(localized: "The other side cut the connection (RST)")) + " \(toward)" }
        if f & 0x02 != 0 && f & 0x10 != 0 { return (outbound ? String(localized: "Connection accepted (SYN-ACK)") : String(localized: "The server accepted the connection (SYN-ACK)")) + " \(toward)" }
        if f & 0x02 != 0 { return (outbound ? String(localized: "Opening a connection (SYN)") : String(localized: "Incoming connection request (SYN)")) + " \(toward)" }
        if f & 0x01 != 0 { return (outbound ? String(localized: "Closing the connection (FIN)") : String(localized: "The other side is closing (FIN)")) + " \(toward)" }
        return (outbound ? String(localized: "Sent an acknowledgement") : String(localized: "Acknowledgement received")) + " \(toward)"
    }

    static func tcpExplanation(_ f: Int) -> String {
        if f & 0x04 != 0 { return String(localized: "RST says the connection was closed at once: the server refused, a firewall cut it or the app gave up.") }
        if f & 0x02 != 0 { return String(localized: "A TCP connection opens in three steps: SYN (request), SYN-ACK (accept), ACK (confirm). This packet is part of that handshake; it carries no data.") }
        if f & 0x01 != 0 { return String(localized: "FIN says there is no more data to send in this direction; the connection is closing cleanly.") }
        return String(localized: "An empty acknowledgement packet: it tells the other side \"everything up to here arrived\". TCP's reliability comes from these acknowledgements; it carries no data.")
    }

    static func tcpOptions(_ r: Bytes, from: Int, to: Int) -> [String] {
        var out: [String] = []
        var i = from
        while i < to, out.count < 8, let kind = r.u8(i) {
            if kind == 0 { break }
            if kind == 1 { i += 1; continue }
            guard let len = r.u8(i + 1), len >= 2 else { break }
            switch kind {
            case 2: out.append("MSS \(String(r.be16(i + 2) ?? 0))")
            case 3: out.append(String(localized: "Window scale ×\(String(1 << min(14, r.u8(i + 2) ?? 0)))"))
            case 4: out.append(String(localized: "SACK permitted"))
            case 5: out.append("SACK")
            case 8: out.append(String(localized: "Timestamp"))
            case 30: out.append("MPTCP")
            case 34: out.append("TCP Fast Open")
            default: out.append(String(localized: "option \(String(kind))"))
            }
            i += len
        }
        return out
    }

    static func icmpName(type t: Int, code c: Int, v6: Bool) -> String {
        if v6 {
            switch t {
            case 1: return String(localized: "Destination unreachable")
            case 2: return String(localized: "Packet too big")
            case 3: return String(localized: "Time exceeded")
            case 128: return String(localized: "Ping request")
            case 129: return String(localized: "Ping reply")
            case 133: return String(localized: "Router solicitation")
            case 134: return String(localized: "Router advertisement")
            case 135: return String(localized: "Neighbor solicitation")
            case 136: return String(localized: "Neighbor advertisement")
            default: return "ICMPv6 \(String(t))"
            }
        }
        switch t {
        case 0: return String(localized: "Ping reply")
        case 3: return c == 3 ? String(localized: "Port closed") : String(localized: "Destination unreachable")
        case 8: return String(localized: "Ping request")
        case 11: return String(localized: "Time exceeded (TTL ran out)")
        default: return "ICMP \(String(t))"
        }
    }

    /// High byte entropy and few printable characters: encrypted or compressed.
    static func looksEncrypted(_ b: [UInt8]) -> Bool {
        guard b.count >= 24 else { return false }
        var counts = [Int](repeating: 0, count: 256)
        var printable = 0
        for x in b {
            counts[Int(x)] += 1
            if (x >= 0x20 && x < 0x7f) || x == 0x0a || x == 0x0d || x == 0x09 { printable += 1 }
        }
        let n = Double(b.count)
        var h = 0.0
        for c in counts where c > 0 { let p = Double(c) / n; h -= p * log2(p) }
        let maxH = log2(min(256, n))
        return Double(printable) / n < 0.8 && h > maxH * 0.82
    }

    /// Runs of printable UTF-8 text (≥ 4 characters), one per line.
    static func readableStrings(_ b: [UInt8]) -> String? {
        guard !b.isEmpty else { return nil }
        var lines: [String] = []
        var run: [UInt8] = []
        func endRun() {
            if run.count >= 4, let s = String(bytes: run, encoding: .utf8) ?? String(bytes: run, encoding: .isoLatin1) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.count >= 4 { lines.append(t) }
            }
            run.removeAll(keepingCapacity: true)
        }
        var i = 0
        while i < b.count {
            let x = b[i]
            if (x >= 0x20 && x < 0x7f) || x == 0x0a || x == 0x0d || x == 0x09 {
                run.append(x)
            } else if x >= 0xc2 && x <= 0xf4, i + 1 < b.count, b[i + 1] & 0xc0 == 0x80 {
                // UTF-8 multi-byte (Turkish letters, …)
                let len = x >= 0xf0 ? 4 : (x >= 0xe0 ? 3 : 2)
                if i + len <= b.count, b[(i + 1)..<(i + len)].allSatisfy({ $0 & 0xc0 == 0x80 }) {
                    run.append(contentsOf: b[i..<(i + len)])
                    i += len
                    continue
                }
                endRun()
            } else {
                endRun()
            }
            i += 1
        }
        endRun()
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// Classic hex dump: offset, 16 bytes, ASCII.
    static func hexDump(_ d: Data, limit: Int = 4096) -> String {
        let b = [UInt8](d.prefix(limit))
        var lines: [String] = []
        var off = 0
        while off < b.count {
            let row = b[off..<min(off + 16, b.count)]
            var hex = row.map { String(format: "%02x", $0) }
            if hex.count > 8 { hex.insert("", at: 8) }
            let hexText = hex.joined(separator: " ").padding(toLength: 49, withPad: " ", startingAt: 0)
            let ascii = String(row.map { ($0 >= 0x20 && $0 < 0x7f) ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%04x  ", off) + hexText + "  " + ascii)
            off += 16
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Byte reader

struct Bytes {
    let b: [UInt8]
    init(_ b: [UInt8]) { self.b = b }
    var count: Int { b.count }
    func u8(_ i: Int) -> Int? { i >= 0 && i < b.count ? Int(b[i]) : nil }
    func be16(_ i: Int) -> Int? { i >= 0 && i + 1 < b.count ? Int(b[i]) << 8 | Int(b[i + 1]) : nil }
    func be24(_ i: Int) -> Int? { i >= 0 && i + 2 < b.count ? Int(b[i]) << 16 | Int(b[i + 1]) << 8 | Int(b[i + 2]) : nil }
    func be32(_ i: Int) -> UInt32? {
        guard i >= 0, i + 3 < b.count else { return nil }
        return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    func slice(_ i: Int, _ n: Int) -> [UInt8]? { i >= 0 && n >= 0 && i + n <= b.count ? Array(b[i..<(i + n)]) : nil }
    func ipv4(_ i: Int) -> String? { slice(i, 4).map { $0.map(String.init).joined(separator: ".") } }
    func ipv6(_ i: Int) -> String? {
        guard var raw = slice(i, 16) else { return nil }
        var buf = [CChar](repeating: 0, count: 64)
        return raw.withUnsafeMutableBytes { p in
            inet_ntop(AF_INET6, p.baseAddress, &buf, socklen_t(buf.count)) != nil ? String(cString: buf) : nil
        }
    }
    func ascii(_ i: Int, _ n: Int) -> String? { slice(i, n).flatMap { String(bytes: $0, encoding: .utf8) } }
}


// MARK: - DNS

struct DNSInfo {
    var response: Bool
    var id: Int
    var rcode: Int
    var questions: [(name: String, type: String)]
    var answers: [(name: String, type: String, ttl: Int, data: String)]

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
        default: return String(localized: "type \(String(t))")
        }
    }

    static func parse(_ r: Bytes, from base: Int) -> DNSInfo? {
        guard let id = r.be16(base), let flags = r.be16(base + 2), let qd = r.be16(base + 4), let an = r.be16(base + 6),
              qd <= 16, an <= 64, qd + an > 0 else { return nil }
        var pos = base + 12
        var qs: [(String, String)] = []
        for _ in 0..<qd {
            guard let (name, next) = readName(r, pos, base: base), let t = r.be16(next) else { return nil }
            qs.append((name, typeName(t)))
            pos = next + 4
        }
        var ans: [(String, String, Int, String)] = []
        for _ in 0..<an {
            guard let (name, next) = readName(r, pos, base: base), let t = r.be16(next), let ttl = r.be32(next + 4),
                  let rdlen = r.be16(next + 8) else { break }
            let rd = next + 10
            var data = String(localized: "\(String(rdlen)) bytes")
            if t == 1, rdlen == 4 { data = r.ipv4(rd) ?? data }
            else if t == 28, rdlen == 16 { data = r.ipv6(rd) ?? data }
            else if [5, 2, 12].contains(t) { data = readName(r, rd, base: base)?.0 ?? data }
            ans.append((name, typeName(t), Int(ttl), data))
            pos = rd + rdlen
        }
        return DNSInfo(response: flags & 0x8000 != 0, id: id, rcode: flags & 0x0f, questions: qs, answers: ans)
    }

    static func readName(_ r: Bytes, _ start: Int, base: Int) -> (String, Int)? {
        var labels: [String] = []
        var pos = start
        var end: Int?
        var jumps = 0
        while let len = r.u8(pos) {
            if len == 0 { return (labels.joined(separator: ".").ifEmptyRoot, end ?? pos + 1) }
            if len & 0xc0 == 0xc0 {
                guard let ptr = r.be16(pos), jumps < 16 else { return nil }
                if end == nil { end = pos + 2 }
                pos = base + (ptr & 0x3fff)
                jumps += 1
                continue
            }
            guard len < 64, let s = r.ascii(pos + 1, len) else { return nil }
            labels.append(s)
            pos += len + 1
        }
        return nil
    }

    var summary: String {
        let q = questions.first
        if !response { return String(localized: "DNS question: what is the address of \(q?.name ?? "?")? (\(q?.type ?? ""))") }
        if rcode == 3 { return String(localized: "DNS answer: no such name \(q?.name ?? "?")") }
        let ips = answers.filter { $0.type == "A" || $0.type == "AAAA" }.map(\.data)
        if ips.isEmpty { return String(localized: "DNS answer: \(q?.name ?? "?") (\(String(answers.count)) records)") }
        return String(localized: "DNS answer: \(q?.name ?? "?") → \(ips.prefix(2).joined(separator: ", "))\(ips.count > 2 ? " …" : "")")
    }

    func layer(mdns: Bool) -> DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = [
            .init(name: String(localized: "Type"), value: response ? String(localized: "Answer") : String(localized: "Question"), note: mdns ? String(localized: "looking for devices on the local network (Bonjour)") : nil),
            .init(name: String(localized: "Identification"), value: String(format: "0x%04X", id)),
        ]
        if response { f.append(.init(name: String(localized: "Result"), value: rcode == 0 ? String(localized: "Success") : (rcode == 3 ? String(localized: "No such name") : String(localized: "Error \(String(rcode))")))) }
        for q in questions { f.append(.init(name: String(localized: "Question"), value: q.name, note: q.type)) }
        for a in answers.prefix(16) { f.append(.init(name: a.type, value: a.data, note: String(localized: "\(a.name) · valid for \(String(a.ttl)) s"))) }
        return .init(title: mdns ? String(localized: "mDNS (local name lookup)") : String(localized: "DNS (domain name lookup)"), symbol: "signpost.right.and.left", fields: f)
    }
}

private extension String {
    var ifEmptyRoot: String { isEmpty ? "." : self }
}

// MARK: - TLS

struct TLSInfo {
    struct Record { var type: Int; var version: Int; var length: Int; var complete: Bool }
    var records: [Record] = []
    var handshake: String?
    var sni: String?
    var alpn: [String] = []
    var offeredVersions: [String] = []
    var cipher: String?
    var cipherCount = 0
    var alert: String?

    var hasAppData: Bool { records.contains { $0.type == 23 } }

    static func versionName(_ v: Int) -> String {
        switch v {
        case 0x0304: return "TLS 1.3"
        case 0x0303: return "TLS 1.2"
        case 0x0302: return "TLS 1.1"
        case 0x0301: return "TLS 1.0"
        default: return v & 0x0f0f == 0x0a0a ? "GREASE" : String(format: "0x%04X", v)
        }
    }

    static func cipherName(_ c: Int) -> String {
        switch c {
        case 0x1301: return "AES-128-GCM"
        case 0x1302: return "AES-256-GCM"
        case 0x1303: return "ChaCha20-Poly1305"
        case 0xc02b, 0xc02f: return "ECDHE + AES-128-GCM"
        case 0xc02c, 0xc030: return "ECDHE + AES-256-GCM"
        case 0xcca8, 0xcca9: return "ECDHE + ChaCha20-Poly1305"
        default: return String(format: "0x%04X", c)
        }
    }

    static func typeName(_ t: Int) -> String {
        switch t {
        case 20: return String(localized: "Change cipher spec")
        case 21: return String(localized: "Alert")
        case 22: return String(localized: "Handshake")
        case 23: return String(localized: "Encrypted application data")
        default: return String(t)
        }
    }

    static func parse(_ r: Bytes) -> TLSInfo? {
        guard let t = r.u8(0), (20...23).contains(t), let v = r.be16(1), v >> 8 == 3, r.be16(3) != nil else { return nil }
        var info = TLSInfo()
        var pos = 0
        while let type = r.u8(pos), (20...23).contains(type), let ver = r.be16(pos + 1), ver >> 8 == 3, let len = r.be16(pos + 3), info.records.count < 12 {
            let complete = pos + 5 + len <= r.count
            info.records.append(Record(type: type, version: ver, length: len, complete: complete))
            if type == 22 { info.parseHandshake(r, pos + 5, min(r.count, pos + 5 + len)) }
            if type == 21, let level = r.u8(pos + 5), let desc = r.u8(pos + 6), len == 2 {
                info.alert = String(localized: "\(level == 2 ? String(localized: "fatal") : String(localized: "warning")) · code \(String(desc))\(desc == 0 ? String(localized: " (close)") : "")")
            }
            pos += 5 + len
        }
        return info
    }

    mutating func parseHandshake(_ r: Bytes, _ start: Int, _ end: Int) {
        guard let ht = r.u8(start) else { return }
        switch ht {
        case 1:
            handshake = "ClientHello"
            // version(2) random(32) session id
            var p = start + 4 + 2 + 32
            guard let sid = r.u8(p) else { return }
            p += 1 + sid
            guard let csLen = r.be16(p) else { return }
            cipherCount = csLen / 2
            p += 2 + csLen
            guard let cm = r.u8(p) else { return }
            p += 1 + cm
            guard let extLen = r.be16(p) else { return }
            p += 2
            let extEnd = min(end, p + extLen)
            while p + 4 <= extEnd, let et = r.be16(p), let el = r.be16(p + 2) {
                let d = p + 4
                switch et {
                case 0:
                    if let nlen = r.be16(d + 3) { sni = r.ascii(d + 5, nlen) }
                case 16:
                    var q = d + 2
                    while q < d + el, let l = r.u8(q), let s = r.ascii(q + 1, l) { alpn.append(s); q += 1 + l }
                case 43:
                    if let n = r.u8(d) {
                        var q = d + 1
                        while q < d + 1 + n, let v = r.be16(q) {
                            let name = Self.versionName(v)
                            if name != "GREASE" { offeredVersions.append(name) }
                            q += 2
                        }
                    }
                default: break
                }
                p = d + el
            }
        case 2:
            handshake = "ServerHello"
            var p = start + 4 + 2 + 32
            guard let sid = r.u8(p) else { return }
            p += 1 + sid
            if let c = r.be16(p) { cipher = Self.cipherName(c) }
            p += 3
            if let extLen = r.be16(p) {
                p += 2
                let extEnd = min(end, p + extLen)
                while p + 4 <= extEnd, let et = r.be16(p), let el = r.be16(p + 2) {
                    if et == 43, let v = r.be16(p + 4) { offeredVersions = [Self.versionName(v)] }
                    p += 4 + el
                }
            }
            if offeredVersions.isEmpty, let v = r.be16(start + 4) { offeredVersions = [Self.versionName(v)] }
        case 11: handshake = String(localized: "Certificate")
        case 12: handshake = String(localized: "Server key exchange")
        case 14: handshake = String(localized: "Server finished the handshake")
        case 16: handshake = String(localized: "Client key exchange")
        case 4: handshake = String(localized: "Session ticket")
        default: handshake = String(localized: "Handshake (\(String(ht)))")
        }
    }

    func summary(outbound: Bool, remote: String, size: String) -> String {
        if handshake == "ClientHello" { return String(localized: "Starting an encrypted session → \(sni ?? remote)") }
        if handshake == "ServerHello" { return String(localized: "The server chose the encryption: \(offeredVersions.first ?? "TLS")\(cipher.map { ", \($0)" } ?? "") ← \(remote)") }
        if let alert { return String(localized: "TLS alert (\(alert)) \(outbound ? "→" : "←") \(remote)") }
        if let handshake { return String(localized: "TLS handshake: \(handshake) \(outbound ? "→" : "←") \(remote)") }
        if hasAppData { return (outbound ? String(localized: "Encrypted data sent") : String(localized: "Encrypted data received")) + " · \(size) \(outbound ? "→" : "←") \(remote)" }
        return "TLS \(records.map { Self.typeName($0.type) }.joined(separator: ", ")) \(outbound ? "→" : "←") \(remote)"
    }

    var explanation: String {
        if handshake == "ClientHello" {
            return String(localized: "The app is opening an encrypted session with the server. This first message is unencrypted: it shows which site (SNI) and which protocol (ALPN) it wants. Everything after it will be encrypted.")
        }
        if handshake == "ServerHello" { return String(localized: "The server chose the encryption method. Data from now on is encrypted with this session's keys; the keys exist only in the memory of the app and the server.") }
        if hasAppData {
            return String(localized: "This is the actual content of an encrypted connection such as HTTPS. The keys live only inside the app, so nobody, Lighthouse included, can read it from the network; only the size, time and destination are visible.")
        }
        return String(localized: "A TLS (HTTPS's encryption layer) message.")
    }

    var layer: DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = []
        for rec in records {
            f.append(.init(name: String(localized: "Record"), value: Self.typeName(rec.type), note: "\(Fmt.bytes(Int64(rec.length)))\(rec.complete ? "" : String(localized: " · continues in the next packets"))"))
        }
        if let handshake { f.append(.init(name: String(localized: "Handshake"), value: handshake)) }
        if let sni { f.append(.init(name: String(localized: "Target site (SNI)"), value: sni, note: String(localized: "sent unencrypted"))) }
        if !alpn.isEmpty { f.append(.init(name: String(localized: "Protocol (ALPN)"), value: alpn.joined(separator: ", "), note: alpn.contains("h2") ? "h2 = HTTP/2" : nil)) }
        if !offeredVersions.isEmpty { f.append(.init(name: handshake == "ServerHello" ? String(localized: "Chosen version") : String(localized: "Supported versions"), value: offeredVersions.joined(separator: ", "))) }
        if let cipher { f.append(.init(name: String(localized: "Cipher suite"), value: cipher)) }
        if cipherCount > 0 { f.append(.init(name: String(localized: "Offered cipher suites"), value: "\(String(cipherCount)) adet")) }
        if let alert { f.append(.init(name: String(localized: "Alert"), value: alert)) }
        return .init(title: String(localized: "TLS (encryption layer)"), symbol: "lock.fill", fields: f)
    }
}

// MARK: - HTTP (plain text)

struct HTTPInfo {
    var firstLine: String
    var headers: [(String, String)]
    var isRequest: Bool

    static let methods = ["GET ", "POST ", "PUT ", "HEAD ", "DELETE ", "OPTIONS ", "PATCH ", "CONNECT "]

    static func parse(_ b: [UInt8]) -> HTTPInfo? {
        let head = b.prefix(8)
        guard let start = String(bytes: head, encoding: .ascii) else { return nil }
        let isReq = methods.contains { start.hasPrefix($0) }
        guard isReq || start.hasPrefix("HTTP/1.") else { return nil }
        let text = String(decoding: b, as: UTF8.self)
        let headPart = text.components(separatedBy: "\r\n\r\n").first ?? text
        var lines = headPart.components(separatedBy: "\r\n")
        let first = lines.removeFirst()
        let headers = lines.prefix(40).compactMap { l -> (String, String)? in
            guard let i = l.firstIndex(of: ":") else { return nil }
            return (String(l[..<i]), String(l[l.index(after: i)...]).trimmingCharacters(in: .whitespaces))
        }
        return HTTPInfo(firstLine: first, headers: headers, isRequest: isReq)
    }

    func header(_ n: String) -> String? { headers.first { $0.0.caseInsensitiveCompare(n) == .orderedSame }?.1 }

    func summary(outbound: Bool, remote: String) -> String {
        if isRequest {
            let parts = firstLine.split(separator: " ")
            return String(localized: "Unencrypted web request: \(parts.first ?? "") \(header("Host") ?? remote)\(parts.count > 1 ? String(parts[1]) : "")")
        }
        return String(localized: "Unencrypted web response: \(firstLine.dropFirst(9)) ← \(remote)")
    }

    var layer: DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = [.init(name: isRequest ? String(localized: "Request") : String(localized: "Answer"), value: firstLine)]
        for (k, v) in headers { f.append(.init(name: k, value: v)) }
        return .init(title: String(localized: "HTTP (unencrypted web)"), symbol: "globe", fields: f)
    }
}

// MARK: - QUIC

struct QUICInfo {
    var longHeader: Bool
    var typeName: String
    var fields: [DecodedPacket.Field]

    static func parse(_ r: Bytes) -> QUICInfo {
        guard let first = r.u8(0) else { return QUICInfo(longHeader: false, typeName: "", fields: []) }
        if first & 0x80 == 0 {
            return QUICInfo(longHeader: false, typeName: "1-RTT", fields: [
                .init(name: String(localized: "Header"), value: String(localized: "Short (1-RTT)"), note: String(localized: "connection established, content encrypted")),
            ])
        }
        let version = r.be32(1) ?? 0
        let t = (first >> 4) & 0x3
        let name = version == 0 ? String(localized: "version negotiation") : ([String(localized: "Initial"), "0-RTT", String(localized: "Handshake"), "Retry"][t])
        var f: [DecodedPacket.Field] = [
            .init(name: String(localized: "Header"), value: String(localized: "Long"), note: String(localized: "connection being set up")),
            .init(name: String(localized: "Packet type"), value: name),
            .init(name: String(localized: "Version"), value: version == 1 ? "QUIC v1" : (version == 0x6b3343cf ? "QUIC v2" : String(format: "0x%08X", version))),
        ]
        if let dl = r.u8(5), let dcid = r.slice(6, dl) {
            f.append(.init(name: String(localized: "Destination connection ID"), value: dcid.map { String(format: "%02x", $0) }.joined()))
            if let sl = r.u8(6 + dl), let scid = r.slice(7 + dl, sl) {
                f.append(.init(name: String(localized: "Source connection ID"), value: scid.isEmpty ? "—" : scid.map { String(format: "%02x", $0) }.joined()))
            }
        }
        return QUICInfo(longHeader: true, typeName: name, fields: f)
    }

    var layer: DecodedPacket.Layer { .init(title: String(localized: "QUIC (HTTP/3 carrier)"), symbol: "bolt.horizontal", fields: fields) }
}

// MARK: - Self test (`Lighthouse --packet-selftest`, no permissions needed)

enum PacketDecoderSelfTest {
    static func ipv4(proto: UInt8, src: [UInt8], dst: [UInt8], l4: [UInt8]) -> [UInt8] {
        let total = 20 + l4.count
        return [0x45, 0, UInt8(total >> 8), UInt8(total & 0xff), 0x12, 0x34, 0x40, 0, 57, proto, 0, 0] + src + dst + l4
    }
    static func tcp(_ sp: Int, _ dp: Int, flags: UInt8, payload: [UInt8] = []) -> [UInt8] {
        [UInt8(sp >> 8), UInt8(sp & 0xff), UInt8(dp >> 8), UInt8(dp & 0xff), 0, 0, 0, 1, 0, 0, 0, 2, 0x50, flags, 0xff, 0xff, 0, 0, 0, 0] + payload
    }
    static func udp(_ sp: Int, _ dp: Int, payload: [UInt8]) -> [UInt8] {
        let len = 8 + payload.count
        return [UInt8(sp >> 8), UInt8(sp & 0xff), UInt8(dp >> 8), UInt8(dp & 0xff), UInt8(len >> 8), UInt8(len & 0xff), 0, 0] + payload
    }
    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }

    static func clientHello(sni: String) -> [UInt8] {
        let name = Array(sni.utf8)
        let sniExt = be16(0) + be16(name.count + 5) + be16(name.count + 3) + [0] + be16(name.count) + name
        let alpnList: [UInt8] = [2] + Array("h2".utf8) + [8] + Array("http/1.1".utf8)
        let alpnExt = be16(16) + be16(alpnList.count + 2) + be16(alpnList.count) + alpnList
        let versExt = be16(43) + be16(5) + [4] + be16(0x0304) + be16(0x0303)
        let exts = sniExt + alpnExt + versExt
        let body = be16(0x0303) + [UInt8](repeating: 7, count: 32) + [0] + be16(4) + be16(0x1301) + be16(0x1302) + [1, 0] + be16(exts.count) + exts
        let hs: [UInt8] = [1, 0] + be16(body.count) + body
        return [22, 3, 1] + be16(hs.count) + hs
    }

    static func dnsResponse() -> [UInt8] {
        let q: [UInt8] = [7] + Array("example".utf8) + [3] + Array("com".utf8) + [0] + be16(1) + be16(1)
        let a: [UInt8] = [0xc0, 12] + be16(1) + be16(1) + [0, 0, 1, 0x2c] + be16(4) + [93, 184, 216, 34]
        return be16(0xbeef) + be16(0x8180) + be16(1) + be16(1) + be16(0) + be16(0) + q + a
    }

    static func event(_ raw: [UInt8], dir: String, src: String, dst: String, proto: String) -> PacketEvent {
        PacketEvent(time: Date(), pid: 1, process: "test", direction: dir, proto: proto, src: src, dst: dst, length: raw.count, info: "", raw: Data(raw))
    }

    @MainActor
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ cond: Bool, _ detail: String = "") {
            print("\(cond ? "PASS" : "FAIL")  \(name)\(cond || detail.isEmpty ? "" : " — \(detail)")")
            if !cond { ok = false }
        }
        let me: [UInt8] = [192, 168, 1, 20], srv: [UInt8] = [93, 184, 216, 34], dnsSrv: [UInt8] = [1, 1, 1, 1]

        let ch = decode(ipv4(proto: 6, src: me, dst: srv, l4: tcp(50_000, 443, flags: 0x18, payload: clientHello(sni: "www.example.com"))),
                        "out", "192.168.1.20:50000", "93.184.216.34:443", "TCP")
        let tls = ch.layers.first { $0.title.hasPrefix("TLS") }
        check("TLS ClientHello: SNI", tls?.fields.contains { $0.value == "www.example.com" } == true && ch.summary.contains("www.example.com"), ch.summary)
        check(String(localized: "TLS ClientHello: ALPN + versions"), tls?.fields.contains { $0.value == "h2, http/1.1" } == true
              && tls?.fields.contains { $0.value == "TLS 1.3, TLS 1.2" } == true)

        let app = decode(ipv4(proto: 6, src: srv, dst: me, l4: tcp(443, 50_000, flags: 0x18, payload: [23, 3, 3, 0, 40] + [UInt8](repeating: 0xa5, count: 40))),
                         "in", "93.184.216.34:443", "192.168.1.20:50000", "TCP")
        check(String(localized: "TLS application data counts as encrypted"), app.encrypted && app.summary.hasPrefix(String(localized: "Encrypted data received")), app.summary)

        let syn = decode(ipv4(proto: 6, src: me, dst: srv, l4: tcp(50_001, 443, flags: 0x02)), "out", "192.168.1.20:50001", "93.184.216.34:443", "TCP")
        check("TCP SYN in plain words", syn.summary.hasPrefix(String(localized: "Opening a connection (SYN)")), syn.summary)
        let rst = decode(ipv4(proto: 6, src: srv, dst: me, l4: tcp(443, 50_001, flags: 0x14)), "in", "93.184.216.34:443", "192.168.1.20:50001", "TCP")
        check("TCP RST in plain words", rst.summary.hasPrefix(String(localized: "The other side cut the connection")), rst.summary)

        let dns = decode(ipv4(proto: 17, src: dnsSrv, dst: me, l4: udp(53, 60_000, payload: dnsResponse())), "in", "1.1.1.1:53", "192.168.1.20:60000", "UDP")
        check(String(localized: "DNS answer is decoded"), dns.summary == String(localized: "DNS answer: example.com → 93.184.216.34"), dns.summary)

        let http = Array("GET /index.html HTTP/1.1\r\nHost: example.com\r\nUser-Agent: test\r\n\r\n".utf8)
        let h = decode(ipv4(proto: 6, src: me, dst: srv, l4: tcp(50_002, 80, flags: 0x18, payload: http)), "out", "192.168.1.20:50002", "93.184.216.34:80", "TCP")
        check(String(localized: "Unencrypted HTTP is read"), h.summary == String(localized: "Unencrypted web request: GET example.com/index.html") && h.readableText?.contains("User-Agent: test") == true, h.summary)

        let quic: [UInt8] = [0xc3, 0, 0, 0, 1, 8] + [UInt8](repeating: 0xab, count: 8) + [0] + [UInt8](repeating: 0x11, count: 30)
        let q = decode(ipv4(proto: 17, src: me, dst: srv, l4: udp(50_003, 443, payload: quic)), "out", "192.168.1.20:50003", "93.184.216.34:443", "QUIC")
        check(String(localized: "QUIC Initial is recognized"), q.summary.hasPrefix("HTTP/3 (QUIC) Initial") && q.encrypted, q.summary)

        let hex = PacketDecoder.hexDump(Data(Array("ABCDEFGHIJKLMNOPQ".utf8)))
        check(String(localized: "Hex dump"), hex.hasPrefix("0000  41 42") && hex.contains("ABCDEFGHIJKLMNOP") && hex.split(separator: "\n").count == 2)
        check(String(localized: "Endpoint parsing"), PacketEvent.port("[2a00::1]:443") == 443 && PacketEvent.address("[2a00::1]:443") == "2a00::1"
              && PacketEvent.port("1.2.3.4:80") == 80 && PacketEvent.port("fe80::1") == 0)
        print(ok ? String(localized: "\nAll tests passed.") : String(localized: "\nSome tests failed."))
        return ok
    }

    @MainActor
    static func decode(_ raw: [UInt8], _ dir: String, _ src: String, _ dst: String, _ proto: String) -> DecodedPacket {
        PacketDecoder.decodeUncached(event(raw, dir: dir, src: src, dst: dst, proto: proto))
    }
}
