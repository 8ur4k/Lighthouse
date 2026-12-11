import SwiftUI
import Charts

struct OverviewView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroCard()
                LiveTiles()
                HStack(alignment: .top, spacing: 18) {
                    InsightsCard().frame(maxWidth: .infinity)
                    StatusColumn().frame(width: 330)
                }
                TopConsumers()
            }
            .padding(24)
        }
        .scrollContentBackground(.hidden)
    }
}

private struct HeroCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let h = app.health
        let tint = h.ready ? HealthScore.color(h.overall) : Color.teal
        Card(padding: 22) {
            HStack(spacing: 28) {
                ZStack {
                    RadarSweep(tint: tint).frame(width: 190, height: 190).opacity(0.9)
                    RingGauge(value: h.ready ? Double(h.overall) / 100 : 0, tint: tint, lineWidth: 12, animated: true)
                        .frame(width: 150, height: 150)
                    VStack(spacing: 6) {
                        if h.ready {
                            Text("\(h.overall)").font(.system(size: 46, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                            Text(HealthScore.label(h.overall)).font(.callout.weight(.semibold)).foregroundStyle(tint)
                        } else {
                            ProgressView()
                            Text("Ölçülüyor").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(greeting).font(.callout).foregroundStyle(.secondary)
                    Text(h.ready ? h.summary : "Watchtower ilk ölçümleri yapıyor…").font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        SubScore(title: "Performans", value: h.performance, symbol: "gauge.with.dots.needle.67percent")
                        SubScore(title: "Ağ", value: h.network, symbol: "network")
                        SubScore(title: "Depolama", value: h.storage, symbol: "internaldrive")
                        SubScore(title: "Güvenlik", value: h.security, symbol: "lock.shield")
                    }
                    .redacted(reason: h.ready ? [] : .placeholder)
                    HStack(spacing: 16) {
                        Label(app.system.chipName, systemImage: "cpu").lineLimit(1)
                        Label("Açık kalma: \(Fmt.duration(Date().timeIntervalSince(app.system.snapshot.bootTime)))", systemImage: "clock")
                        Label(OSInfo.display, systemImage: "apple.logo").lineLimit(1)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let g = h < 6 ? "İyi geceler" : h < 12 ? "Günaydın" : h < 18 ? "İyi günler" : "İyi akşamlar"
        return "\(g) — Watchtower her şeyi izliyor."
    }
}

private struct SubScore: View {
    var title: String
    var value: Int
    var symbol: String
    var body: some View {
        HStack(spacing: 8) {
            RingGauge(value: Double(value) / 100, tint: HealthScore.color(value), lineWidth: 4, animated: true).frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text("\(value)").font(.callout.weight(.semibold)).monospacedDigit()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
    }
}

private struct LiveTiles: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.system.snapshot
        let m = s.memory
        let net = app.network
        let root = app.storage.rootVolume
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 5), spacing: 14) {
            Button { app.section = .performance; app.performanceTab = .cpu } label: {
                StatTile(title: "İşlemci", value: TR.percent(s.cpuTotal), subtitle: "P: \(TR.percent(s.pCoreLoad)) · E: \(TR.percent(s.eCoreLoad))",
                         symbol: "cpu", tint: .orange, history: app.system.cpuHistory.suffix(90).map { $0.a + $0.b }, historyMax: 100)
            }.buttonStyle(.plain)
            Button { app.section = .performance; app.performanceTab = .memory } label: {
                StatTile(title: "Bellek", value: Fmt.memory(m.used), subtitle: "\(Fmt.memory(m.total, decimals: 0)) · \(app.system.memoryPressureText)",
                         symbol: "memorychip", tint: .green, history: app.system.memHistory.suffix(90).map(\.a), historyMax: 100)
            }.buttonStyle(.plain)
            Button { app.section = .performance; app.performanceTab = .gpu } label: {
                StatTile(title: "Grafik", value: TR.percent(s.gpu.utilization), subtitle: s.gpu.model,
                         symbol: "cube.transparent", tint: .purple, history: app.system.gpuHistory.suffix(90).map(\.a), historyMax: 100)
            }.buttonStyle(.plain)
            Button { app.section = .network } label: {
                StatTile(title: "İnternet", value: Fmt.rate(net.snapshot.appsInRate + net.snapshot.appsOutRate),
                         subtitle: "↓ \(Fmt.rate(net.snapshot.appsInRate)) · ↑ \(Fmt.rate(net.snapshot.appsOutRate))",
                         symbol: "network", tint: .wtDown, history: net.history.suffix(90).map(\.down), secondary: net.history.suffix(90).map(\.up))
            }.buttonStyle(.plain)
            Button { app.section = .storage } label: {
                StatTile(title: "Disk", value: root.map { Fmt.bytes($0.available) + " boş" } ?? "—",
                         subtitle: root.map { "\(Fmt.bytes($0.total)) · okuma \(Fmt.rate(s.diskReadRate))" } ?? "",
                         symbol: "internaldrive", tint: .purple, history: app.system.diskHistory.suffix(90).map { $0.a + $0.b })
            }.buttonStyle(.plain)
        }
    }
}

private struct InsightsCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Akıllı Bulgular", symbol: "lightbulb.max.fill", tint: .yellow, subtitle: "Watchtower'ın sizin için fark ettikleri") {
                    Text("\(app.insights.count)").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }
                if app.insights.isEmpty && !app.health.ready {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Disk, güvenlik ve ağ ölçülüyor…").font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 18)
                } else if app.insights.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(.green)
                        VStack(alignment: .leading) {
                            Text("Dikkat gerektiren bir şey yok").font(.headline)
                            Text("Performans, ağ, depolama ve güvenlik sürekli izleniyor.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 18)
                } else {
                    VStack(spacing: 0) {
                        ForEach(app.insights.prefix(8)) { i in
                            InsightRow(insight: i)
                            if i.id != app.insights.prefix(8).last?.id { Divider().opacity(0.4) }
                        }
                    }
                }
            }
        }
    }
}

