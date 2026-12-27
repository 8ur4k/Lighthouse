import SwiftUI

enum SelfControlTab: String, CaseIterable, Identifiable {
    case features, processes
    var id: String { rawValue }
    var title: String { self == .features ? String(localized: "Features") : String(localized: "Processes") }
}

/// Self Control: what Lighthouse itself costs this Mac, in total and feature by feature, with switches and modes.
struct SelfControlView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let sc = app.selfControl
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: String(localized: "Self Control"),
                             subtitle: String(localized: "What Lighthouse itself costs this Mac, in total and feature by feature"),
                             symbol: "waveform.path.ecg", tint: .cyan) {
                    HStack(spacing: 8) {
                        if let t = sc.lastSample {
                            Pill(text: String(localized: "Measured \(TR.time(t))"), color: .secondary, symbol: "clock")
                        }
                        ScaleInfoButton()
                    }
                }
                SelfSummaryCard()
                HStack(alignment: .top, spacing: 14) {
                    SelfStackCard().frame(maxWidth: .infinity)
                    GlobalModeCard().frame(width: 380)
                }
                TabStrip(items: SelfControlTab.allCases, selection: $app.selfControlTab, title: \.title)
                switch app.selfControlTab {
                case .features: SelfFeatureList()
                case .processes: SelfProcessList()
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 18)
        }
        // Demo scripts: `--demo-show selfControl/features/replay` scrolls to the first opened card.
        .onChange(of: app.selfControlOpen) { _, open in
            guard WT.isDemo, let f = open.first else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { proxy.scrollTo(f, anchor: .top) } }
        }
        .onAppear {
            guard WT.isDemo, let f = app.selfControlOpen.first else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo(f, anchor: .top) }
        }
        }
        .onAppear { sc.screenAppeared() }
        .onDisappear { sc.screenDisappeared() }
    }
}

// MARK: - Pieces

/// Seven steps, lit up to the level.
struct ImpactMeter: View {
    var level: ImpactLevel
    var height: CGFloat = 8
    var body: some View {
        HStack(spacing: 2) {
            ForEach(ImpactLevel.allCases, id: \.rawValue) { l in
                Capsule()
                    .fill(l <= level && level != .none ? l.color : Color.white.opacity(0.08))
                    .frame(height: height)
            }
        }
        .help(level.title + " — " + level.meaning)
    }
}

struct ImpactBadge: View {
    var level: ImpactLevel
    var compact = false
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(level.color).frame(width: 7, height: 7)
            Text(level.title).font((compact ? Font.caption2 : Font.caption).weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, compact ? 6 : 8).padding(.vertical, compact ? 2 : 3)
        .background(Capsule().fill(level.color.opacity(0.16)))
        .foregroundStyle(level == .none ? Color.secondary : Color.primary)
        .help(level.meaning)
    }
}

enum SelfFormat {
    static func value(_ m: SelfMetric, _ r: SelfReading) -> String {
        switch m {
        case .cpu: return TR.cpu(r.cpu)
        case .memory: return r.memory.map { Fmt.memory($0) } ?? "—"
        case .gpu: return r.gpu.map { TR.percent($0) } ?? "—"
        case .network: return Fmt.rate(r.netIn + r.netOut)
        case .disk: return r.disk.map { Fmt.rate($0) } ?? "—"
        case .energy: return r.power.map { (r.powerEstimated ? "≈ " : "") + ImpactScale.watts($0) } ?? "—"
        }
    }

    static func history(_ m: SelfMetric, _ h: SelfHistory) -> [Double] {
        switch m {
        case .cpu: return h.cpu
        case .memory: return h.memory
        case .gpu: return h.gpu
        case .network: return h.net
        case .disk: return h.disk
        case .energy: return []
        }
    }
}

// MARK: - Summary

