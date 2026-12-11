import Foundation

/// "Why is my internet slow?" — measures where latency/loss comes from and explains it in plain language.
struct DiagnosticsReport: Sendable {
    struct Ping: Sendable { var target: String; var label: String; var avgMs: Double?; var lossPercent: Double; var jitterMs: Double? }
    var pings: [Ping] = []
    var dnsMs: Double?
    var downloadMbps: Double?
    var uploadMbps: Double?
    var responsivenessRPM: Int?
    var findings: [Finding] = []
    var verdict: String = ""
    var startedAt = Date()

    struct Finding: Identifiable, Sendable {
        let id = UUID()
        var severity: Int   // 0 ok, 1 warning, 2 problem
        var title: String
        var detail: String
    }
}

enum NetDiagnostics {
    static func ping(_ host: String, count: Int = 5) -> (avg: Double?, loss: Double, jitter: Double?) {
        let out = Shell.run("/sbin/ping", ["-c", "\(count)", "-i", "0.3", "-t", "6", "-q", host], timeout: 10)
        var loss = 100.0
        var avg: Double?
        var jitter: Double?
        for line in out.split(separator: "\n") {
            if line.contains("packet loss") {
                let parts = line.split(separator: ",")
                for p in parts where p.contains("packet loss") {
                    let n = p.trimmingCharacters(in: .whitespaces).split(separator: "%").first ?? "100"
                    loss = Double(n) ?? 100
                }
            }
            if line.contains("min/avg/max") {
                if let eq = line.split(separator: "=").last {
                    let nums = eq.trimmingCharacters(in: .whitespaces).split(separator: " ").first?.split(separator: "/") ?? []
                    if nums.count >= 4 { avg = Double(nums[1]); jitter = Double(nums[3]) }
                }
            }
        }
        return (avg, loss, jitter)
    }

    static func gateway() -> String? {
        let out = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 4)
        for line in out.split(separator: "\n") where line.contains("gateway:") {
            return line.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    static func physicalGateway() -> String? {
        // When a VPN owns the default route, look up the router of the primary physical interface.
        let out = Shell.run("/usr/sbin/netstat", ["-rn", "-f", "inet"], timeout: 4)
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 4, f[0] == "default", f.last.map({ $0.hasPrefix("en") }) == true {
                return String(f[1])
            }
        }
        return nil
    }

    static func dnsTiming() -> Double? {
        let name = "wt-\(UInt32.random(in: 100000...999999)).apple.com"
        let start = Date()
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        var res: UnsafeMutablePointer<addrinfo>?
        _ = getaddrinfo(name, nil, &hints, &res)
        if res != nil { freeaddrinfo(res) }
        return Date().timeIntervalSince(start) * 1000
    }

    /// Apple's built-in speed test (takes ~15-20 s).
    static func speedTest() -> (Double?, Double?, Int?) {
        let out = Shell.run("/usr/bin/networkQuality", ["-c", "-M", "15"], timeout: 40)
        guard let start = out.firstIndex(of: "{"), let json = try? JSONSerialization.jsonObject(with: Data(out[start...].utf8)) as? [String: Any] else {
            return (nil, nil, nil)
        }
        let dl = (json["dl_throughput"] as? NSNumber).map { $0.doubleValue / 1_000_000 }
        let ul = (json["ul_throughput"] as? NSNumber).map { $0.doubleValue / 1_000_000 }
        var rpm = (json["responsiveness"] as? NSNumber)?.intValue
        if rpm == nil, let r = json["dl_responsiveness"] as? NSNumber { rpm = r.intValue }
        return (dl, ul, rpm)
    }

