import SwiftUI

struct SecurityView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let s = app.security
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Security"), subtitle: String(localized: "Malware signs, startup items, permissions and system protections"), symbol: "shield.lefthalf.filled", tint: .red) {
                HStack(spacing: 10) {
                    if s.scanning { ProgressView().controlSize(.small) }
                    if let d = s.lastScan { Text("Last scan \(TR.ago(d))").font(.caption).foregroundStyle(.secondary) }
                    Button { s.refresh() } label: { Label("Scan Again", systemImage: "arrow.clockwise") }.disabled(s.scanning)
                }
            }
            TabStrip(items: SecurityTab.allCases, selection: $app.securityTab, title: \.title, badge: { tab in
                switch tab {
                case .startup: return s.launchItems.filter { $0.riskLevel >= 1 && !$0.disabled }.count
                case .extensions: return s.browserExtensions.filter { $0.riskLevel >= 2 }.count
                case .processes: return s.suspiciousProcesses.filter { $0.level >= 2 }.count
                default: return nil
                }
            })
            Group {
                switch app.securityTab {
                case .overview: SecurityOverviewTab()
                case .startup: StartupItemsTab()
                case .extensions: ExtensionsTab()
                case .privacy: PrivacyTab()
                case .network: NetworkSecurityTab()
                case .processes: ProcessAuditTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }
}

// MARK: - Overview

struct SecurityOverviewTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    HStack(spacing: 20) {
                        RingGauge(value: Double(s.score) / 100, tint: s.score >= 80 ? .green : (s.score >= 60 ? .orange : .red), lineWidth: 9, label: "\(s.score)", caption: String(localized: "security"))
                            .frame(width: 110, height: 110)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verdict(s.score)).font(.title3.weight(.semibold))
                            Text("The score is based on whether macOS protections are on, unsigned/suspicious startup items, powerful browser extensions and unsigned running processes.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 14) {
                                CountChip(n: s.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count, label: String(localized: "suspicious startup items"), color: .red)
                                CountChip(n: s.suspiciousProcesses.filter { $0.level >= 2 }.count, label: String(localized: "suspicious processes"), color: .red)
                                CountChip(n: s.browserExtensions.filter { $0.riskLevel >= 2 }.count, label: String(localized: "broad-access extensions"), color: .orange)
                            }
                        }
                        Spacer()
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(s.posture) { c in
                        Card(padding: 12) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: c.status.symbol).foregroundStyle(c.status.color).font(.title3)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(c.title).font(.callout.weight(.semibold))
                                        Spacer()
                                        Text(c.value).font(.caption.weight(.semibold)).foregroundStyle(c.status.color)
                                    }
                                    Text(c.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    if let a = c.settingsAnchor, c.status.rawValue >= 2 {
                                        Button("Open Settings") { PermissionCenter.openSettings(a) }.controlSize(.small).padding(.top, 2)
                                    }
                                }
                            }
                        }
                    }
                }
                if let p = s.profilesSummary, !p.isEmpty {
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "person.badge.key.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Configuration profiles").font(.callout.weight(.semibold))
                                Text(p).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                AIExplainButton(kind: String(localized: "security state"), subject: String(localized: "The Mac's security state"), facts: {
                    var f: [String: String] = ["puan": "\(s.score)/100"]
                    for c in s.posture { f[c.title] = c.value }
                    f[String(localized: "suspicious startup items")] = s.launchItems.filter { $0.riskLevel >= 1 && !$0.disabled }.prefix(10).map { "\($0.displayName) (\($0.reasons.joined(separator: "; ")))" }.joined(separator: " | ")
                    f[String(localized: "suspicious processes")] = s.suspiciousProcesses.prefix(10).map { "\($0.name): \($0.reason)" }.joined(separator: " | ")
                    f[String(localized: "broad-access extensions")] = s.browserExtensions.filter { $0.riskLevel >= 1 }.prefix(10).map { "\($0.name) (\($0.browser))" }.joined(separator: ", ")
                    return f
                })
            }
        }
    }

    func verdict(_ score: Int) -> String {
        if score >= 85 { return String(localized: "Your Mac is well protected") }
        if score >= 65 { return String(localized: "A few things need your attention") }
        return String(localized: "There are important security issues")
    }
}

