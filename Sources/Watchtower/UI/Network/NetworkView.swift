import SwiftUI
import Charts

struct NetworkView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Network"), subtitle: String(localized: "Which app, where, how much — even behind a VPN"), symbol: "network", tint: .blue) {
                if app.network.vpn.active {
                    Pill(text: String(localized: "VPN on · \(app.network.vpn.carrierName ?? app.network.vpn.interfaces.sorted().first ?? "")"), color: .green, symbol: "lock.fill")
                }
            }
            ThroughputHeader()
            TabStrip(items: NetworkTab.allCases, selection: $app.networkTab, title: \.title,
                     badge: { $0 == .apps ? app.network.apps.filter { $0.bypassFlows > 0 && app.network.vpn.active }.count : nil })
            Group {
                switch app.networkTab {
                case .apps: NetworkAppsTab()
                case .connections: ConnectionsTab()
                case .domains: DomainsTab()
                case .history: HistoryTab()
                case .listening: ListeningTab()
                case .wifi: WiFiVPNTab()
                case .diagnostics: DiagnosticsTab()
                case .packets: PacketsTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }
}

private struct ThroughputHeader: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let n = app.network
        let pts = Array(n.history.suffix(300))
        Card(padding: 14) {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    bigRate(String(localized: "Download"), n.snapshot.appsInRate, .wtDown, "arrow.down")
                    bigRate(String(localized: "Upload"), n.snapshot.appsOutRate, .wtUp, "arrow.up")
                }
                .frame(width: 170, alignment: .leading)
                Chart {
                    ForEach(pts) { p in
                        AreaMark(x: .value(String(localized: "Time"), p.time), y: .value(String(localized: "Speed"), p.down), series: .value(String(localized: "Direction"), String(localized: "Download")))
                            .foregroundStyle(LinearGradient(colors: [Color.wtDown.opacity(0.5), Color.wtDown.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value(String(localized: "Time"), p.time), y: .value(String(localized: "Speed"), p.down), series: .value(String(localized: "Direction"), String(localized: "Download")))
                            .foregroundStyle(Color.wtDown).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.5))
                        LineMark(x: .value(String(localized: "Time"), p.time), y: .value(String(localized: "Speed"), p.up), series: .value(String(localized: "Direction"), String(localized: "Upload")))
                            .foregroundStyle(Color.wtUp).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.3))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.rate(d)).font(.caption2) } }
                    }
                }
                .chartXAxis {
                    let ticks = TimeTicks(pts.first?.time, pts.last?.time)
                    AxisMarks(values: ticks.dates) { v in
                        AxisValueLabel { if let d = v.as(Date.self) { Text(ticks.label(d)).font(.caption2) } }
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 110)
                VStack(alignment: .leading, spacing: 8) {
                    Group {
                        mini(String(localized: "Downloaded today"), Fmt.bytes(n.snapshot.todayIn))
                        mini(String(localized: "Uploaded today"), Fmt.bytes(n.snapshot.todayOut))
                    }
                    .help(n.snapshot.todayLocal >= 1_000_000
                          ? String(localized: "Internet traffic only. Transfers that stay on the local network (iPhone camera, AirDrop, printer, NAS) today: \(Fmt.bytes(n.snapshot.todayLocal)); they don't count against your internet quota.")
                          : String(localized: "Internet traffic only; transfers that stay on the local network (iPhone camera, AirDrop, printer, NAS) are not counted."))
                    mini(String(localized: "Peak (session)"), "↓ \(Fmt.rate(n.peakDown)) · ↑ \(Fmt.rate(n.peakUp))")
                    mini(String(localized: "Open connections"), String(localized: "\(n.flows.filter { !$0.isListening }.count) · \(n.apps.count) apps"))
                }
                .frame(width: 210, alignment: .leading)
            }
        }
    }

    func bigRate(_ t: String, _ v: Double, _ c: Color, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(t, systemImage: s).font(.caption).foregroundStyle(c)
            Text(Fmt.rate(v)).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
            Text(Fmt.bits(v)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    func mini(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(t).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
        }
    }
}