    static func run(includeSpeedTest: Bool, wifi: WiFiInfo?, vpnActive: Bool, topApps: [NetAppUsage]) -> DiagnosticsReport {
        var r = DiagnosticsReport()
        let gw = physicalGateway() ?? gateway()
        var gwPing: (avg: Double?, loss: Double, jitter: Double?)?
        if let gw {
            let p = ping(gw)
            gwPing = p
            r.pings.append(.init(target: gw, label: "Modem / yönlendirici", avgMs: p.avg, lossPercent: p.loss, jitterMs: p.jitter))
        }
        let cf = ping("1.1.1.1")
        r.pings.append(.init(target: "1.1.1.1", label: "İnternet (Cloudflare)", avgMs: cf.avg, lossPercent: cf.loss, jitterMs: cf.jitter))
        let gg = ping("8.8.8.8")
        r.pings.append(.init(target: "8.8.8.8", label: "İnternet (Google)", avgMs: gg.avg, lossPercent: gg.loss, jitterMs: gg.jitter))
        r.dnsMs = dnsTiming()
        if includeSpeedTest {
            let s = speedTest()
            r.downloadMbps = s.0; r.uploadMbps = s.1; r.responsivenessRPM = s.2
        }

        // ---- Findings
        if let w = wifi, w.rssi != 0 {
            if w.rssi < -72 {
                r.findings.append(.init(severity: 2, title: "Wi‑Fi sinyali zayıf (\(w.rssi) dBm)", detail: "Modeme yaklaşmak, 5/6 GHz bandını kullanmak veya bir ağ genişletici eklemek hızı belirgin şekilde artırır."))
            } else if w.rssi < -65 {
                r.findings.append(.init(severity: 1, title: "Wi‑Fi sinyali orta (\(w.rssi) dBm)", detail: "Bağlantı çalışır ama en yüksek hıza ulaşamayabilir."))
            } else {
                r.findings.append(.init(severity: 0, title: "Wi‑Fi sinyali iyi (\(w.rssi) dBm)", detail: "Kablosuz bağlantı darboğaz görünmüyor."))
            }
            if w.band == "2,4 GHz" { r.findings.append(.init(severity: 1, title: "2,4 GHz bandındasınız", detail: "2,4 GHz kalabalık ve yavaştır; destekleniyorsa 5 GHz ağa bağlanın.")) }
        }
        if let g = gwPing {
            let internetAnswers = [cf, gg].contains { $0.avg != nil && $0.loss < 50 }
            if g.avg == nil && g.loss >= 99 {
                // Many routers ignore ping, and VPN apps often cut access to the local network. When the internet
                // answers, a silent router only means it does not reply to ping.
                if internetAnswers {
                    r.findings.append(.init(severity: 0, title: "Modem ping'e yanıt vermiyor",
                                            detail: vpnActive ? "VPN açıkken yerel ağdaki cihazlara erişim çoğu zaman kapalıdır. İnternet ölçümleri sorunsuz; bu bir arıza değil."
                                                              : "Bazı modemler güvenlik için ping'e yanıt vermez. İnternet ölçümleri sorunsuz; bu bir arıza değil."))
                } else {
                    r.findings.append(.init(severity: 2, title: "Modeme ulaşılamıyor",
                                            detail: "Ne modem ne internet yanıt veriyor. Kabloyu ya da Wi‑Fi bağlantısını kontrol edin; gerekirse modemi yeniden başlatın."))
                }
            } else if g.loss > 5 || (g.avg ?? 0) > 30 {
                r.findings.append(.init(severity: 2, title: "Yerel ağda gecikme veya kayıp", detail: "Modeme olan gecikme \(Int(g.avg ?? 0)) ms, kayıp %\(Int(g.loss)). Wi‑Fi paraziti, modem yükü veya kablo sorunu olabilir."))
            } else {
                r.findings.append(.init(severity: 0, title: "Modem bağlantısı sağlıklı", detail: "Modeme gecikme \(String(format: "%.1f", g.avg ?? 0)) ms, kayıp yok."))
            }
        }
        let inet = [cf, gg].compactMap { $0.avg }.min()
        let loss = min(cf.loss, gg.loss)
        if let inet {
            if loss > 3 {
                r.findings.append(.init(severity: 2, title: "İnternette paket kaybı (%\(Int(loss)))", detail: "Kayıp, oyun ve görüntülü görüşmelerde takılmaya neden olur. Sorun internet sağlayıcısında veya VPN sunucusunda olabilir."))
            }
            if inet > 120 {
                r.findings.append(.init(severity: 2, title: "Yüksek internet gecikmesi (\(Int(inet)) ms)", detail: vpnActive ? "VPN açık: trafik uzak bir sunucu üzerinden dolaşıyor. Daha yakın bir VPN konumu seçmek gecikmeyi düşürür." : "İnternet sağlayıcısı kaynaklı olabilir."))
            } else if inet > 60 {
                r.findings.append(.init(severity: 1, title: "Orta düzey gecikme (\(Int(inet)) ms)", detail: vpnActive ? "VPN bir miktar gecikme ekliyor." : "Normal web kullanımı için yeterli, rekabetçi oyun için yüksek."))
            } else {
                r.findings.append(.init(severity: 0, title: "İnternet gecikmesi iyi (\(Int(inet)) ms)", detail: "Bağlantı hızlı yanıt veriyor."))
            }
        } else {
            r.findings.append(.init(severity: 2, title: "İnternete ulaşılamıyor", detail: "Test sunucularına ping atılamadı. Bağlantı kopuk olabilir veya bir güvenlik duvarı ICMP'yi engelliyor olabilir."))
        }
        if let d = r.dnsMs {
            if d > 250 {
                r.findings.append(.init(severity: 1, title: "DNS yavaş (\(Int(d)) ms)", detail: "Her yeni sitenin açılışı gecikir. 1.1.1.1 veya 8.8.8.8 gibi hızlı bir DNS kullanmak hissedilir fark yaratır."))
            } else {
                r.findings.append(.init(severity: 0, title: "DNS hızlı (\(Int(d)) ms)", detail: "Alan adı çözümleme sorunsuz."))
            }
        }
        let hogs = topApps.filter { !$0.isVPNCarrier && $0.totalRate > 300_000 }.prefix(3)
        for h in hogs {
            r.findings.append(.init(severity: 1, title: "\(h.name) bant genişliği kullanıyor", detail: "Şu an ↓ \(WatchtowerFormat.rate(h.inRate)) ↑ \(WatchtowerFormat.rate(h.outRate)). Diğer uygulamaları yavaşlatıyorsa Ağ bölümünden hız sınırı koyabilirsiniz."))
        }
        if vpnActive {
            r.findings.append(.init(severity: 0, title: "VPN etkin", detail: "Tüm ölçümler VPN tüneli üzerinden yapıldı. VPN kapatıldığında sonuçlar farklı olabilir."))
        }
        if let dl = r.downloadMbps {
            r.findings.append(.init(severity: dl < 10 ? 2 : (dl < 50 ? 1 : 0), title: String(format: "İndirme hızı %.0f Mbit/s", dl), detail: String(format: "Yükleme %.0f Mbit/s%@", r.uploadMbps ?? 0, r.responsivenessRPM.map { ", tepkisellik \($0) RPM" } ?? "")))
        }

        let problems = r.findings.filter { $0.severity == 2 }
        if let first = problems.first {
            r.verdict = "Ana sorun: \(first.title). \(first.detail)"
        } else if let warn = r.findings.first(where: { $0.severity == 1 }) {
            r.verdict = "Bağlantı genel olarak iyi; dikkat edilecek nokta: \(warn.title)."
        } else {
            r.verdict = "Bağlantınız sağlıklı görünüyor. Yavaşlık yaşıyorsanız sorun büyük olasılıkla karşı taraftaki sunucudadır."
        }
        return r
    }
}

/// Formatting shortcuts used throughout the UI.
enum WatchtowerFormat {
    static func rate(_ v: Double) -> String { WatchtowerKitFmt.rate(v) }
    static func bytes(_ v: Int64) -> String { WatchtowerKitFmt.bytes(Double(v)) }
    static func bytes(_ v: UInt64) -> String { WatchtowerKitFmt.bytes(Double(v)) }
    static func bytes(_ v: Double) -> String { WatchtowerKitFmt.bytes(v) }
}