struct InsightRow: View {
    private var app: AppModel { AppModel.shared }
    var insight: Insight
    @ViewState private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SeverityIcon(severity: insight.severity).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(insight.title).font(.callout.weight(.semibold))
                    Pill(text: insight.area.title, color: .secondary)
                }
                Text(insight.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if let a = insight.action, let t = insight.actionTitle {
                Button(t) { app.perform(a) }.buttonStyle(.bordered).controlSize(.small)
            }
            if hover {
                Button { withAnimation { app.dismiss(insight) } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Bu bulguyu gizle")
            }
        }
        .padding(.vertical, 10)
        .onHover { hover = $0 }
    }
}

private struct StatusColumn: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        VStack(spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: "Bağlantı", symbol: "antenna.radiowaves.left.and.right", tint: .blue)
                    statusRow(symbol: app.network.vpn.active ? "lock.fill" : "lock.open", color: app.network.vpn.active ? .green : .secondary,
                              title: app.network.vpn.active ? "VPN açık" : "VPN kapalı",
                              detail: app.network.vpn.active ? (app.network.vpn.carrierName ?? app.network.vpn.interfaces.sorted().joined(separator: ", ")) : "Trafik doğrudan internete çıkıyor")
                    if let w = app.network.wifi, w.powerOn {
                        statusRow(symbol: "wifi", color: w.rssi > -67 ? .green : (w.rssi > -75 ? .yellow : .orange), title: w.ssid ?? "Wi‑Fi (ad gizli)", detail: "\(w.quality) · \(w.rssi) dBm · \(w.band)")
                    }
                    statusRow(symbol: "arrow.up.arrow.down", color: .blue, title: "Bugün \(Fmt.bytes(app.network.snapshot.todayIn + app.network.snapshot.todayOut))",
                              detail: "↓ \(Fmt.bytes(app.network.snapshot.todayIn)) · ↑ \(Fmt.bytes(app.network.snapshot.todayOut))")
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: "Cihazlar", symbol: "cable.connector", tint: .cyan)
                    let connected = app.devices.bluetooth.filter(\.connected)
                    if connected.isEmpty { Text("Bağlı Bluetooth aygıtı yok").font(.callout).foregroundStyle(.secondary) }
                    ForEach(connected.prefix(4)) { d in
                        HStack {
                            Image(systemName: d.symbol).frame(width: 22).foregroundStyle(Color.wtAccent)
                            Text(d.name).font(.callout).lineLimit(1)
                            Spacer()
                            if let b = d.lowestBattery { BatteryMini(percent: b) }
                        }
                    }
                    if app.devices.cameraInUse || !app.devices.micClients.isEmpty {
                        Divider().opacity(0.4)
                        if app.devices.cameraInUse { statusRow(symbol: "video.fill", color: .green, title: "Kamera açık", detail: "Bir uygulama kamerayı kullanıyor") }
                        if !app.devices.micClients.isEmpty { statusRow(symbol: "mic.fill", color: .orange, title: "Mikrofon kullanımda", detail: app.devices.micClients.map(\.name).joined(separator: ", ")) }
                    }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: "Koruma", symbol: "lock.shield.fill", tint: .red)
                    statusRow(symbol: "shield.lefthalf.filled", color: HealthScore.color(app.security.score), title: "Güvenlik puanı \(app.security.score)",
                              detail: "\(app.security.launchItems.count) başlangıç öğesi · \(app.security.browserExtensions.count) tarayıcı uzantısı")
                    statusRow(symbol: app.helper.isConnected ? "key.fill" : "key", color: app.helper.isConnected ? .green : .orange,
                              title: app.helper.isConnected ? "Tam kontrol etkin" : "Sınırlı mod",
                              detail: app.helper.isConnected ? "Engelleme, hız sınırı ve paket izleme hazır" : "Yardımcı servis kurulmadı")
                    if app.ai.isAvailable {
                        statusRow(symbol: "sparkles", color: .pink, title: "Yapay zeka hazır", detail: "DeepSeek bağlı · MCP \(app.agentServer != nil ? "açık" : "kapalı")")
                    }
                }
            }
        }
    }

    func statusRow(symbol: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

struct BatteryMini: View {
    var percent: Int
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: percent > 75 ? "battery.100percent" : percent > 50 ? "battery.75percent" : percent > 25 ? "battery.50percent" : "battery.25percent")
                .foregroundStyle(percent <= 15 ? .red : (percent <= 30 ? .orange : .green))
            Text("%\(percent)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private struct TopConsumers: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let groups = app.processes.groups
        HStack(alignment: .top, spacing: 14) {
            ConsumerList(title: "İşlemci", symbol: "cpu", tint: .orange,
                         rows: groups.sorted { $0.cpu > $1.cpu }.prefix(6).map { ($0.id, $0.path, $0.name, TR.percent($0.cpu), min(1, $0.cpu / 400)) }) { app.perform(.processGroup($0)) }
            ConsumerList(title: "Bellek", symbol: "memorychip", tint: .green,
                         rows: groups.sorted { $0.memory > $1.memory }.prefix(6).map { ($0.id, $0.path, $0.name, Fmt.memory($0.memory), Double($0.memory) / Double(max(1, app.system.snapshot.memory.total))) }) { app.perform(.processGroup($0)) }
            let apps = app.network.apps.filter { !$0.isVPNCarrier && $0.todayTotal > 0 }
            let maxToday = Double(apps.map(\.todayTotal).max() ?? 1)
            ConsumerList(title: "İnternet (bugün)", symbol: "network", tint: .blue,
                         rows: apps.sorted { $0.todayTotal > $1.todayTotal }.prefix(6).map { ($0.id, $0.path, $0.name, Fmt.bytes($0.todayTotal), Double($0.todayTotal) / max(1, maxToday)) }) { app.perform(.networkApp($0)) }
            let byPower = groups.sorted { $0.power > $1.power }.prefix(6)
            let maxPower = max(1, byPower.first?.power ?? 1)
            ConsumerList(title: "Enerji", symbol: "bolt.fill", tint: .yellow,
                         rows: byPower.map { ($0.id, $0.path, $0.name, Fmt.power(milliwatts: $0.power), $0.power / maxPower) }) { app.perform(.processGroup($0)) }
        }
    }
}

private struct ConsumerList: View {
    var title: String
    var symbol: String
    var tint: Color
    var rows: [(String, String?, String, String, Double)]
    var open: (String) -> Void
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: title, symbol: symbol, tint: tint)
                if rows.isEmpty { Text("Veri toplanıyor…").font(.callout).foregroundStyle(.secondary) }
                ForEach(rows, id: \.0) { r in
                    Button { open(r.0) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                AppIconView(path: r.1, size: 18)
                                Text(r.2).font(.callout).lineLimit(1)
                                Spacer()
                                Text(r.3).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            UsageBar(fraction: r.4, tint: tint, height: 3)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
