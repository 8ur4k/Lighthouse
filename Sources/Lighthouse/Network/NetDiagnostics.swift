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
            r.pings.append(.init(target: gw, label: String(localized: "Modem / router"), avgMs: p.avg, lossPercent: p.loss, jitterMs: p.jitter))
        }
        let cf = ping("1.1.1.1")
        r.pings.append(.init(target: "1.1.1.1", label: String(localized: "Internet (Cloudflare)"), avgMs: cf.avg, lossPercent: cf.loss, jitterMs: cf.jitter))
        let gg = ping("8.8.8.8")
        r.pings.append(.init(target: "8.8.8.8", label: String(localized: "Internet (Google)"), avgMs: gg.avg, lossPercent: gg.loss, jitterMs: gg.jitter))
        r.dnsMs = dnsTiming()
        if includeSpeedTest {
            let s = speedTest()
            r.downloadMbps = s.0; r.uploadMbps = s.1; r.responsivenessRPM = s.2
        }

        // ---- Findings
        if let w = wifi, w.rssi != 0 {
            if w.rssi < -72 {
                r.findings.append(.init(severity: 2, title: String(localized: "Weak Wi‑Fi signal (\(w.rssi) dBm)"), detail: String(localized: "Moving closer to the router, using the 5/6 GHz band or adding a range extender clearly improves speed.")))
            } else if w.rssi < -65 {
                r.findings.append(.init(severity: 1, title: String(localized: "Wi‑Fi signal is fair (\(w.rssi) dBm)"), detail: String(localized: "The connection works but may not reach its top speed.")))
            } else {
                r.findings.append(.init(severity: 0, title: String(localized: "Wi‑Fi signal is good (\(w.rssi) dBm)"), detail: String(localized: "The wireless connection doesn't look like a bottleneck.")))
            }
            if w.band == "2,4 GHz" { r.findings.append(.init(severity: 1, title: String(localized: "You are on the 2.4 GHz band"), detail: String(localized: "2.4 GHz is crowded and slow; connect to a 5 GHz network if you can."))) }
        }
        if let g = gwPing {
            let internetAnswers = [cf, gg].contains { $0.avg != nil && $0.loss < 50 }
            if g.avg == nil && g.loss >= 99 {
                // Many routers ignore ping, and VPN apps often cut access to the local network. When the internet
                // answers, a silent router only means it does not reply to ping.
                if internetAnswers {
                    r.findings.append(.init(severity: 0, title: String(localized: "The router doesn't answer ping"),
                                            detail: vpnActive ? String(localized: "While a VPN is on, access to devices on the local network is often closed. The internet measurements are fine; this is not a fault.")
                                                              : String(localized: "Some routers don't answer ping for security. The internet measurements are fine; this is not a fault.")))
                } else {
                    r.findings.append(.init(severity: 2, title: String(localized: "The router can't be reached"),
                                            detail: String(localized: "Neither the router nor the internet answers. Check the cable or the Wi‑Fi connection; restart the router if needed.")))
                }
            } else if g.loss > 5 || (g.avg ?? 0) > 30 {
                r.findings.append(.init(severity: 2, title: String(localized: "Delay or loss on the local network"), detail: String(localized: "Latency to the router is \(Int(g.avg ?? 0)) ms, loss \(Int(g.loss))%. It may be Wi‑Fi interference, router load or a cable problem.")))
            } else {
                r.findings.append(.init(severity: 0, title: String(localized: "Router connection is healthy"), detail: String(localized: "Latency to the router \(String(format: "%.1f", g.avg ?? 0)) ms, no loss.")))
            }
        }
        let inet = [cf, gg].compactMap { $0.avg }.min()
        let loss = min(cf.loss, gg.loss)
        if let inet {
            if loss > 3 {
                r.findings.append(.init(severity: 2, title: String(localized: "Packet loss on the internet (\(Int(loss))%)"), detail: String(localized: "Loss causes stutters in games and video calls. The problem may be at the internet provider or the VPN server.")))
            }
            if inet > 120 {
                r.findings.append(.init(severity: 2, title: String(localized: "High internet latency (\(Int(inet)) ms)"), detail: vpnActive ? String(localized: "VPN on: traffic travels through a distant server. Picking a closer VPN location lowers latency.") : String(localized: "It may come from the internet provider.")))
            } else if inet > 60 {
                r.findings.append(.init(severity: 1, title: String(localized: "Moderate latency (\(Int(inet)) ms)"), detail: vpnActive ? String(localized: "The VPN adds some latency.") : String(localized: "Enough for normal web use, high for competitive gaming.")))
            } else {
                r.findings.append(.init(severity: 0, title: String(localized: "Internet latency is good (\(Int(inet)) ms)"), detail: String(localized: "The connection responds quickly.")))
            }
        } else {
            r.findings.append(.init(severity: 2, title: String(localized: "The internet can't be reached"), detail: String(localized: "Test servers could not be pinged. The connection may be down, or a firewall may be blocking ICMP.")))
        }
        if let d = r.dnsMs {
            if d > 250 {
                r.findings.append(.init(severity: 1, title: String(localized: "DNS is slow (\(Int(d)) ms)"), detail: String(localized: "Every new site opens late. Using a fast DNS such as 1.1.1.1 or 8.8.8.8 makes a noticeable difference.")))
            } else {
                r.findings.append(.init(severity: 0, title: String(localized: "DNS is fast (\(Int(d)) ms)"), detail: String(localized: "Domain name lookups are fine.")))
            }
        }
        let hogs = topApps.filter { !$0.isVPNCarrier && $0.totalRate > 300_000 }.prefix(3)
        for h in hogs {
            r.findings.append(.init(severity: 1, title: String(localized: "\(h.name) is using bandwidth"), detail: String(localized: "Right now ↓ \(LighthouseFormat.rate(h.inRate)) ↑ \(LighthouseFormat.rate(h.outRate)). If it slows other apps down, you can set a speed limit in the Network section.")))
        }
        if vpnActive {
            r.findings.append(.init(severity: 0, title: String(localized: "VPN is on"), detail: String(localized: "All measurements went through the VPN tunnel. Results may differ with the VPN off.")))
        }
        if let dl = r.downloadMbps {
            r.findings.append(.init(severity: dl < 10 ? 2 : (dl < 50 ? 1 : 0), title: String(format: String(localized: "Download speed %.0f Mbit/s"), dl), detail: String(format: String(localized: "Upload %.0f Mbit/s%@"), r.uploadMbps ?? 0, r.responsivenessRPM.map { String(localized: ", responsiveness \($0) RPM") } ?? "")))
        }

        let problems = r.findings.filter { $0.severity == 2 }
        if let first = problems.first {
            r.verdict = String(localized: "Main problem: \(first.title). \(first.detail)")
        } else if let warn = r.findings.first(where: { $0.severity == 1 }) {
            r.verdict = String(localized: "The connection is good overall; one thing to watch: \(warn.title).")
        } else {
            r.verdict = String(localized: "Your connection looks healthy. If things feel slow, the problem is most likely the server on the other end.")
        }
        return r
    }
}

/// Formatting shortcuts used throughout the UI.
enum LighthouseFormat {
    static func rate(_ v: Double) -> String { LighthouseKitFmt.rate(v) }
    static func bytes(_ v: Int64) -> String { LighthouseKitFmt.bytes(Double(v)) }
    static func bytes(_ v: UInt64) -> String { LighthouseKitFmt.bytes(Double(v)) }
    static func bytes(_ v: Double) -> String { LighthouseKitFmt.bytes(v) }
}