struct SelfSummaryCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let sc = app.selfControl
        let total = sc.total
        let rated = sc.rate(total, feature: nil)   // with the explanations: one rating, shown here
        Card {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("All of Lighthouse").font(.subheadline).foregroundStyle(.secondary)
                    Text(rated.level.title).font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(rated.level.color)
                    ImpactMeter(level: rated.level, height: 10).frame(width: 210)
                    Text(rated.level.meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let w = rated.worst, rated.level > .none, let r = rated.ratings[w] {
                        Label(r.reason, systemImage: w.symbol).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("App, helper service, DPI, Replay Buffer, PharOS Connect, MCP bridge and the tools they start (\(String(sc.snapshot.processes.count)) processes).")
                        .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 250, alignment: .leading)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(SelfMetric.allCases) { m in
                        SummaryMetricTile(metric: m, value: SelfFormat.value(m, total), rating: rated.ratings[m],
                                          history: SelfFormat.history(m, sc.totalHistory))
                    }
                }
            }
        }
    }
}

struct SummaryMetricTile: View {
    var metric: SelfMetric
    var value: String
    var rating: ImpactScale.Rating?
    var history: [Double]
    var body: some View {
        let level = rating?.level ?? .none
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: metric.symbol).font(.caption.weight(.semibold)).foregroundStyle(level.color)
                Text(metric.title).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                ImpactBadge(level: level, compact: true)
            }
            Text(value).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if history.count > 1 {
                Sparkline(values: history, tint: level == .none ? .gray : level.color).frame(height: 22)
            } else {
                Spacer().frame(height: 22)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.035)))
        .help(rating?.reason ?? "")
    }
}

// MARK: - Stacked CPU chart

struct SelfStackCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let stack = app.selfControl.stack
        let series = Self.series(stack)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "CPU by feature"), symbol: "chart.bar.xaxis", tint: .cyan,
                           subtitle: String(localized: "Last \(String(SelfHistory.length)) measurements · 100 % = every core of this Mac busy"))
                StackedArea(series: series.map(\.2), colors: series.map(\.1))
                    .frame(height: 120)
                    .overlay(alignment: .topTrailing) {
                        let peak = stack.map { $0.values.reduce(0, +) }.max() ?? 0
                        Text(String(localized: "peak \(TR.cpu(peak))")).font(.caption2).foregroundStyle(.secondary).padding(4)
                    }
                FlowLegend(items: series.filter { $0.2.contains { $0 > 0 } }.map { ($0.0, $0.1) })
            }
        }
    }
}

extension SelfStackCard {
    /// The six heaviest features of the last measurements get their own colour; the rest share one band.
    static func series(_ stack: [[SelfFeature: Double]]) -> [(String, Color, [Double])] {
        var sums: [SelfFeature: Double] = [:]
        for s in stack { for (f, v) in s { sums[f, default: 0] += v } }
        let top = sums.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(6).map(\.key)
        let rest = SelfFeature.allCases.filter { !top.contains($0) }
        return top.map { f in (f.title, f.tint, stack.map { $0[f] ?? 0 }) }
            + [(String(localized: "Others"), Color.gray, stack.map { s in rest.reduce(0) { $0 + (s[$1] ?? 0) } })]
    }
}

/// Stacked areas drawn in one Canvas (cheap to redraw every second, unlike a Swift Charts mark per point).
struct StackedArea: View {
    var series: [[Double]]
    var colors: [Color]
    var body: some View {
        Canvas { ctx, size in
            let n = series.map(\.count).max() ?? 0
            guard n > 1 else { return }
            var totals = [Double](repeating: 0, count: n)
            for s in series { for i in 0..<min(n, s.count) { totals[i] += s[i] } }
            let top = max(totals.max() ?? 0, 1) * 1.1
            let step = size.width / CGFloat(SelfHistory.length - 1)
            let x0 = size.width - CGFloat(n - 1) * step
            func y(_ v: Double) -> CGFloat { size.height - CGFloat(v / top) * size.height }
            var base = [Double](repeating: 0, count: n)
            for (k, s) in series.enumerated() {
                var upper = base
                for i in 0..<min(n, s.count) { upper[i] += s[i] }
                var p = Path()
                p.move(to: CGPoint(x: x0, y: y(upper[0])))
                for i in 1..<n { p.addLine(to: CGPoint(x: x0 + CGFloat(i) * step, y: y(upper[i]))) }
                for i in stride(from: n - 1, through: 0, by: -1) { p.addLine(to: CGPoint(x: x0 + CGFloat(i) * step, y: y(base[i]))) }
                p.closeSubpath()
                ctx.fill(p, with: .color(colors[k].opacity(0.55)))
                var line = Path()
                line.move(to: CGPoint(x: x0, y: y(upper[0])))
                for i in 1..<n { line.addLine(to: CGPoint(x: x0 + CGFloat(i) * step, y: y(upper[i]))) }
                ctx.stroke(line, with: .color(colors[k]), lineWidth: 1)
                base = upper
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.03)))
        .accessibilityHidden(true)
    }
}

