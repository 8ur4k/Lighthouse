import SwiftUI
import Charts

struct OverviewView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HeroCard()
                if app.registry.installed.isEmpty && app.userModules.modules.isEmpty { FirstModuleCard() }
                LiveTiles()
                UserModuleOverviewCards()
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 18) {
                        InsightsCard()
                        RecentEventsCard()
                    }
                    .frame(maxWidth: .infinity)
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
                            Text("Measuring").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(greeting).font(.callout).foregroundStyle(.secondary)
                    Text(h.ready ? h.summary : String(localized: "Lighthouse is taking its first measurements…")).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        SubScore(title: String(localized: "Performance"), value: h.performance, symbol: "gauge.with.dots.needle.67percent")
                        if app.isInstalled(.network) { SubScore(title: String(localized: "Network"), value: h.network, symbol: "network") }
                        SubScore(title: String(localized: "Storage"), value: h.storage, symbol: "internaldrive")
                        if app.isInstalled(.security) { SubScore(title: String(localized: "Security"), value: h.security, symbol: "lock.shield") }
                    }
                    .redacted(reason: h.ready ? [] : .placeholder)
                    HStack(spacing: 16) {
                        Label(app.system.chipName, systemImage: "cpu").lineLimit(1)
                        Label("Uptime: \(Fmt.duration(Date().timeIntervalSince(app.system.snapshot.bootTime)))", systemImage: "clock")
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
        let g = h < 6 ? String(localized: "Good night") : h < 12 ? String(localized: "Good morning") : h < 18 ? String(localized: "Good afternoon") : String(localized: "Good evening")
        return String(localized: "\(g) — Lighthouse is watching everything.")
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
        let withNet = app.isInstalled(.network)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: withNet ? 5 : 4), spacing: 14) {
            Button { app.section = .performance; app.performanceTab = .cpu } label: {
                StatTile(title: String(localized: "CPU"), value: TR.percent(s.cpuTotal), subtitle: "P: \(TR.percent(s.pCoreLoad)) · E: \(TR.percent(s.eCoreLoad))",
                         symbol: "cpu", tint: .orange, history: app.system.cpuHistory.suffix(90).map { $0.a + $0.b }, historyMax: 100)
            }.buttonStyle(.plain)
            Button { app.section = .performance; app.performanceTab = .memory } label: {
                StatTile(title: String(localized: "Memory"), value: Fmt.memory(m.used), subtitle: "\(Fmt.memory(m.total, decimals: 0)) · \(app.system.memoryPressureText)",
                         symbol: "memorychip", tint: .green, history: app.system.memHistory.suffix(90).map(\.a), historyMax: 100)
            }.buttonStyle(.plain)
            Button { app.section = .performance; app.performanceTab = .gpu } label: {
                StatTile(title: String(localized: "GPU"), value: TR.percent(s.gpu.utilization), subtitle: s.gpu.model,
                         symbol: "cube.transparent", tint: .purple, history: app.system.gpuHistory.suffix(90).map(\.a), historyMax: 100)
            }.buttonStyle(.plain)
            if withNet {
            Button { app.section = .network } label: {
                StatTile(title: String(localized: "Internet"), value: Fmt.rate(net.snapshot.appsInRate + net.snapshot.appsOutRate),
                         subtitle: "↓ \(Fmt.rate(net.snapshot.appsInRate)) · ↑ \(Fmt.rate(net.snapshot.appsOutRate))",
                         symbol: "network", tint: .wtDown, history: net.history.suffix(90).map(\.down), secondary: net.history.suffix(90).map(\.up))
            }.buttonStyle(.plain)
            }
            Button { app.section = .storage } label: {
                StatTile(title: String(localized: "Disk"), value: root.map { Fmt.bytes($0.available) + String(localized: " free") } ?? "—",
                         subtitle: root.map { String(localized: "\(Fmt.bytes($0.total)) · read \(Fmt.rate(s.diskReadRate))") } ?? "",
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
                CardHeader(title: String(localized: "Smart Findings"), symbol: "lightbulb.max.fill", tint: .yellow, subtitle: String(localized: "What Lighthouse noticed for you")) {
                    Text("\(app.insights.count)").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                }
                if app.insights.isEmpty && !app.health.ready {
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Measuring disk, security and network…").font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 18)
                } else if app.insights.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").font(.title).foregroundStyle(.green)
                        VStack(alignment: .leading) {
                            Text("Nothing needs attention").font(.headline)
                            Text("Everything your modules watch is checked all the time.").font(.callout).foregroundStyle(.secondary)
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
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide this finding")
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
            if app.isInstalled(.network) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Connections"), symbol: "antenna.radiowaves.left.and.right", tint: .blue)
                    statusRow(symbol: app.network.vpn.active ? "lock.fill" : "lock.open", color: app.network.vpn.active ? .green : .secondary,
                              title: app.network.vpn.active ? String(localized: "VPN on") : String(localized: "VPN off"),
                              detail: app.network.vpn.active ? (app.network.vpn.carrierName ?? app.network.vpn.interfaces.sorted().joined(separator: ", ")) : String(localized: "Traffic goes straight to the internet"))
                    if let w = app.network.wifi, w.powerOn {
                        statusRow(symbol: "wifi", color: w.rssi > -67 ? .green : (w.rssi > -75 ? .yellow : .orange), title: "Wi‑Fi", detail: "\(w.quality) · \(w.rssi) dBm · \(w.band)")
                    }
                    statusRow(symbol: "arrow.up.arrow.down", color: .blue, title: String(localized: "Today \(Fmt.bytes(app.network.snapshot.todayIn + app.network.snapshot.todayOut))"),
                              detail: "↓ \(Fmt.bytes(app.network.snapshot.todayIn)) · ↑ \(Fmt.bytes(app.network.snapshot.todayOut))")
                }
            }
            }
            if app.isInstalled(.devices) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Devices"), symbol: "cable.connector", tint: .cyan)
                    let connected = app.devices.bluetooth.filter(\.connected)
                    if connected.isEmpty { Text("No Bluetooth devices connected").font(.callout).foregroundStyle(.secondary) }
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
                        if app.devices.cameraInUse { statusRow(symbol: "video.fill", color: .green, title: String(localized: "Camera on"), detail: String(localized: "An app is using the camera")) }
                        if !app.devices.micClients.isEmpty { statusRow(symbol: "mic.fill", color: .orange, title: String(localized: "Microphone in use"), detail: app.devices.micClients.map(\.name).joined(separator: ", ")) }
                    }
                }
            }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Protection"), symbol: "lock.shield.fill", tint: .red)
                    if app.isInstalled(.security) {
                        statusRow(symbol: "shield.lefthalf.filled", color: HealthScore.color(app.security.score), title: String(localized: "Security score \(app.security.score)"),
                                  detail: String(localized: "\(app.security.launchItems.count) startup items · \(app.security.browserExtensions.count) browser extensions"))
                    }
                    statusRow(symbol: "puzzlepiece.extension.fill", color: .wtAccent,
                              title: app.registry.installed.isEmpty ? String(localized: "No module yet") : String(localized: "\(app.registry.installed.count) modules installed"),
                              detail: app.registry.installedOrdered.map(\.title).joined(separator: ", ").ifEmpty(String(localized: "Add modules from the button next to Settings")))
                    if !app.modulesUsing(.helper).isEmpty {
                    statusRow(symbol: app.helper.isConnected ? "key.fill" : "key", color: app.helper.isConnected ? .green : .orange,
                              title: app.helper.isConnected ? String(localized: "Full control active") : String(localized: "Limited mode"),
                              detail: app.helper.isConnected ? String(localized: "Blocking, speed limits and packet watching are ready") : String(localized: "Helper service not installed"))
                    }
                    if app.ai.isAvailable {
                        statusRow(symbol: "sparkles", color: .pink, title: String(localized: "AI ready"), detail: String(localized: "DeepSeek connected · MCP \(app.agentServer != nil ? String(localized: "on") : String(localized: "off"))"))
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
            Text("\(percent)%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

private struct TopConsumers: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let groups = app.processes.groups
        HStack(alignment: .top, spacing: 14) {
            ConsumerList(title: String(localized: "CPU"), symbol: "cpu", tint: .orange,
                         rows: groups.sorted { $0.cpu > $1.cpu }.prefix(6).map { ($0.id, $0.path, $0.name, TR.cpu($0.cpu), min(1, CPUScale.share($0.cpu) / 100)) }) { app.perform(.processGroup($0)) }
            ConsumerList(title: String(localized: "Memory"), symbol: "memorychip", tint: .green,
                         rows: groups.sorted { $0.memory > $1.memory }.prefix(6).map { ($0.id, $0.path, $0.name, Fmt.memory($0.memory), Double($0.memory) / Double(max(1, app.system.snapshot.memory.total))) }) { app.perform(.processGroup($0)) }
            if app.isInstalled(.network) {
                let apps = app.network.apps.filter { !$0.isVPNCarrier && $0.todayTotal > 0 }
                let maxToday = Double(apps.map(\.todayTotal).max() ?? 1)
                ConsumerList(title: String(localized: "Internet (today)"), symbol: "network", tint: .blue,
                             rows: apps.sorted { $0.todayTotal > $1.todayTotal }.prefix(6).map { ($0.id, $0.path, $0.name, Fmt.bytes($0.todayTotal), Double($0.todayTotal) / max(1, maxToday)) }) { app.perform(.networkApp($0)) }
            }
            let byPower = groups.sorted { $0.power > $1.power }.prefix(6)
            let maxPower = max(1, byPower.first?.power ?? 1)
            ConsumerList(title: String(localized: "Energy"), symbol: "bolt.fill", tint: .yellow,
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
                if rows.isEmpty { Text("Collecting data…").font(.callout).foregroundStyle(.secondary) }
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


/// Shown on Overview while no module is installed: Lighthouse does only what the user adds.
private struct FirstModuleCard: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Card(padding: 20) {
            HStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.wtAccent.gradient).frame(width: 54, height: 54)
                    Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose what Lighthouse does").font(.title3.weight(.bold))
                    Text("Network, storage, security, a per-app sound mixer, a screen replay buffer… Each is a module: add only the ones you want, remove them any time. Each asks only for the permissions it needs.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Button { openWindow(id: "modules") } label: {
                    Label("Browse Modules", systemImage: "plus").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }
}

/// The last events of the activity log (the Activity section is opened from here).
private struct RecentEventsCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let events = Array(app.activity.events.prefix(6))
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Recent Events"), symbol: "clock.arrow.circlepath", tint: .gray,
                           subtitle: String(localized: "What happened and who did it")) {
                    Button("See All") { app.section = .activity }.buttonStyle(.link).font(.callout)
                }
                if events.isEmpty {
                    Text("Nothing has happened yet.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(events) { e in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: e.kind.symbol).foregroundStyle(e.kind.color).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title).font(.callout).lineLimit(1)
                            if let d = e.detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 6)
                        Text(e.time, style: .relative).font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                    }
                }
            }
        }
    }
}

/// The `overview()` cards of script modules (click opens the module).
private struct UserModuleOverviewCards: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let cards = app.userModules.modules.filter { $0.overview != nil }
        if !cards.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 18, alignment: .top)], spacing: 18) {
                ForEach(cards) { m in
                    if let n = m.overview {
                        ModuleNodeView(node: n, runtime: m.runtime)
                            .contentShape(Rectangle())
                            .onTapGesture { app.userModuleID = m.id; app.section = .custom }
                            .help(m.name)
                    }
                }
            }
        }
    }
}
