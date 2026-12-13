import Foundation
import WatchtowerKit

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
    /// One plain sentence for the live list ("Şifreli veri alındı · 1,2 KB").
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
            out.explanation = "Bu paketin içeriği alınmadı (yardımcı servis eski sürüm olabilir). Yalnızca başlık özeti görünüyor: \(p.info.isEmpty ? p.proto : p.info)"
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
            out.layers.append(.init(title: "IPv4 (adresleme)", symbol: "point.3.connected.trianglepath.dotted", fields: [
                .init(name: "Kaynak", value: r.ipv4(12) ?? "?", note: outbound ? "bu Mac" : hostName(r.ipv4(12) ?? "")),
                .init(name: "Hedef", value: r.ipv4(16) ?? "?", note: outbound ? hostName(r.ipv4(16) ?? "") : "bu Mac"),
                .init(name: "Toplam uzunluk", value: "\(String(total)) bayt"),
                .init(name: "TTL (yaşam süresi)", value: String(ttl), note: ttlNote(ttl, outbound: outbound)),
                .init(name: "Protokol", value: protoName(proto)),
                .init(name: "Kimlik", value: String(format: "0x%04X", r.be16(4) ?? 0)),
                .init(name: "Bayraklar", value: [flags & 0x2 != 0 ? "Bölme (DF)" : nil, flags & 0x1 != 0 ? "Devamı var (MF)" : nil].compactMap { $0 }.joined(separator: ", ").ifEmpty("—"),
                      note: flags & 0x2 != 0 ? "paket yolda bölünmesin" : nil),
                .init(name: "Parça konumu", value: String(frag * 8)),
                .init(name: "DSCP / ECN", value: "\(String((r.u8(1) ?? 0) >> 2)) / \(String((r.u8(1) ?? 0) & 3))"),
                .init(name: "Sağlama toplamı", value: String(format: "0x%04X", r.be16(10) ?? 0)),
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
            out.layers.append(.init(title: "IPv6 (adresleme)", symbol: "point.3.connected.trianglepath.dotted", fields: [
                .init(name: "Kaynak", value: r.ipv6(8) ?? "?", note: outbound ? "bu Mac" : hostName(r.ipv6(8) ?? "")),
                .init(name: "Hedef", value: r.ipv6(24) ?? "?", note: outbound ? hostName(r.ipv6(24) ?? "") : "bu Mac"),
                .init(name: "Yük uzunluğu", value: "\(String(plen)) bayt"),
                .init(name: "Atlama sınırı", value: String(hl), note: ttlNote(hl, outbound: outbound)),
                .init(name: "Sonraki başlık", value: protoName(proto)),
                .init(name: "Trafik sınıfı", value: String(tc)),
                .init(name: "Akış etiketi", value: String(format: "0x%05X", flow)),
            ]))
        } else {
            out.summary = fallbackSummary(p, toward: toward)
            out.explanation = "Paket IPv4 ya da IPv6 olarak tanınmadı."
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
                .init(name: "Kaynak port", value: String(sp), note: PortNames.name(sp, udp: false)),
                .init(name: "Hedef port", value: String(dp), note: PortNames.name(dp, udp: false)),
                .init(name: "Bayraklar", value: tcpFlagNames(tcpFlags), note: tcpFlagNote(tcpFlags)),
                .init(name: "Sıra no", value: String(seq), note: "gönderenin bu paketteki ilk baytının numarası"),
                .init(name: "Onay no", value: tcpFlags & 0x10 != 0 ? String(ack) : "—", note: tcpFlags & 0x10 != 0 ? "karşı taraftan buraya kadar her şey alındı" : nil),
                .init(name: "Pencere", value: "\(String(win))", note: "alıcının şu an kabul edebileceği veri (ölçek çarpanından önce)"),
                .init(name: "Başlık boyu", value: "\(String(doff)) bayt"),
            ]
            let opts = tcpOptions(r, from: l4 + 20, to: min(ipEnd, l4 + doff))
            if !opts.isEmpty { fields.append(.init(name: "Seçenekler", value: opts.joined(separator: ", "))) }
            out.layers.append(.init(title: "TCP (güvenilir akış)", symbol: "arrow.left.arrow.right", fields: fields))
        } else if l4 >= 0, proto == 17, let sp = r.be16(l4), let dp = r.be16(l4 + 2) {
            sport = sp; dport = dp
            payloadStart = min(ipEnd, l4 + 8)
            out.layers.append(.init(title: "UDP (hızlı, bağlantısız)", symbol: "paperplane", fields: [
                .init(name: "Kaynak port", value: String(sp), note: PortNames.name(sp, udp: true)),
                .init(name: "Hedef port", value: String(dp), note: PortNames.name(dp, udp: true)),
                .init(name: "Uzunluk", value: "\(String(r.be16(l4 + 4) ?? 0)) bayt"),
            ]))
        } else if l4 >= 0, proto == 1 || proto == 58, let t = r.u8(l4), let c = r.u8(l4 + 1) {
            payloadStart = min(ipEnd, l4 + 8)
            let name = icmpName(type: t, code: c, v6: proto == 58)
            out.layers.append(.init(title: proto == 58 ? "ICMPv6 (ağ mesajı)" : "ICMP (ağ mesajı)", symbol: "dot.radiowaves.left.and.right", fields: [
                .init(name: "Tür", value: "\(String(t)) / \(String(c))", note: name),
            ]))
            out.summary = "\(name) \(toward)"
            out.explanation = "Ağın kendi kontrol mesajı (ping, \"ulaşılamıyor\" bildirimleri gibi). Uygulama verisi taşımaz."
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
            out.explanation = "DNS, adres defteri gibidir: uygulama bir alan adının IP adresini sorar. DNS çoğu zaman şifresiz gider; bu yüzden hangi siteye gidileceği buradan okunabilir."
        } else if proto == 6 && (sport == 53 || dport == 53), payload.count > 2, let dns = DNSInfo.parse(pl, from: 2) {
            out.layers.append(dns.layer(mdns: false))
            out.summary = dns.summary
            out.explanation = "TCP üzerinden DNS sorgusu/yanıtı."
        } else if proto == 6, !payload.isEmpty, let tls = TLSInfo.parse(pl) {
            out.layers.append(tls.layer)
            out.encrypted = tls.hasAppData
            out.summary = tls.summary(outbound: outbound, remote: remoteName, size: sizeText)
            out.explanation = tls.explanation
        } else if proto == 6, !payload.isEmpty, let http = HTTPInfo.parse(payload) {
            out.layers.append(http.layer)
            out.summary = http.summary(outbound: outbound, remote: remoteName)
            out.explanation = "Şifresiz HTTP: içerik ağ üzerinde açıkça gider, bu yüzden tamamı okunabilir. Aynı ağdaki biri de görebilir."
        } else if proto == 17 && (sport == 443 || dport == 443), !payload.isEmpty {
            let q = QUICInfo.parse(pl)
            out.layers.append(q.layer)
            out.encrypted = true
            out.summary = (outbound ? "Şifreli HTTP/3 verisi gönderildi" : "Şifreli HTTP/3 verisi alındı") + " · \(sizeText) \(toward)"
            if q.longHeader { out.summary = "HTTP/3 (QUIC) \(q.typeName) \(toward)" }
            out.explanation = "QUIC, HTTP/3'ün taşıyıcısıdır ve neredeyse her şeyi şifreler; yalnızca bağlantı kimlikleri ve sürüm açıkta. İçerik bu Mac'te bile anahtar olmadan çözülemez."
        } else if proto == 6 {
            if payload.isEmpty {
                out.summary = tcpSummary(tcpFlags, outbound: outbound, toward: toward)
                out.explanation = tcpExplanation(tcpFlags)
            } else {
                let encryptedLooking = looksEncrypted(payload)
                out.encrypted = encryptedLooking && (sport == 443 || dport == 443 || sport == 993 || dport == 993 || sport == 5223 || dport == 5223)
                if out.encrypted {
                    out.summary = (outbound ? "Şifreli veri gönderildi" : "Şifreli veri alındı") + " · \(sizeText) \(toward)"
                    out.explanation = "Önceki bir TLS kaydının devamı: içerik şifreli. Bir kayıt birden çok pakete bölünür; başlığı ilk pakettedir."
                } else {
                    out.summary = (outbound ? "Veri gönderildi" : "Veri alındı") + " · \(sizeText) \(toward)"
                    out.explanation = encryptedLooking
                        ? "Veri rastgele görünüyor; büyük olasılıkla şifreli ya da sıkıştırılmış."
                        : "Şifresiz görünen veri: aşağıdaki okunabilir metne bakın."
                }
            }
        } else if proto == 17, out.summary.isEmpty {
            let svc = PortNames.name(outbound ? dport : sport, udp: true)
            out.summary = (outbound ? "UDP gönderildi" : "UDP alındı") + "\(svc.map { " (\($0))" } ?? "") · \(sizeText) \(toward)"
            out.explanation = looksEncrypted(payload) ? "Veri rastgele görünüyor; büyük olasılıkla şifreli (ör. VPN, sesli/görüntülü arama)." : "Şifresiz görünen UDP verisi."
        }
        if out.summary.isEmpty { out.summary = fallbackSummary(p, toward: toward) }

        out.readableText = readableStrings(payload)
        if out.encrypted && fullPayload > payload.count {
            out.explanation += " Paketin ilk \(Fmt.bytes(Int64(payload.count))) kadarı alındı."
        }
        return out
    }

    // MARK: Helpers

    static func fallbackSummary(_ p: PacketEvent, toward: String) -> String {
        let base = p.info.isEmpty ? (p.direction == "in" ? "\(p.proto) alındı" : "\(p.proto) gönderildi") : p.info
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
        if outbound { return "kaç yönlendiriciden geçebileceği" }
        let start = ttl <= 64 ? 64 : (ttl <= 128 ? 128 : 255)
        return "yaklaşık \(start - ttl) yönlendirici uzaktan geldi"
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
        if f & 0x04 != 0 { return "bağlantı aniden kesiliyor" }
        if f & 0x02 != 0 { return f & 0x10 != 0 ? "sunucu bağlantıyı kabul ediyor" : "bağlantı açma isteği" }
        if f & 0x01 != 0 { return "gönderecek verisi bitti, kapatıyor" }
        if f & 0x08 != 0 { return "veriyi hemen uygulamaya ilet" }
        return nil
    }

    static func tcpSummary(_ f: Int, outbound: Bool, toward: String) -> String {
        if f & 0x04 != 0 { return (outbound ? "Bağlantıyı aniden kesti (RST)" : "Karşı taraf bağlantıyı kesti (RST)") + " \(toward)" }
        if f & 0x02 != 0 && f & 0x10 != 0 { return (outbound ? "Bağlantı kabul edildi (SYN-ACK)" : "Sunucu bağlantıyı kabul etti (SYN-ACK)") + " \(toward)" }
        if f & 0x02 != 0 { return (outbound ? "Bağlantı açılıyor (SYN)" : "Gelen bağlantı isteği (SYN)") + " \(toward)" }
        if f & 0x01 != 0 { return (outbound ? "Bağlantıyı kapatıyor (FIN)" : "Karşı taraf kapatıyor (FIN)") + " \(toward)" }
        return (outbound ? "Alındı onayı gönderdi" : "Alındı onayı geldi") + " \(toward)"
    }

    static func tcpExplanation(_ f: Int) -> String {
        if f & 0x04 != 0 { return "RST, bağlantının hemen kapatıldığını söyler: sunucu reddetti, bir güvenlik duvarı kesti ya da uygulama vazgeçti." }
        if f & 0x02 != 0 { return "TCP bağlantısı üç adımda açılır: SYN (istek), SYN-ACK (kabul), ACK (onay). Bu paket o el sıkışmanın parçası; veri taşımaz." }
        if f & 0x01 != 0 { return "FIN, bu yönde gönderilecek verinin bittiğini bildirir; bağlantı düzgünce kapanıyor." }
        return "Boş onay paketi: karşı tarafa \"buraya kadar her şey geldi\" der. TCP'nin güvenilirliği bu onaylarla sağlanır; veri taşımaz."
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
            case 3: out.append("Pencere ölçeği ×\(String(1 << min(14, r.u8(i + 2) ?? 0)))")
            case 4: out.append("SACK izinli")
            case 5: out.append("SACK")
            case 8: out.append("Zaman damgası")
            case 30: out.append("MPTCP")
            case 34: out.append("TCP Fast Open")
            default: out.append("seçenek \(String(kind))")
            }
            i += len
        }
        return out
    }

    static func icmpName(type t: Int, code c: Int, v6: Bool) -> String {
        if v6 {
            switch t {
            case 1: return "Hedefe ulaşılamıyor"
            case 2: return "Paket çok büyük"
            case 3: return "Süre aşıldı"
            case 128: return "Ping isteği"
            case 129: return "Ping yanıtı"
            case 133: return "Yönlendirici arama"
            case 134: return "Yönlendirici duyurusu"
            case 135: return "Komşu arama"
            case 136: return "Komşu duyurusu"
            default: return "ICMPv6 \(String(t))"
            }
        }
        switch t {
        case 0: return "Ping yanıtı"
        case 3: return c == 3 ? "Port kapalı" : "Hedefe ulaşılamıyor"
        case 8: return "Ping isteği"
        case 11: return "Süre aşıldı (TTL bitti)"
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
        default: return "tür \(String(t))"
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
            var data = "\(String(rdlen)) bayt"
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
        if !response { return "DNS sorusu: \(q?.name ?? "?") adresi nedir? (\(q?.type ?? ""))" }
        if rcode == 3 { return "DNS yanıtı: \(q?.name ?? "?") diye bir ad yok" }
        let ips = answers.filter { $0.type == "A" || $0.type == "AAAA" }.map(\.data)
        if ips.isEmpty { return "DNS yanıtı: \(q?.name ?? "?") (\(String(answers.count)) kayıt)" }
        return "DNS yanıtı: \(q?.name ?? "?") → \(ips.prefix(2).joined(separator: ", "))\(ips.count > 2 ? " …" : "")"
    }

    func layer(mdns: Bool) -> DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = [
            .init(name: "Tür", value: response ? "Yanıt" : "Soru", note: mdns ? "yerel ağda cihaz arama (Bonjour)" : nil),
            .init(name: "Kimlik", value: String(format: "0x%04X", id)),
        ]
        if response { f.append(.init(name: "Sonuç", value: rcode == 0 ? "Başarılı" : (rcode == 3 ? "Böyle bir ad yok" : "Hata \(String(rcode))"))) }
        for q in questions { f.append(.init(name: "Soru", value: q.name, note: q.type)) }
        for a in answers.prefix(16) { f.append(.init(name: a.type, value: a.data, note: "\(a.name) · \(String(a.ttl)) sn geçerli")) }
        return .init(title: mdns ? "mDNS (yerel ad çözümleme)" : "DNS (alan adı sorgusu)", symbol: "signpost.right.and.left", fields: f)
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
        case 20: return "Şifre değişimi"
        case 21: return "Uyarı"
        case 22: return "El sıkışma"
        case 23: return "Şifreli uygulama verisi"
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
                info.alert = "\(level == 2 ? "ölümcül" : "uyarı") · kod \(String(desc))\(desc == 0 ? " (kapanış)" : "")"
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
        case 11: handshake = "Sertifika"
        case 12: handshake = "Sunucu anahtar değişimi"
        case 14: handshake = "Sunucu el sıkışmayı bitirdi"
        case 16: handshake = "İstemci anahtar değişimi"
        case 4: handshake = "Oturum bileti"
        default: handshake = "El sıkışma (\(String(ht)))"
        }
    }

    func summary(outbound: Bool, remote: String, size: String) -> String {
        if handshake == "ClientHello" { return "Şifreli oturum başlatılıyor → \(sni ?? remote)" }
        if handshake == "ServerHello" { return "Sunucu şifrelemeyi seçti: \(offeredVersions.first ?? "TLS")\(cipher.map { ", \($0)" } ?? "") ← \(remote)" }
        if let alert { return "TLS uyarısı (\(alert)) \(outbound ? "→" : "←") \(remote)" }
        if let handshake { return "TLS el sıkışması: \(handshake) \(outbound ? "→" : "←") \(remote)" }
        if hasAppData { return (outbound ? "Şifreli veri gönderildi" : "Şifreli veri alındı") + " · \(size) \(outbound ? "→" : "←") \(remote)" }
        return "TLS \(records.map { Self.typeName($0.type) }.joined(separator: ", ")) \(outbound ? "→" : "←") \(remote)"
    }

    var explanation: String {
        if handshake == "ClientHello" {
            return "Uygulama sunucuyla şifreli bir oturum açıyor. Bu ilk mesaj şifresizdir: hangi siteye (SNI), hangi protokolle (ALPN) bağlanmak istendiği buradan okunur. Bundan sonraki her şey şifreli olacak."
        }
        if handshake == "ServerHello" { return "Sunucu şifreleme yöntemini seçti. Bundan sonra gelen veri bu oturumun anahtarlarıyla şifreli; anahtarlar yalnızca uygulamanın ve sunucunun belleğinde." }
        if hasAppData {
            return "Bu, HTTPS gibi şifreli bir bağlantının asıl içeriği. Anahtarlar yalnızca uygulamanın içinde olduğu için Watchtower dahil kimse ağdan okuyamaz; görünen yalnızca boyut, zaman ve hedef."
        }
        return "TLS (HTTPS'in şifreleme katmanı) mesajı."
    }

    var layer: DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = []
        for rec in records {
            f.append(.init(name: "Kayıt", value: Self.typeName(rec.type), note: "\(Fmt.bytes(Int64(rec.length)))\(rec.complete ? "" : " · devamı sonraki paketlerde")"))
        }
        if let handshake { f.append(.init(name: "El sıkışma", value: handshake)) }
        if let sni { f.append(.init(name: "Hedef site (SNI)", value: sni, note: "şifresiz gönderilir")) }
        if !alpn.isEmpty { f.append(.init(name: "Protokol (ALPN)", value: alpn.joined(separator: ", "), note: alpn.contains("h2") ? "h2 = HTTP/2" : nil)) }
        if !offeredVersions.isEmpty { f.append(.init(name: handshake == "ServerHello" ? "Seçilen sürüm" : "Desteklenen sürümler", value: offeredVersions.joined(separator: ", "))) }
        if let cipher { f.append(.init(name: "Şifre takımı", value: cipher)) }
        if cipherCount > 0 { f.append(.init(name: "Önerilen şifre takımı", value: "\(String(cipherCount)) adet")) }
        if let alert { f.append(.init(name: "Uyarı", value: alert)) }
        return .init(title: "TLS (şifreleme katmanı)", symbol: "lock.fill", fields: f)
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
            return "Şifresiz web isteği: \(parts.first ?? "") \(header("Host") ?? remote)\(parts.count > 1 ? String(parts[1]) : "")"
        }
        return "Şifresiz web yanıtı: \(firstLine.dropFirst(9)) ← \(remote)"
    }

    var layer: DecodedPacket.Layer {
        var f: [DecodedPacket.Field] = [.init(name: isRequest ? "İstek" : "Yanıt", value: firstLine)]
        for (k, v) in headers { f.append(.init(name: k, value: v)) }
        return .init(title: "HTTP (şifresiz web)", symbol: "globe", fields: f)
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
                .init(name: "Başlık", value: "Kısa (1-RTT)", note: "bağlantı kurulmuş, içerik şifreli"),
            ])
        }
        let version = r.be32(1) ?? 0
        let t = (first >> 4) & 0x3
        let name = version == 0 ? "sürüm görüşmesi" : (["Initial (başlangıç)", "0-RTT", "Handshake (el sıkışma)", "Retry"][t])
        var f: [DecodedPacket.Field] = [
            .init(name: "Başlık", value: "Uzun", note: "bağlantı kuruluyor"),
            .init(name: "Paket türü", value: name),
            .init(name: "Sürüm", value: version == 1 ? "QUIC v1" : (version == 0x6b3343cf ? "QUIC v2" : String(format: "0x%08X", version))),
        ]
        if let dl = r.u8(5), let dcid = r.slice(6, dl) {
            f.append(.init(name: "Hedef bağlantı kimliği", value: dcid.map { String(format: "%02x", $0) }.joined()))
            if let sl = r.u8(6 + dl), let scid = r.slice(7 + dl, sl) {
                f.append(.init(name: "Kaynak bağlantı kimliği", value: scid.isEmpty ? "—" : scid.map { String(format: "%02x", $0) }.joined()))
            }
        }
        return QUICInfo(longHeader: true, typeName: name, fields: f)
    }

    var layer: DecodedPacket.Layer { .init(title: "QUIC (HTTP/3 taşıyıcısı)", symbol: "bolt.horizontal", fields: fields) }
}