struct FlowLegend: View {
    var items: [(String, Color)]
    var body: some View {
        HStack(spacing: 12) {
            ForEach(items.indices, id: \.self) { i in
                HStack(spacing: 4) {
                    Circle().fill(items[i].1).frame(width: 7, height: 7)
                    Text(items[i].0).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - One mode for all

struct GlobalModeCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirm: LoadMode?
    var body: some View {
        let common = app.selfControl.commonMode
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Mode for everything"), symbol: "dial.medium", tint: common?.color ?? .secondary,
                           subtitle: common == nil ? String(localized: "Features have different modes") : common!.summary)
                HStack(spacing: 6) {
                    ForEach(LoadMode.allCases) { m in
                        Button { confirm = m } label: {
                            VStack(spacing: 3) {
                                Image(systemName: m.symbol).font(.system(size: 14, weight: .semibold))
                                Text(m.title).font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .foregroundStyle(common == m ? Color.black : m.color)
                            .background(RoundedRectangle(cornerRadius: 9).fill(common == m ? m.color : m.color.opacity(0.12)))
                            .contentShape(RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .help(m.summary)
                    }
                }
                Text("Sets every feature that has the mode; each one can still be changed on its own below. Replay Buffer's picture settings change with it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(confirm.map { String(localized: "Put every feature in \($0.title)?") } ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if let m = confirm {
                Button(String(localized: "Switch to \(m.title)")) { app.setAllModes(m); confirm = nil }
                Button("Cancel", role: .cancel) { confirm = nil }
            }
        } message: {
            if let m = confirm { Text(m.summary) }
        }
    }
}

// MARK: - Features

struct SelfFeatureList: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var sortByLoad = true
    var body: some View {
        let sc = app.selfControl
        // A removed module's feature is not shown unless it still costs something (its service may still run).
        let all = SelfFeature.allCases.filter { app.featureShown($0) }
        let list = sortByLoad ? sc.heaviestOrder(all) : all
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Click a feature for its details, charts and what each mode changes.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                SegPicker($sortByLoad, [(true, String(localized: "Heaviest first")), (false, String(localized: "Fixed order"))]).frame(width: 240)
            }
            ForEach(list) { f in
                SelfFeatureCard(feature: f, expanded: app.selfControlOpen.contains(f)) {
                    if app.selfControlOpen.contains(f) { app.selfControlOpen.remove(f) } else { app.selfControlOpen.insert(f) }
                }
                .id(f)
            }
        }
    }
}

struct SelfFeatureCard: View {
    private var app: AppModel { AppModel.shared }
    var feature: SelfFeature
    var expanded: Bool
    var toggle: () -> Void

    var body: some View {
        let sc = app.selfControl
        let f = feature
        let r = sc.reading(f)
        let rated = sc.rated[f] ?? SelfRated()
        let on = app.featureOn(f)
        let off = on == false
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(f.tint.gradient).frame(width: 34, height: 34)
                        Image(systemName: f.symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    }
                    .opacity(off ? 0.45 : 1)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(f.title).font(.headline)
                            if off { Pill(text: String(localized: "Off"), color: .secondary) }
                            if !f.modes.isEmpty, sc.mode(f) != .normal {
                                Pill(text: sc.mode(f).title, color: sc.mode(f).color, symbol: sc.mode(f).symbol)
                            }
                        }
                        Text(compactLine(r, rated)).font(.caption).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Sparkline(values: sc.history[f]?.cpu ?? [], tint: rated.level == .none ? .gray : rated.level.color)
                        .frame(width: 110, height: 26)
                    VStack(alignment: .trailing, spacing: 4) {
                        ImpactBadge(level: off ? .none : rated.level)
                        ImpactMeter(level: off ? .none : rated.level, height: 5).frame(width: 84)
                    }
                    .frame(width: 100, alignment: .trailing)
                    if f.canToggle {
                        Toggle("", isOn: Binding(get: { on ?? false }, set: { app.setFeature(f, on: $0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                            .disabled(on == nil)
                            .help(on == nil ? (app.featureUnavailableReason(f) ?? "") : (on! ? String(localized: "Turn off") : String(localized: "Turn on")))
                    } else {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary).frame(width: 32)
                            .help(String(localized: "Always on: cannot be turned off here."))
                    }
                    Button(action: toggle) {
                        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                if !f.modes.isEmpty {
                    ModeBar(feature: f)
                }
                if expanded { details(r, rated, on: on) }
            }
        }
        .opacity(off ? 0.8 : 1)
    }

    private func compactLine(_ r: SelfReading, _ rated: SelfRated) -> String {
        var parts = [String(localized: "CPU \(TR.cpu(r.cpu))")]
        if let m = r.memory { parts.append(Fmt.memory(m)) }
        if let g = r.gpu, g >= 0.1 { parts.append(String(localized: "GPU \(TR.percent(g))")) }
        if r.netIn + r.netOut > 0 { parts.append("↓\(Fmt.rate(r.netIn)) ↑\(Fmt.rate(r.netOut))") }
        if let d = r.disk, d > 0 { parts.append(String(localized: "disk \(Fmt.rate(d))")) }
        if let p = r.power, p >= 1 { parts.append((r.powerEstimated ? "≈" : "") + ImpactScale.watts(p)) }
        return feature.place + " · " + parts.joined(separator: " · ")
    }

    @ViewBuilder private func details(_ r: SelfReading, _ rated: SelfRated, on: Bool?) -> some View {
        let sc = app.selfControl
        let f = feature
        let h = sc.history[f] ?? SelfHistory()
        let rated = sc.rate(r, feature: f)   // with the explanations, only for an open card
        Divider().opacity(0.5)
        Text(f.about).font(.callout).fixedSize(horizontal: false, vertical: true)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(SelfMetric.allCases) { m in
                if let rating = rated.ratings[m] {
                    MetricDetailTile(metric: m, value: SelfFormat.value(m, r), rating: rating, history: SelfFormat.history(m, h))
                }
            }
        }
        if f == .dpi {
            Label("Network: the relay carries other apps' connections. That traffic is theirs, so it is not shown here.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if r.memory == nil && f != .other {
            Label("Runs inside the Lighthouse app: its memory and disk use are part of the app's and cannot be told apart. Energy is estimated from its CPU share.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !f.modes.isEmpty {
            ModeTable(feature: f)
        } else {
            Label(f.noModesReason, systemImage: "slider.horizontal.below.rectangle").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if f.canToggle {
            VStack(alignment: .leading, spacing: 3) {
                Text("If you turn it off").font(.caption.weight(.semibold))
                Text(f.offEffect).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let why = app.featureUnavailableReason(f) {
                    Text(why).font(.caption).foregroundStyle(.orange)
                }
                Text("Your choice is remembered after a restart.").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        if let s = f.section {
            Button { app.section = s } label: { Label(String(localized: "Open \(s.title)"), systemImage: "arrow.right.circle") }
                .buttonStyle(.link)
        }
    }
}

struct MetricDetailTile: View {
    var metric: SelfMetric
    var value: String
    var rating: ImpactScale.Rating
    var history: [Double]
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: metric.symbol).font(.caption.weight(.semibold)).foregroundStyle(rating.level.color)
                Text(metric.title).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                ImpactBadge(level: rating.level, compact: true)
            }
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
            if history.count > 1 {
                Sparkline(values: history, tint: rating.level == .none ? .gray : rating.level.color).frame(height: 26)
            }
            Text(rating.reason).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.035)))
    }
}

/// The five modes as one row of buttons; modes a feature does not have are dimmed.
struct ModeBar: View {
    private var app: AppModel { AppModel.shared }
    var feature: SelfFeature
    var body: some View {
        let current = app.selfControl.mode(feature)
        HStack(spacing: 3) {
            ForEach(LoadMode.allCases) { m in
                let has = feature.modes.contains(m)
                let on = has && m == current
                Button { app.setFeatureMode(feature, m) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: m.symbol).font(.system(size: 10, weight: .semibold))
                        Text(m.title).font(.system(size: 11, weight: on ? .bold : .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .foregroundStyle(on ? Color.black : (has ? m.color : Color.secondary.opacity(0.4)))
                    .background(RoundedRectangle(cornerRadius: 6).fill(on ? m.color : Color.white.opacity(has ? 0.05 : 0.02)))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(!has)
                .help(has ? feature.effect(m) : feature.noModesReason)
            }
        }
    }
}

/// Every mode with what it changes; the current one is marked.
struct ModeTable: View {
    private var app: AppModel { AppModel.shared }
    var feature: SelfFeature
    var body: some View {
        let current = app.selfControl.mode(feature)
        VStack(alignment: .leading, spacing: 5) {
            Text("What each mode changes").font(.caption.weight(.semibold))
            ForEach(LoadMode.allCases) { m in
                let has = feature.modes.contains(m)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(m.title).font(.system(size: 10, weight: .bold)).foregroundStyle(has ? m.color : .secondary)
                        .frame(width: 62, alignment: .leading)
                    Text(has ? feature.effect(m) : String(localized: "Not available."))
                        .font(.caption).foregroundStyle(has ? (m == current ? .primary : .secondary) : .tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    if m == current && has {
                        Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(m.color)
                    }
                }
            }
            if feature.modes.count < LoadMode.allCases.count {
                Text(feature.noModesReason).font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.03)))
    }
}

// MARK: - Processes

struct SelfProcessList: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let sc = app.selfControl
        let procs = sc.snapshot.processes
        Card(padding: 12) {
            LazyVStack(alignment: .leading, spacing: 0) {
                row(header: true, name: String(localized: "Process"), feature: String(localized: "Feature"), pid: "PID",
                    cells: [String(localized: "CPU"), String(localized: "Memory"), String(localized: "GPU"), String(localized: "Network"), String(localized: "Disk"), String(localized: "Energy")],
                    level: nil, symbol: nil, tint: .secondary, root: false)
                Divider().opacity(0.5)
                if procs.isEmpty {
                    Text("Measuring…").font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                ForEach(procs) { p in
                    let rated = sc.rate(SelfReading(process: p), feature: p.feature, explain: false)
                    row(header: false, name: p.name, feature: p.kind == .app ? String(localized: "All in-app features") : p.feature.title, pid: String(p.pid),
                        cells: p.measured ? [TR.cpu(p.cpu), Fmt.memory(p.memory), p.gpu >= 0.1 ? TR.percent(p.gpu) : "—",
                                             p.netIn + p.netOut > 0 ? Fmt.rate(p.netIn + p.netOut) : "—", p.disk > 0 ? Fmt.rate(p.disk) : "—",
                                             p.power >= 1 ? ImpactScale.watts(p.power) : "—"]
                                         : [TR.cpu(p.cpu), "—", "—", "—", "—", "—"],
                        level: rated.level, symbol: p.kind == .app ? "app.fill" : (p.kind == .service ? p.feature.symbol : "terminal"),
                        tint: p.feature.tint, root: p.isRoot)
                    Divider().opacity(0.25)
                }
                if procs.contains(where: { $0.isRoot && !$0.measured }) {
                    Label("Root processes are measured through the helper service; without it only their CPU and memory are read (every 5 s).", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }
                Text("Tools such as nettop or ps belong to the feature that started them. Short-lived ones appear only while they run.")
                    .font(.caption2).foregroundStyle(.tertiary).padding(.top, 6)
            }
        }
    }

    private func row(header: Bool, name: String, feature: String, pid: String, cells: [String], level: ImpactLevel?, symbol: String?, tint: Color, root: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if let symbol { Image(systemName: symbol).foregroundStyle(tint) } else { Color.clear }
            }
            .frame(width: 18)
            HStack(spacing: 4) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if root { Pill(text: "root", color: .orange) }
            }
            .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
            Text(feature).lineLimit(1).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
            Text(pid).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            ForEach(cells.indices, id: \.self) { i in
                Text(cells[i]).monospacedDigit().lineLimit(1).frame(width: i == 3 ? 82 : 66, alignment: .trailing)
            }
            Group {
                if let level { ImpactBadge(level: level, compact: true) } else { Text("Impact") }
            }
            .frame(width: 96, alignment: .trailing)
        }
        .font(header ? .caption.weight(.semibold) : .callout)
        .foregroundStyle(header ? .secondary : .primary)
        .padding(.vertical, header ? 4 : 6)
    }
}

