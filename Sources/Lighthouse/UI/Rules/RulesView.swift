import SwiftUI
import LighthouseKit

struct RulesView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var addingNet = false
    @ViewState private var addingAlert = false
    @ViewState private var newDomain = ""

    var body: some View {
        let r = app.rules
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: String(localized: "Rules"), subtitle: String(localized: "Internet blocks, speed limits, domain blocks and automatic alerts"), symbol: "slider.horizontal.3", tint: .indigo)
                EnforcementCard()
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: String(localized: "App rules"), symbol: "network.badge.shield.half.filled", tint: .indigo, subtitle: String(localized: "Cut an app's internet completely or limit its speed")) {
                            Button { addingNet = true } label: { Label("Add Rule", systemImage: "plus") }
                        }
                        if r.netRules.isEmpty {
                            Text("No rules yet. You can also add a rule by choosing an app on the Network screen and picking \"Block\" or \"Speed limit\".").font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(r.netRules, id: \.id) { rule in NetRuleRow(rule: rule) }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: String(localized: "Blocked domains"), symbol: "nosign", tint: .red, subtitle: String(localized: "No app can reach these sites (subdomains included)"))
                        HStack {
                            TextField("e.g. ad-site.com", text: $newDomain).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                                .onSubmit(addDomain)
                            Button("Block", action: addDomain).disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                            Spacer()
                        }
                        if r.blockedDomains.isEmpty { Text("No blocked domains.").font(.callout).foregroundStyle(.secondary) }
                        FlowLayout(spacing: 6) {
                            ForEach(r.blockedDomains, id: \.self) { d in
                                HStack(spacing: 5) {
                                    Image(systemName: "nosign").font(.caption2).foregroundStyle(.red)
                                    Text(d).font(.callout)
                                    Button { r.unblockDomain(d); app.log(.rule, String(localized: "\(d) unblocked"), actor: "You") } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(Color.red.opacity(0.10)))
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: String(localized: "Alerts"), symbol: "bell.badge.fill", tint: .orange, subtitle: String(localized: "Lighthouse notifies you in these cases")) {
                            Button { addingAlert = true } label: { Label("Add Alert", systemImage: "plus") }
                        }
                        ForEach(r.alertRules, id: \.id) { a in
                            HStack(spacing: 10) {
                                Image(systemName: a.kind.symbol).foregroundStyle(.orange).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(a.summary).font(.callout)
                                    if let f = a.lastFired { Text("Last triggered \(TR.ago(f))").font(.caption2).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(get: { a.enabled }, set: { var b = a; b.enabled = $0; r.upsertAlert(b) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
                                Button { r.removeAlert(a.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help("Delete alert").accessibilityLabel("Delete alert")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
        .sheet(isPresented: $addingNet) { AddNetRuleSheet() }
        .sheet(isPresented: $addingAlert) { AddAlertSheet() }
    }

    func addDomain() {
        var d = newDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let u = URL(string: d), let h = u.host { d = h }
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard d.contains("."), !d.contains(" ") else { app.flash(String(localized: "Enter a valid domain (e.g. example.com)"), ok: false); return }
        app.rules.blockDomain(d)
        app.log(.rule, String(localized: "\(d) blocked"), actor: "You")
        newDomain = ""
    }
}

struct EnforcementCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let h = app.helper
        Card(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: h.isConnected ? "checkmark.shield.fill" : "exclamationmark.shield.fill").font(.title2).foregroundStyle(h.isConnected ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    if h.isConnected {
                        Text("Rules are active and being applied").font(.callout.weight(.semibold))
                        Text("\(h.blockedFlows) connections are blocked and \(h.limitedFlows) limited right now. Rules stay in effect even after the Mac restarts.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("The helper service is needed to apply rules").font(.callout.weight(.semibold))
                        Text("Internet blocking and speed limits use macOS's firewall (pf); that needs administrator permission once.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let e = h.enforcementError { Text(e).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                if !h.isConnected {
                    Button("Install Helper Service") { Task { _ = await h.install() } }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct NetRuleRow: View {
    private var app: AppModel { AppModel.shared }
    var rule: NetPolicyRule
    var body: some View {
        let r = rule
        HStack(spacing: 10) {
            AppIconView(path: r.matchPaths.first.flatMap { ProcKit.outermostAppBundle(of: $0) ?? $0 }, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.appName).font(.callout.weight(.semibold))
                    if r.action == .block { Pill(text: String(localized: "Internet off"), color: .red, symbol: "nosign") }
                    else { Pill(text: String(localized: "Limited · ↓\(LimitText.kbps(r.downKbps)) ↑\(LimitText.kbps(r.upKbps))"), color: .yellow, symbol: "speedometer") }
                }
                Text([r.scopeLabel, r.scopeLabel == nil ? ((r.hostSuffixes ?? []) + (r.remoteAddrs ?? [])).nilIfEmpty.map { String(localized: "Only: ") + $0.joined(separator: ", ") } : nil, String(localized: "Added \(TR.ago(r.createdAt))")].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { r.enabled }, set: { app.rules.setEnabled(r.id, $0) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
            Button {
                app.rules.remove(ruleID: r.id)
                app.log(.rule, String(localized: "\(r.appName) rule removed"), actor: "You")
            } label: { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(.secondary)
            .help("Remove rule").accessibilityLabel("Remove rule")
        }
        .opacity(r.enabled ? 1 : 0.55)
    }
}

struct AddNetRuleSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var appKey = ""
    @ViewState private var block = true
    @ViewState private var down: Double = 1000
    @ViewState private var up: Double = 500

    var body: some View {
        let apps = app.network.apps.filter { !$0.isVPNCarrier }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        VStack(alignment: .leading, spacing: 16) {
            Text("Add app rule").font(.title3.weight(.semibold))
            Picker("App", selection: $appKey) {
                Text("Choose…").tag("")
                ForEach(apps) { a in Text(a.name).tag(a.id) }
            }
            Picker("What should happen?", selection: $block) {
                Text("Cut the internet completely").tag(true)
                Text("Limit its speed").tag(false)
            }
            .pickerStyle(.radioGroup)
            if !block {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("Download at most"); Spacer(); Text(Fmt.rate(down * 125)).monospacedDigit() }
                    Slider(value: $down, in: 64...100_000, step: 64)
                    HStack { Text("Upload at most"); Spacer(); Text(Fmt.rate(up * 125)).monospacedDigit() }
                    Slider(value: $up, in: 64...50_000, step: 64)
                }
                .font(.callout)
            }
            if !app.helper.isConnected { HelperRequiredNote(feature: String(localized: "Applying rules")) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard let a = app.network.app(appKey) else { return }
                    let paths = a.path.map { [$0] } ?? []
                    if block { app.blockApp(key: a.id, name: a.name, paths: paths) }
                    else { app.limitApp(key: a.id, name: a.name, paths: paths, downKbps: Int(down), upKbps: Int(up)) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(appKey.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct AddAlertSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind: AlertRule.Kind = .appDataPerDay
    @ViewState private var appKey = ""
    @ViewState private var threshold: Double = 1000

    var body: some View {
        let netApps = app.network.apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groups = app.processes.groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        VStack(alignment: .leading, spacing: 16) {
            Text("Add alert").font(.title3.weight(.semibold))
            Picker("When?", selection: $kind) {
                ForEach(AlertRule.Kind.allCases, id: \.self) { k in Text(k.title).tag(k) }
            }
            if kind == .appDataPerDay || kind == .appCPU || kind == .appMemory {
                Picker("App", selection: $appKey) {
                    Text("Any app").tag("")
                    if kind == .appDataPerDay { ForEach(netApps) { a in Text(a.name).tag(a.id) } }
                    else { ForEach(groups) { g in Text(g.name).tag(g.id) } }
                }
            }
            if kind.needsThreshold {
                HStack {
                    Text("Threshold")
                    TextField("", value: $threshold, format: .number).textFieldStyle(.roundedBorder).frame(width: 110)
                    Text(kind.unit)
                }
                if kind == .appCPU {
                    Text("100 % = every core of this Mac busy, the same scale as the CPU figures in Performance.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    let name = kind == .appDataPerDay ? app.network.app(appKey)?.name : app.processes.group(appKey)?.name
                    app.rules.upsertAlert(AlertRule(kind: kind, appKey: appKey.isEmpty ? nil : appKey, appName: appKey.isEmpty ? nil : name, threshold: threshold, cpuWholeMac: kind == .appCPU ? true : nil))
                    app.log(.rule, String(localized: "Alert added"), detail: kind.title, actor: "You")
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onChange(of: kind) { _, k in
            switch k {
            case .appDataPerDay: threshold = 1000
            case .appCPU: threshold = 25
            case .appMemory: threshold = 2000
            case .diskFree: threshold = 15
            default: break
            }
            appKey = ""
        }
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var kind: ActivityEvent.Kind?
    @ViewState private var actor = 0
    @ViewState private var search = ""
    @ViewState private var confirmClear = false

    var body: some View {
        // Stored newest first (ActivityLog inserts at 0): keep that order, the latest event on top.
        let events = app.activity.events.filter { e in
            (kind == nil || e.kind == kind)
            && (actor == 0 || (actor == 1 && (e.actor == "You" || e.actor == "Siz")) || (actor == 2 && ["Lighthouse", LegacyCleanup.oldName].contains(e.actor ?? "Lighthouse")) || (actor == 3 && e.actor != nil && !["You", "Siz", "Lighthouse", "Watchtower"].contains(e.actor!)))
            && (search.isEmpty || e.title.localizedCaseInsensitiveContains(search) || (e.detail ?? "").localizedCaseInsensitiveContains(search))
        }
        let days = Dictionary(grouping: events) { Calendar.current.startOfDay(for: $0.time) }.sorted { $0.key > $1.key }
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Activity"), subtitle: String(localized: "Everything Lighthouse saw and everything done: what, when, who did it"), symbol: "clock.arrow.circlepath", tint: .gray) {
                Button("Clear History") { confirmClear = true }.disabled(app.activity.events.isEmpty)
            }
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        KindChip(title: String(localized: "All"), symbol: "square.grid.2x2", color: .secondary, on: kind == nil) { kind = nil }
                        ForEach(ActivityEvent.Kind.allCases, id: \.self) { k in
                            KindChip(title: k.title, symbol: k.symbol, color: k.color, on: kind == k) { kind = kind == k ? nil : k }
                        }
                    }
                }
                SegPicker($actor, [(0, String(localized: "Everyone")), (1, String(localized: "You")), (2, "Lighthouse"), (3, String(localized: "AI"))])
                    .frame(width: 330)
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            if events.isEmpty {
                EmptyStateView(symbol: "clock", title: String(localized: "No entries"), message: String(localized: "New apps, changes, alerts and actions you take build up here as a timeline."))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                    ForEach(days, id: \.key) { day, list in
                        Section {
                            VStack(spacing: 0) {
                                ForEach(list) { e in ActivityRow(event: e) }
                            }
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
                        } header: {
                            Text(dayTitle(day)).font(.callout.weight(.semibold)).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).background(.background.opacity(0.9))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
        .confirmationDialog("Delete the whole activity history?", isPresented: $confirmClear) {
            Button("Delete History", role: .destructive) { app.activity.clear() }
        }
    }

    func dayTitle(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(d) { return String(localized: "Yesterday") }
        return TR.day(d)
    }
}

struct KindChip: View {
    var title: String
    var symbol: String
    var color: Color
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.caption.weight(on ? .semibold : .regular))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(on ? color.opacity(0.25) : Color.white.opacity(0.05)))
                .foregroundStyle(on ? Color.primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

struct ActivityRow: View {
    var event: ActivityEvent
    var body: some View {
        let e = event
        HStack(alignment: .top, spacing: 12) {
            Text(TR.time(e.time)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 52, alignment: .leading)
            ZStack {
                Circle().fill(e.kind.color.opacity(0.18)).frame(width: 26, height: 26)
                Image(systemName: e.kind.symbol).font(.caption).foregroundStyle(e.kind.color)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(e.title).font(.callout.weight(e.severity >= 2 ? .semibold : .regular))
                    if e.severity >= 2 { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(e.severity >= 3 ? .red : .orange) }
                }
                if let d = e.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            if let a = e.actor.map({ $0 == LegacyCleanup.oldName ? "Lighthouse" : $0 }) { Pill(text: a == "You" ? String(localized: "You") : a, color: a == "You" || a == "Siz" ? .blue : (a == "Lighthouse" ? .secondary : .pink), symbol: a == "You" || a == "Siz" ? "person.fill" : (a == "Lighthouse" ? "binoculars.fill" : "sparkles")) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().opacity(0.3).padding(.leading, 76) }
    }
}