// MARK: - Self test (`Watchtower --packet-selftest`, no permissions needed)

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
        check("TLS ClientHello: ALPN + sürümler", tls?.fields.contains { $0.value == "h2, http/1.1" } == true
              && tls?.fields.contains { $0.value == "TLS 1.3, TLS 1.2" } == true)

        let app = decode(ipv4(proto: 6, src: srv, dst: me, l4: tcp(443, 50_000, flags: 0x18, payload: [23, 3, 3, 0, 40] + [UInt8](repeating: 0xa5, count: 40))),
                         "in", "93.184.216.34:443", "192.168.1.20:50000", "TCP")
        check("TLS uygulama verisi şifreli sayılır", app.encrypted && app.summary.hasPrefix("Şifreli veri alındı"), app.summary)

        let syn = decode(ipv4(proto: 6, src: me, dst: srv, l4: tcp(50_001, 443, flags: 0x02)), "out", "192.168.1.20:50001", "93.184.216.34:443", "TCP")
        check("TCP SYN sade dille", syn.summary.hasPrefix("Bağlantı açılıyor (SYN)"), syn.summary)
        let rst = decode(ipv4(proto: 6, src: srv, dst: me, l4: tcp(443, 50_001, flags: 0x14)), "in", "93.184.216.34:443", "192.168.1.20:50001", "TCP")
        check("TCP RST sade dille", rst.summary.hasPrefix("Karşı taraf bağlantıyı kesti"), rst.summary)

        let dns = decode(ipv4(proto: 17, src: dnsSrv, dst: me, l4: udp(53, 60_000, payload: dnsResponse())), "in", "1.1.1.1:53", "192.168.1.20:60000", "UDP")
        check("DNS yanıtı çözülür", dns.summary == "DNS yanıtı: example.com → 93.184.216.34", dns.summary)

        let http = Array("GET /index.html HTTP/1.1\r\nHost: example.com\r\nUser-Agent: test\r\n\r\n".utf8)
        let h = decode(ipv4(proto: 6, src: me, dst: srv, l4: tcp(50_002, 80, flags: 0x18, payload: http)), "out", "192.168.1.20:50002", "93.184.216.34:80", "TCP")
        check("Şifresiz HTTP okunur", h.summary == "Şifresiz web isteği: GET example.com/index.html" && h.readableText?.contains("User-Agent: test") == true, h.summary)

        let quic: [UInt8] = [0xc3, 0, 0, 0, 1, 8] + [UInt8](repeating: 0xab, count: 8) + [0] + [UInt8](repeating: 0x11, count: 30)
        let q = decode(ipv4(proto: 17, src: me, dst: srv, l4: udp(50_003, 443, payload: quic)), "out", "192.168.1.20:50003", "93.184.216.34:443", "QUIC")
        check("QUIC Initial tanınır", q.summary.hasPrefix("HTTP/3 (QUIC) Initial") && q.encrypted, q.summary)

        let hex = PacketDecoder.hexDump(Data(Array("ABCDEFGHIJKLMNOPQ".utf8)))
        check("Hex dökümü", hex.hasPrefix("0000  41 42") && hex.contains("ABCDEFGHIJKLMNOP") && hex.split(separator: "\n").count == 2)
        check("Uç nokta ayrıştırma", PacketEvent.port("[2a00::1]:443") == 443 && PacketEvent.address("[2a00::1]:443") == "2a00::1"
              && PacketEvent.port("1.2.3.4:80") == 80 && PacketEvent.port("fe80::1") == 0)
        print(ok ? "\nTüm testler geçti." : "\nBazı testler başarısız.")
        return ok
    }

    @MainActor
    static func decode(_ raw: [UInt8], _ dir: String, _ src: String, _ dst: String, _ proto: String) -> DecodedPacket {
        PacketDecoder.decodeUncached(event(raw, dir: dir, src: src, dst: dst, proto: proto))
    }
}