// MARK: - How it is rated

struct ScaleInfoButton: View {
    @ViewState private var show = false
    var body: some View {
        Button { show.toggle() } label: { Label("How is this rated?", systemImage: "questionmark.circle") }
            .buttonStyle(.bordered).controlSize(.small)
            .popover(isPresented: $show, arrowEdge: .bottom) { ScaleInfoView() }
    }
}

struct ScaleInfoView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var metric: SelfMetric = .cpu
    var body: some View {
        let p = app.selfControl.profile
        VStack(alignment: .leading, spacing: 10) {
            Text("Rated against this Mac").font(.headline)
            VStack(alignment: .leading, spacing: 3) {
                KV(key: String(localized: "CPU"), value: String(localized: "\(String(p.cores)) cores (\(String(p.perfCores)) performance)"))
                KV(key: String(localized: "Memory"), value: Fmt.memory(p.memory, decimals: 0))
                KV(key: String(localized: "Internet"), value: "↓ \(Fmt.rate(p.netDown))  ↑ \(Fmt.rate(p.netUp))")
                Text(p.netMeasured
                     ? String(localized: "The fastest speed this Mac held for a few seconds lately (fades slowly, so a slower line is followed).")
                     : String(localized: "Not measured yet: a modest line is assumed, which rates traffic strictly. A large download teaches the real speed."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Only Lighthouse's own use is measured and rated; what other apps do never changes a rating. The same use is rated higher on a smaller Mac or a slower line. A feature that keeps a whole core busy is rated at least \"\(ImpactLevel.high.title)\".")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SegPicker($metric, SelfMetric.allCases.map { ($0, $0.title) })
            VStack(alignment: .leading, spacing: 4) {
                ForEach(ImpactScale.explain(metric, p), id: \.0.rawValue) { row in
                    HStack {
                        ImpactBadge(level: row.0, compact: true).frame(width: 96, alignment: .leading)
                        Text(row.1).font(.caption).monospacedDigit()
                        Spacer()
                    }
                }
            }
            if metric == .cpu {
                Text(String(localized: "100 % = all \(String(p.cores)) cores busy, the same scale as Performance. One whole core is \(TR.percent(100 / Double(p.cores))) on this Mac."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if metric == .disk || metric == .energy {
                Text(metric == .disk ? String(localized: "Disk rates are the same for every Mac: constant writing wears the SSD and keeps it awake.")
                                     : String(localized: "Without a battery energy only costs power and warmth: its steps are twice as wide on a desktop Mac."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 430)
    }
}