struct CountChip: View {
    var n: Int
    var label: String
    var color: Color
    var body: some View {
        HStack(spacing: 4) {
            Text("\(n)").font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(n > 0 ? color : .secondary)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Startup items

struct StartupItemsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var filter = 0
    @ViewState private var search = ""
    @ViewState private var confirm: LaunchItem?
    @ViewState private var working: String?

    var body: some View {
        let s = app.security
        let items = s.launchItems.filter { i in
            (filter == 0 || (filter == 1 && i.riskLevel >= 1) || (filter == 2 && i.signing?.kind != .apple))
            && (search.isEmpty || i.displayName.localizedCaseInsensitiveContains(search) || i.label.localizedCaseInsensitiveContains(search))
        }.sorted { ($0.riskScore, $0.displayName) > ($1.riskScore, $1.displayName) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("These are programs that run on their own when the Mac starts or you log in. Malware mostly settles here to stay. An item you disable is moved to a safe place; you can restore it at any time.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    SegPicker($filter, [(0, String(localized: "All")), (1, String(localized: "Worth a look")), (2, String(localized: "Non-Apple"))])
                        .frame(width: 380)
                    TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
                    Spacer()
                    Button("Login Items Settings") { PermissionCenter.openSettings("login") }
                }
                ForEach(items) { item in
                    LaunchItemRow(item: item, working: working == item.id, disable: { confirm = item })
                }
                if !s.quarantined.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "Ones you disabled"), symbol: "archivebox.fill", tint: .secondary, subtitle: String(localized: "Can be restored"))
                            ForEach(s.quarantined) { q in
                                HStack {
                                    Text(q.label).font(.callout)
                                    Text(TR.ago(q.date)).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Restore") {
                                        Task { if let e = await s.restore(q, helper: app.helper) { app.flash(e, ok: false) } else { app.flash(String(localized: "\(q.label) restored")) } }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Disable \(confirm?.displayName ?? "")?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Disable") {
                guard let item = confirm else { return }
                working = item.id
                Task {
                    if let e = await s.disable(item, helper: app.helper) { app.flash(e, ok: false) } else { app.flash(String(localized: "\(item.displayName) will no longer run at startup")) }
                    working = nil
                }
            }
        } message: { Text("The item is stopped and its file is moved to Lighthouse's quarantine folder. If it's part of an app, some of that app's features may stop working.") }
    }
}

struct LaunchItemRow: View {
    private var app: AppModel { AppModel.shared }
    var item: LaunchItem
    var working: Bool
    var disable: () -> Void
    @ViewState private var expanded = false
    var body: some View {
        let i = item
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    AppIconView(path: i.executable.flatMap { ProcKit.outermostAppBundle(of: $0) } ?? i.executable, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(i.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                            if i.isRunning { Pill(text: String(localized: "Running"), color: .green) }
                            if i.disabled { Pill(text: String(localized: "Disabled"), color: .secondary) }
                            if !i.exists { Pill(text: String(localized: "Program deleted"), color: .orange) }
                        }
                        Text("\(scopeTitle(i.scope)) · \(i.label)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    SignatureBadge(info: i.signing)
                    Pill(text: i.riskTitle, color: i.riskColor)
                    if working { ProgressView().controlSize(.small) }
                    else if !i.disabled && i.scope != .loginItem {
                        Button("Disable") { disable() }.controlSize(.small).disabled(i.scope == .daemon && !app.helper.isConnected)
                            .help(i.scope == .daemon && !app.helper.isConnected ? String(localized: "The helper service is needed for system services") : "")
                    }
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: { Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 0 : -90)) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if !i.reasons.isEmpty {
                    Text(i.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(i.riskLevel >= 1 ? i.riskColor : .secondary).fixedSize(horizontal: false, vertical: true)
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        if let e = i.executable { KV(key: "Program", value: AIPrivacy.path(e), mono: true) }
                        if !i.arguments.isEmpty { KV(key: String(localized: "Arguments"), value: i.arguments.joined(separator: " "), mono: true) }
                        if let p = i.plistPath { KV(key: String(localized: "Definition file"), value: AIPrivacy.path(p), mono: true) }
                        KV(key: String(localized: "When it runs"), value: [i.runAtLoad ? String(localized: "at startup") : nil, i.keepAlive ? String(localized: "always (restarts when it quits)") : nil, i.interval.map { String(localized: "every \(Fmt.duration(Double($0)))") }].compactMap { $0 }.joined(separator: ", ").ifEmpty(String(localized: "on demand")))
                        if let c = i.created { KV(key: String(localized: "Added"), value: TR.date(c)) }
                        HStack {
                            if let p = i.plistPath { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }.controlSize(.small) }
                            Spacer()
                            AIExplainButton(kind: String(localized: "startup item"), subject: i.displayName, facts: {
                                var f: [String: String] = ["etiket": i.label, String(localized: "type"): scopeTitle(i.scope), String(localized: "signature"): i.signing?.label ?? String(localized: "unknown"), String(localized: "risk reasons"): i.reasons.joined(separator: "; ")]
                                if let e = i.executable { f["program"] = AIPrivacy.path(e) }
                                if !i.arguments.isEmpty { f[String(localized: "arguments")] = AIPrivacy.text(i.arguments.prefix(8).joined(separator: " ")) }
                                if let o = i.ownerApp { f[String(localized: "app")] = o }
                                return f
                            }, compact: true)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    func scopeTitle(_ s: LaunchItem.Scope) -> String {
        switch s {
        case .userAgent: return String(localized: "User agent")
        case .globalAgent: return String(localized: "Agent for all users")
        case .daemon: return String(localized: "System service (root)")
        case .loginItem: return String(localized: "Login item")
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

// MARK: - Extensions

struct ExtensionsTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Browser extensions"), symbol: "puzzlepiece.extension.fill", tint: .orange, subtitle: String(localized: "Broad-access extensions can read every page you visit"))
                        if s.browserExtensions.isEmpty { Text("No extensions found.").foregroundStyle(.secondary) }
                        ForEach(s.browserExtensions.sorted { $0.riskLevel > $1.riskLevel }) { e in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "puzzlepiece.fill").foregroundStyle([Color.green, .orange, .red][e.riskLevel]).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(e.name).font(.callout.weight(.medium))
                                        Text("\(e.browser) · \(e.profile) · v\(e.version)").font(.caption2).foregroundStyle(.secondary)
                                        if !e.enabled { Pill(text: String(localized: "Off"), color: .secondary) }
                                    }
                                    if !e.powerful.isEmpty {
                                        Text("Yetkiler: " + e.powerful.joined(separator: ", ")).font(.caption).foregroundStyle(e.riskLevel >= 2 ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: e.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                                AIExplainButton(kind: String(localized: "browser extension"), subject: e.name, facts: { ["ad": e.name, String(localized: "browser"): e.browser, String(localized: "identity"): e.extID, String(localized: "version"): e.version, "yetkiler": e.permissions.prefix(30).joined(separator: ", ")] }, compact: true)
                            }
                            .padding(.vertical, 2)
                        }
                        Text("To remove an extension, use the Extensions page of that browser.").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "System extensions"), symbol: "gearshape.2.fill", tint: .blue, subtitle: String(localized: "Network filters, VPNs, drivers and security software"))
                        if s.systemExtensions.isEmpty { Text("No system extensions installed.").foregroundStyle(.secondary) }
                        ForEach(s.systemExtensions) { x in
                            HStack {
                                Image(systemName: x.enabled ? "checkmark.circle.fill" : "circle").foregroundStyle(x.enabled ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(x.name).font(.callout)
                                    Text("\(x.category) · \(x.bundleID) · Team \(x.teamID)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(x.state).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !s.kernelExtensions.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "Third-party kernel extensions"), symbol: "cpu", tint: .red, subtitle: String(localized: "Old-style drivers; they reach the deepest level of the system"))
                            ForEach(s.kernelExtensions, id: \.self) { k in Text(k).font(.callout.monospaced()) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Privacy (TCC)

struct PrivacyTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var search = ""
    var body: some View {
        let s = app.security
        let entries = s.tcc.filter { search.isEmpty || $0.clientName.localizedCaseInsensitiveContains(search) || $0.serviceTitle.localizedCaseInsensitiveContains(search) }
        let byService = Dictionary(grouping: entries, by: \.serviceTitle).sorted { $0.key < $1.key }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !s.tccAvailable {
                    Card(padding: 12) {
                        HStack {
                            Image(systemName: "lock.shield").foregroundStyle(.orange).font(.title3)
                            Text("Give Lighthouse Full Disk Access to see which apps can access your camera, microphone, screen and files.")
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Allow") { PermissionCenter.openSettings("fda") }
                        }
                    }
                }
                HStack {
                    TextField("Search apps or permissions", text: $search).textFieldStyle(.roundedBorder).frame(width: 260)
                    Spacer()
                    Button("Open Privacy Settings") { PermissionCenter.openSettings("privacy") }
                }
                // Top-aligned: cards of different heights otherwise float in the middle of their row.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(byService, id: \.key) { title, list in
                        Card(padding: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                CardHeader(title: title, symbol: list.first?.symbol ?? "lock", tint: .blue, subtitle: String(localized: "\(list.filter(\.allowed).count) allowed"))
                                ForEach(list.sorted { ($0.allowed ? 0 : 1, $0.clientName) < ($1.allowed ? 0 : 1, $1.clientName) }) { e in
                                    HStack(spacing: 8) {
                                        AppIconView(path: e.clientPath, size: 18)
                                        Text(e.clientName).font(.callout).lineLimit(1)
                                        Spacer()
                                        if let m = e.modified { Text(TR.day(m)).font(.caption2).foregroundStyle(.tertiary) }
                                        Image(systemName: e.allowed ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(e.allowed ? .green : .secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Network security

struct NetworkSecurityTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        let n = app.network
        let open = n.snapshot.listening.filter { ["*", "0.0.0.0", "::", ""].contains($0.localAddr) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "Doors open to the outside"), symbol: "door.left.hand.open", tint: open.isEmpty ? .green : .orange, subtitle: String(localized: "Programs that devices on the same network can reach"))
                            if open.isEmpty { Text("No program accepts connections from outside.").font(.callout).foregroundStyle(.secondary) }
                            ForEach(open) { f in
                                HStack {
                                    Text(f.appName).font(.callout)
                                    if let what = PortNames.name(f.localPort, udp: f.proto.hasPrefix("udp"), appKey: f.appKey) {
                                        Text(what).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(f.proto.uppercased()) \(String(f.localPort))").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "VPN leak check"), symbol: "lock.trianglebadge.exclamationmark", tint: .green)
                            if !n.vpn.active { Text("VPN off.").font(.callout).foregroundStyle(.secondary) }
                            else {
                                let bypass = n.apps.filter { $0.bypassFlows > 0 && !$0.isVPNCarrier }
                                if bypass.isEmpty { Label("All traffic goes through the VPN tunnel.", systemImage: "checkmark.shield.fill").foregroundStyle(.green).font(.callout) }
                                ForEach(bypass) { a in
                                    HStack { Text(a.name).font(.callout); Spacer(); Text("\(a.bypassFlows) connections outside the VPN").font(.caption).foregroundStyle(.orange) }
                                }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Hosts file"), symbol: "doc.text.fill", tint: .purple, subtitle: String(localized: "The system file that redirects domain names (/etc/hosts)"))
                        let custom = s.hosts.filter { !$0.managedByLighthouse }
                        if custom.isEmpty { Text("Unchanged — only standard entries\(s.hosts.contains { $0.managedByLighthouse } ? String(localized: " (and Lighthouse's block list)") : "").").font(.callout).foregroundStyle(.secondary) }
                        ForEach(custom) { h in
                            HStack {
                                Text(h.host).font(.callout.monospaced())
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                                Text(h.ip).font(.callout.monospaced()).foregroundStyle(.secondary)
                                Spacer()
                                if h.suspicious { Pill(text: String(localized: "Suspicious redirect"), color: .red) }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "DNS and proxy"), symbol: "signpost.right.and.left.fill", tint: .blue)
                        ForEach(n.dnsServers, id: \.self) { d in
                            HStack { Text(d).font(.callout.monospaced()); Spacer(); Text(DNSNames.name(d)).font(.caption).foregroundStyle(.secondary) }
                        }
                        if !n.proxies.isEmpty {
                            Label("A system proxy is set: your traffic goes through an intermediary server. Inspect it if you didn't set it up.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Process audit

struct ProcessAuditTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Lighthouse checks every running program's digital signature and location: programs that are unsigned, run from temporary folders, have hidden names or keep running after being deleted from disk are suspicious.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if s.suspiciousProcesses.isEmpty {
                    EmptyStateView(symbol: "checkmark.shield.fill", title: String(localized: "No suspicious processes"), message: String(localized: "All running programs are signed and in usual locations."))
                }
                ForEach(s.suspiciousProcesses.sorted { $0.level > $1.level }) { p in
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: p.level >= 2 ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(p.level >= 2 ? .red : .orange).font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(p.name).font(.callout.weight(.semibold))
                                    Text("PID \(String(p.pid))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    SignatureBadge(info: p.signing)
                                }
                                Text(p.reason).font(.caption).foregroundStyle(.secondary)
                                Text(AIPrivacy.path(p.path)).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 6) {
                                HStack {
                                    Button("Stop") { Task { if let e = await app.signal(pid: p.pid, SIGSTOP) { app.flash(e, ok: false) } else { app.flash(String(localized: "\(p.name) paused")) } } }.controlSize(.small)
                                    Button("End") { Task { if let e = await app.signal(pid: p.pid, SIGKILL) { app.flash(e, ok: false) } else { app.flash(String(localized: "\(p.name) ended")) } } }.controlSize(.small)
                                }
                                AIExplainButton(kind: String(localized: "suspicious processes"), subject: p.name, facts: { ["ad": p.name, String(localized: "location"): AIPrivacy.path(p.path), String(localized: "why suspicious"): p.reason, String(localized: "signature"): p.signing?.label ?? String(localized: "unsigned")] }, compact: true)
                            }
                        }
                    }
                }
            }
        }
    }
}