// MARK: - Apps tab

struct NetworkAppsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var sort = [KeyPathComparator(\Slot<NetAppUsage>.item.todayTotal, order: .reverse)]
    @ViewState private var search = ""
    @ViewState private var showInactive = true
    @ViewState private var sigFilter = SigFilter.load()
    /// Bumped when a signature lookup finishes, so the filter re-runs before the next one-second refresh.
    @ViewState private var sigTick = 0

    func signature(_ a: NetAppUsage) -> SigFilterKind {
        guard let p = a.path else { return .unknown }
        guard let info = SignatureCache.shared.lookup(p, completion: { _ in Task { @MainActor in sigTick &+= 1 } }) else { return .unknown }
        return SigFilterKind.of(info)
    }

    var body: some View {
        let all = app.network.apps
        let total = Double(max(1, all.filter { !$0.isVPNCarrier }.reduce(Int64(0)) { $0 + $1.todayTotal }))
        let _ = sigTick
        let kinds = Dictionary(uniqueKeysWithValues: all.map { ($0.id, signature($0)) })
        let counts = all.filter { showInactive || $0.totalRate > 0 }.reduce(into: [SigFilterKind: Int]()) { $0[kinds[$1.id] ?? .unknown, default: 0] += 1 }
        let rows = all.filter { a in
            (search.isEmpty || a.name.localizedCaseInsensitiveContains(search)) && (showInactive || a.totalRate > 0)
                && sigFilter.allows(kinds[a.id] ?? .unknown)
        }.slots(sortedBy: sort)
        let selection = Binding.slotSelection(rows, key: \NetAppUsage.id, get: { app.selectedNetApp }, set: { app.selectedNetApp = $0 })
        HStack(spacing: 14) {
            VStack(spacing: 8) {
                HStack {
                    TextField("Search apps", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Toggle("Show inactive ones too", isOn: $showInactive).toggleStyle(.checkbox)
                    SignatureFilterMenu(filter: $sigFilter, counts: counts)
                    Spacer()
                    Text("\(rows.count) apps").font(.caption).foregroundStyle(.secondary)
                }
                Table(rows, selection: selection, sortOrder: $sort) {
                    TableColumn(String(localized: "App"), value: \.item.name) { r in let a = r.item;
                        HStack(spacing: 8) {
                            AppIconView(path: a.path, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(a.name).lineLimit(1)
                                    if a.isDPIRelay { Pill(text: String(localized: "DPI relay"), color: .mint) } else if a.isVPNCarrier { Pill(text: String(localized: "VPN tunnel"), color: .green) }
                                    if a.bypassFlows > 0 && app.network.vpn.active { Pill(text: String(localized: "Outside VPN"), color: .orange, symbol: "exclamationmark.triangle.fill") }
                                    if let r = app.rules.rule(forApp: a.path ?? a.id) { Pill(text: r.action == .block ? String(localized: "Blocked") : String(localized: "Limited"), color: r.action == .block ? .red : .yellow) }
                                }
                                // Always two lines: rows are positional (`Slot`) and must keep one height.
                                Text(a.categories.first.map { c in c.category.title + (c.topLabel.map { " · \($0)" } ?? "") } ?? " ")
                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .agentHighlight(a.id)
                    }
                    .width(min: 220, ideal: 280)
                    TableColumn(String(localized: "Signature")) { r in
                        if let p = r.item.path { SignatureBadge(info: SignatureCache.shared.cached(p)).lineLimit(1) } else { Text("—").foregroundStyle(.tertiary) }
                    }
                    .width(min: 90, ideal: 150)
                    TableColumn(String(localized: "Download"), value: \.item.inRate) { r in let a = r.item; Text(a.inRate > 0 ? Fmt.rate(a.inRate) : "—").monospacedDigit().foregroundStyle(a.inRate > 0 ? Color.wtDown : .secondary) }
                        .width(90)
                    TableColumn(String(localized: "Upload"), value: \.item.outRate) { r in let a = r.item; Text(a.outRate > 0 ? Fmt.rate(a.outRate) : "—").monospacedDigit().foregroundStyle(a.outRate > 0 ? Color.wtUp : .secondary) }
                        .width(90)
                    TableColumn(String(localized: "Today"), value: \.item.todayTotal) { r in let a = r.item;
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.todayTotal > 0 ? Fmt.bytes(a.todayTotal) : "—").monospacedDigit().foregroundStyle(a.todayTotal > 0 ? .primary : .secondary)
                            if a.todayLocal >= 1_000_000 {
                                Text("+\(Fmt.bytes(a.todayLocal)) local").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    .help("Traffic that stays on the local network (e.g. between iPhone and Mac); it doesn't count against your internet quota.")
                            }
                        }
                    }
                    .width(96)
                    TableColumn("Share") { r in let a = r.item;
                        HStack(spacing: 6) {
                            UsageBar(fraction: a.isVPNCarrier ? 0 : Double(a.todayTotal) / total, tint: .blue, height: 5).frame(width: 60)
                            Text(a.isVPNCarrier ? "—" : TR.percent(Double(a.todayTotal) / total * 100)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .width(110)
                    TableColumn(String(localized: "Connections"), value: \.item.connectionCount) { r in let a = r.item; Text("\(a.connectionCount)").monospacedDigit().foregroundStyle(.secondary) }
                        .width(64)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if let key = app.selectedNetApp, let a = app.network.app(key) {
                NetAppDetail(appUsage: a)
                    .frame(width: 400)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: app.selectedNetApp)
        .onChange(of: sigFilter) { _, f in f.save() }
    }
}

struct NetAppDetail: View {
    private var app: AppModel { AppModel.shared }
    var appUsage: NetAppUsage

    var body: some View {
        let a = appUsage
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AppIconView(path: a.path, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.name).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(a.path.map(AIPrivacy.path) ?? a.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let p = a.path { SignatureBadge(info: SignatureCache.shared.lookup(p)) }
                    }
                    Spacer()
                    Button { app.selectedNetApp = nil } label: { Image(systemName: "xmark.circle.fill").font(.title3) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            RateLabel(down: a.inRate, up: a.outRate)
                            Spacer()
                            Text("\(a.connectionCount) connections").font(.caption).foregroundStyle(.secondary)
                        }
                        if a.history.count > 2 { Sparkline(values: a.history, tint: .wtDown).frame(height: 40) }
                        HStack {
                            KVSmall(String(localized: "Today"), Fmt.bytes(a.todayTotal))
                            KVSmall(String(localized: "↓ Today"), Fmt.bytes(a.todayIn))
                            KVSmall(String(localized: "↑ Today"), Fmt.bytes(a.todayOut))
                            KVSmall(String(localized: "This session"), Fmt.bytes(a.sessionTotal))
                        }
                        if a.todayLocal >= 1_000_000 {
                            Label("\(Fmt.bytes(a.todayLocal)) stayed on the local network today (e.g. between iPhone and Mac). It doesn't count against your internet quota; the \"Today\" figures above count only the internet.", systemImage: "house")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if app.network.vpn.active {
                    VPNSplitCard(a: a)
                }
                RuleControl(a: a)
                CategoryBreakdown(a: a)
                HostsList(a: a)
                LiveFlowsList(a: a)
                AIExplainButton(kind: String(localized: "network usage"), subject: a.name) {
                    var f: [String: String] = [String(localized: "app"): a.name, String(localized: "today"): Fmt.bytes(a.todayTotal), String(localized: "now"): "↓\(Fmt.rate(a.inRate)) ↑\(Fmt.rate(a.outRate))"]
                    f["kategoriler"] = a.categories.prefix(6).map { "\($0.category.title): \(Fmt.bytes($0.total))" }.joined(separator: ", ")
                    f[String(localized: "destinations")] = a.hosts.prefix(12).map { "\($0.host) (\(Fmt.bytes($0.total)))" }.joined(separator: ", ")
                    if let p = a.path { f[String(localized: "location")] = AIPrivacy.path(p) }
                    return f
                }
            }
            .padding(.vertical, 4)
        }
    }
}

struct KVSmall: View {
    var k: String
    var v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct VPNSplitCard: View {
    var a: NetAppUsage
    var body: some View {
        Card(padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: a.bypassFlows > 0 ? "lock.open.trianglebadge.exclamationmark" : "lock.fill")
                    .foregroundStyle(a.bypassFlows > 0 ? .orange : .green).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.isDPIRelay ? String(localized: "This is the DPI Bypass service itself") : a.isVPNCarrier ? String(localized: "This app is the VPN tunnel itself") : (a.bypassFlows > 0 ? String(localized: "\(a.bypassFlows) connections bypass the VPN") : String(localized: "All its traffic goes through the VPN tunnel")))
                        .font(.callout.weight(.semibold))
                    Text(a.isDPIRelay ? String(localized: "It forwards other apps' web traffic for them; left out of the totals so nothing is counted twice.") :
                            a.isVPNCarrier ? String(localized: "It carries other apps' encrypted traffic; left out of the totals so nothing is counted twice.") :
                            String(localized: "Through the VPN: \(a.vpnFlows) · direct: \(a.bypassFlows). Destinations are visible even inside the VPN."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct RuleControl: View {
    private var app: AppModel { AppModel.shared }
    var a: NetAppUsage
    @ViewState private var mode = 0
    @ViewState private var down: Double = LimitSteps.defaultDown
    @ViewState private var up: Double = LimitSteps.defaultUp
    @ViewState private var loaded = false

    var paths: [String] { [a.path ?? a.id] }

    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Internet access"), symbol: "slider.horizontal.3", tint: .indigo)
                SegPicker($mode, [(0, String(localized: "Allowed")), (1, String(localized: "Speed limit")), (2, String(localized: "Blocked"))])
                .labelsHidden()
                if mode == 1 {
                    LimitEditor(down: $down, up: $up)
                }
                HStack {
                    Text(explanation).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Apply") { apply() }.buttonStyle(.borderedProminent).controlSize(.small)
                }
                HelperRequiredNote(feature: String(localized: "Blocking and speed limit"))
            }
        }
        .onAppear(perform: load)
        .onChange(of: a.id) { _, _ in loaded = false; load() }
    }

    var explanation: String {
        switch mode {
        case 1: return String(localized: "All of this app's connections drop to the chosen speed.")
        case 2: return String(localized: "The app can't connect to the internet at all.")
        default: return String(localized: "No restrictions.")
        }
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        if let r = app.rules.rules(forPaths: paths).first(where: { $0.enabled && $0.isAppWide }) {
            mode = r.action == .block ? 2 : 1
            down = Double(r.downKbps ?? Int(LimitSteps.defaultDown))
            up = Double(r.upKbps ?? Int(LimitSteps.defaultUp))
        } else {
            mode = 0
            down = LimitSteps.defaultDown
            up = LimitSteps.defaultUp
        }
    }

    func apply() {
        switch mode {
        case 2: app.blockApp(key: a.id, name: a.name, paths: paths)
        case 1: app.limitApp(key: a.id, name: a.name, paths: paths, downKbps: Int(down), upKbps: Int(up))
        default: app.removeRules(paths: paths, name: a.name)
        }
        app.flash(mode == 0 ? String(localized: "\(a.name) released") : (mode == 1 ? String(localized: "\(a.name) speed limited") : String(localized: "\(a.name) won't be able to reach the internet")))
    }
}

private struct CategoryBreakdown: View {
    var a: NetAppUsage
    var body: some View {
        let cats = a.categories.filter { $0.total > 0 }
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "What the traffic is for"), symbol: "chart.pie.fill", tint: .blue, subtitle: String(localized: "What inside the app uses how much"))
                if cats.isEmpty {
                    Text("Not enough traffic yet.").font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .center, spacing: 14) {
                        Chart(cats) { c in
                            SectorMark(angle: .value(String(localized: "Bytes"), c.total), innerRadius: .ratio(0.62), angularInset: 1.2)
                                .foregroundStyle(c.category.color)
                                .cornerRadius(3)
                        }
                        .frame(width: 110, height: 110)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(cats.prefix(6)) { c in
                                HStack(spacing: 6) {
                                    Image(systemName: c.category.symbol).foregroundStyle(c.category.color).frame(width: 16)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(c.category.title).font(.caption.weight(.semibold))
                                        if let l = c.topLabel { Text(l).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                                    }
                                    Spacer()
                                    Text(Fmt.bytes(c.total)).font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                    if let top = cats.first {
                        Text(top.category.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct HostsList: View {
    private var app: AppModel { AppModel.shared }
    var a: NetAppUsage
    var body: some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Destinations"), symbol: "globe", tint: .teal, subtitle: String(localized: "Addresses it connected to this session"))
                if a.hosts.isEmpty { Text("No destinations yet.").font(.callout).foregroundStyle(.secondary) }
                ForEach(a.hosts.prefix(14)) { h in
                    HStack(spacing: 8) {
                        Image(systemName: h.category.symbol).foregroundStyle(h.category.color).frame(width: 16)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(h.host).font(.caption).lineLimit(1).truncationMode(.middle)
                            Text([h.label, h.org].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(Fmt.bytes(h.total)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .contextMenu {
                        if !IPKit.isIPLiteral(h.host) {
                            Button("Block this domain everywhere") { app.rules.blockDomain(IPKit.baseDomain(h.host)); app.flash(String(localized: "\(IPKit.baseDomain(h.host)) blocked")) }
                        }
                        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(h.host, forType: .string) }
                    }
                }
            }
        }
    }
}

private struct LiveFlowsList: View {
    private var app: AppModel { AppModel.shared }
    var a: NetAppUsage
    var body: some View {
        let flows = app.network.flows(for: a.id).filter { !$0.isListening }.sorted { ($0.inRate + $0.outRate, $0.totalBytes) > ($1.inRate + $1.outRate, $1.totalBytes) }
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Live connections"), symbol: "point.3.filled.connected.trianglepath.dotted", tint: .blue, subtitle: String(localized: "\(flows.count) connections"))
                ForEach(flows.prefix(12)) { f in
                    HStack(spacing: 8) {
                        Image(systemName: f.viaVPN ? "lock.fill" : (f.bypassesVPN ? "lock.open.fill" : "circle.fill"))
                            .font(.system(size: f.viaVPN || f.bypassesVPN ? 10 : 5)).foregroundStyle(f.viaVPN ? .green : (f.bypassesVPN ? .orange : .secondary)).frame(width: 12)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(f.displayRemote).font(.caption).lineLimit(1).truncationMode(.middle)
                            Text("\(f.proto.uppercased()) \(String(f.remotePort))\(f.service.map { " (\($0))" } ?? "") · \(f.iface)\(f.displayRTT.map { String(format: " · %.0f ms", $0) } ?? "")")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if f.inRate + f.outRate > 0 { RateLabel(down: f.inRate, up: f.outRate, compact: true) }
                        else { Text(Fmt.bytes(f.totalBytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}


/// Time-axis ticks for a short live chart: whole minutes once the span allows it, otherwise every 15 or 30 seconds
/// with seconds in the label, so two ticks never read the same ("15:04 15:04 15:04").
struct TimeTicks {
    let dates: [Date]
    let withSeconds: Bool

    init(_ start: Date?, _ end: Date?) {
        guard let start, let end, end > start else { dates = []; withSeconds = false; return }
        let span = end.timeIntervalSince(start)
        let step: TimeInterval = span >= 180 ? 60 : (span >= 60 ? 30 : 15)
        withSeconds = step < 60
        var t = (start.timeIntervalSinceReferenceDate / step).rounded(.up) * step
        var out: [Date] = []
        while t <= end.timeIntervalSinceReferenceDate, out.count < 12 {
            out.append(Date(timeIntervalSinceReferenceDate: t))
            t += step
        }
        dates = out
    }

    func label(_ d: Date) -> String {
        withSeconds ? d.formatted(.dateTime.hour().minute().second()) : d.formatted(.dateTime.hour().minute())
    }
}
