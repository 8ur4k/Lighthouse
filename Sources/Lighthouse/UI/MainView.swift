import SwiftUI

struct MainView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var app = app
        @Bindable var updater = app.updater
        WindowRootLayout(minWidth: 1120, minHeight: 720) {
            NavigationSplitView(columnVisibility: $columns) {
                Sidebar()
                    .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 280)
            } detail: {
                DetailRouter()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BackdropView())
            }
            // While a recording plays over the window, its toolbar (the sidebar button) is hidden.
            .toolbar(app.replay.playing == nil && app.playingFile == nil ? .automatic : .hidden, for: .windowToolbar)
            .overlay(alignment: .bottomTrailing) { AgentOverlay().padding(18) }
            .overlay(alignment: .top) { ToastView().padding(.top, 10) }
            .overlay(alignment: .bottom) { DemoCaptionView().padding(.bottom, 22) }
            .overlay { AIGlowOverlay(active: app.agent.glowing) }
            .overlay {
                if let rec = app.replay.playing { ReplayPlayerOverlay(rec: rec).id(rec.id) }
                else if let f = app.playingFile { PlayingFileOverlay(file: f).id(f.id) }
            }
        }
        .sheet(isPresented: $app.showOnboarding) { OnboardingView() }
        .sheet(item: $updater.justUpdated) { rel in WhatsNewView(release: rel) }
        // On its own view: two sheets on the same view get in each other's way.
        .background { ModulesUpdatedHost() }
        .onChange(of: app.ai.isAvailable) { _, on in if !on && app.section == .assistant { app.section = .overview } }
    }
}

/// The window's root. SwiftUI asks it for the window's minimum size after every update; through
/// `.frame(minWidth:minHeight:)` that laid out the whole dashboard a second time on each update. This reports the
/// minimum straight away and lays the content out once, at the window's size.
struct WindowRootLayout: Layout {
    var minWidth: CGFloat
    var minHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        func side(_ p: CGFloat?, _ least: CGFloat) -> CGFloat {
            guard let p, p.isFinite else { return least }
            return max(least, p)
        }
        return CGSize(width: side(proposal.width, minWidth), height: side(proposal.height, minHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for s in subviews { s.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Very subtle tinted backdrop so every screen feels like part of one instrument.
struct BackdropView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [app.section.tint.opacity(0.10), .clear], center: .topTrailing, startRadius: 10, endRadius: 700)
                .animation(.smooth(duration: 0.8), value: app.section)
        }
        .ignoresSafeArea()
    }
}

struct Sidebar: View {
    private var app: AppModel { AppModel.shared }
    /// Where "Back to menu" goes back to from the assistant.
    @ViewState private var previous: AppSection = .overview
    /// The list continues below what is visible: its bottom fades out and a soft shadow falls on the status line.
    @ViewState private var moreBelow = false

    var body: some View {
        let inChat = app.section == .assistant && app.ai.isAvailable
        // Slides like a navigation push: the chat history comes in from the right, the menu back from the left.
        // Header, list and status are stacked, not insets: under an inset the list scrolled beneath the text and
        // faded out there (scroll edge effect), so titles showed through. Now the list ends where they begin.
        VStack(spacing: 0) {
            SidebarBrand()
            ZStack {
                if inChat {
                    chatList.transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    menuList.transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .scrollEdgeEffectHidden(true, for: .vertical)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40)
                }
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 12)
                    .opacity(moreBelow ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.2), value: moreBelow)
            .clipped()
            .animation(.smooth(duration: 0.35), value: inChat)
            SidebarStatus()
        }
        .onChange(of: app.section) { old, new in
            if new == .assistant && old != .assistant { previous = old }
        }
    }

    /// The assistant owns the whole sidebar: back to the menu, new chat, every saved conversation.
    private var chatList: some View {
        List {
            Button {
                app.section = previous == .assistant ? .overview : previous
            } label: {
                SidebarIconRow(symbol: "chevron.left", color: .secondary, title: String(localized: "Back to menu"))
            }
            .buttonStyle(.plain)
            .padding(.vertical, 3).padding(.horizontal, 6)
            Section("Chats") { ConversationList() }
        }
        .listStyle(.sidebar)
        .onScrollGeometryChange(for: Bool.self, of: Sidebar.continues) { _, v in moreBelow = v }
    }

    private var menuList: some View {
        // Tags are strings: a section's name, or "module:<id>" for a script module.
        let selection = Binding<String?>(
            get: { app.section == .custom ? "module:" + (app.userModuleID ?? "") : app.section.rawValue },
            set: { v in
                guard let v else { return }
                if v.hasPrefix("module:") { app.userModuleID = String(v.dropFirst(7)); app.section = .custom }
                else if let s = AppSection(rawValue: v) { app.section = s }
            })
        return List(selection: selection) {
            // The app itself: no title, always there.
            Section {
                row(.overview, badge: app.insights.filter { $0.severity >= .warning }.count)
                row(.selfControl, badge: app.selfControl.alarm ? 1 : 0)
                if app.ai.isAvailable {
                    row(.assistant, badge: app.agent.assistantApprovals.count)
                }
            }
            Section("Modules") {
                ForEach(app.registry.installedOrdered) { m in
                    row(m.section, badge: badge(m))
                }
                ForEach(app.userModules.modules) { m in
                    userRow(m)
                }
                AddModuleRow()
            }
        }
        .listStyle(.sidebar)
        .onScrollGeometryChange(for: Bool.self, of: Sidebar.continues) { _, v in moreBelow = v }
    }

    private func userRow(_ m: UserModule) -> some View {
        HStack(spacing: 6) {
            Label {
                Text(m.name).lineLimit(1)
            } icon: {
                Image(systemName: m.symbol).foregroundStyle(m.manifest?.tint ?? .wtAccent)
            }
            Spacer(minLength: 4)
            if m.isDev { Image(systemName: "hammer.fill").font(.system(size: 9)).foregroundStyle(.orange).help("Development folder") }
            if case .failed = m.status {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
            }
        }
        .tag("module:" + m.id)
    }

    private func badge(_ m: LHModule) -> Int {
        switch m {
        case .security: return app.security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count + app.security.posture.filter { $0.status == .bad }.count
        case .installs: return app.installs.isRecording ? 1 : 0
        case .lab: return app.lab.labRunning ? 1 : 0
        case .dpi: return app.dpi.status.safeMode || app.dpi.state == .outdated ? 1 : 0
        case .replay: return app.replay.needsAttention ? 1 : 0
        default: return 0
        }
    }

    /// More than a couple of points of the list are below the visible part.
    nonisolated static func continues(_ g: ScrollGeometry) -> Bool {
        g.contentSize.height - (g.contentOffset.y + g.containerSize.height) > 2
    }

    private func row(_ s: AppSection, badge: Int = 0) -> some View {
        let m = app.modules.module(for: s)
        let needs = app.attention(for: s)
        return HStack(spacing: 6) {
            Label {
                Text(s.title)
            } icon: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            }
            Spacer(minLength: 4)
            if !needs.isEmpty {
                SidebarAttentionMark(items: needs)
            }
            if let m {
                SidebarUpdateMark(module: m, busy: app.modules.running && app.modules.current == m, required: app.modules.isRequired(m))
            }
        }
        .badge(m == nil && needs.isEmpty ? badge : 0)
        .tag(s.rawValue)
    }
}

/// The sidebar's header: the app icon on a soft tile, a wordmark and a quiet spaced subtitle, the version on the
/// right and a hairline under it (replaces the plain icon + headline, which looked unfinished).
struct SidebarBrand: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 30, height: 30)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lighthouse")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1).fixedSize()
                        .tracking(-0.2)
                    Text("CONTROL TOWER")
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    SidebarModulesButton()
                    SidebarSettingsButton()
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
            SidebarHairline()
        }
    }
}

/// A thin line that fades out toward both ends; separates the header and the status from the list.
struct SidebarHairline: View {
    var body: some View {
        LinearGradient(colors: [.clear, Color.primary.opacity(0.12), Color.primary.opacity(0.12), .clear],
                       startPoint: .leading, endPoint: .trailing)
            .frame(height: 1)
            .padding(.horizontal, 12)
    }
}

/// "New Chat" and the saved conversations, newest first (like ChatGPT / Claude).
struct ConversationList: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmClear = false

    var body: some View {
        let a = app.assistant
        let onAssistant = app.section == .assistant
        let waiting = app.agent.assistantApprovals.count
        Button {
            a.newChat()
            app.section = .assistant
        } label: {
            SidebarIconRow(symbol: "square.and.pencil", color: .pink, title: String(localized: "New Chat"))
        }
        .buttonStyle(.plain)
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(onAssistant && a.currentID == nil ? Color.primary.opacity(0.10) : .clear))
        ForEach(a.conversations) { c in
            ConversationRow(conversation: c,
                            selected: onAssistant && a.currentID == c.id,
                            busy: a.runningID == c.id,
                            waiting: a.runningID == c.id && waiting > 0)
        }
        if a.conversations.count > 1 {
            Button("Clear all") { confirmClear = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.tertiary)
                .padding(.horizontal, 6).padding(.top, 2)
                .confirmationDialog("Delete all chats?", isPresented: $confirmClear) {
                    Button("Delete \(String(a.conversations.count)) chats", role: .destructive) { a.deleteAll() }
                } message: { Text("This can't be undone.") }
        }
    }
}

/// Icon + title, the icon centred on the text in a fixed box (a Label put "square.and.pencil" on the baseline,
/// visibly too high).
struct SidebarIconRow: View {
    var symbol: String
    var color: Color
    var title: String
    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18, height: 18, alignment: .center)
            Text(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct ConversationRow: View {
    private var app: AppModel { AppModel.shared }
    var conversation: Conversation
    var selected: Bool
    var busy: Bool
    var waiting: Bool
    @ViewState private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                app.assistant.open(conversation.id)
                app.section = .assistant
            } label: {
                Text(conversation.title).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(selected ? Color.primary : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if waiting {
                Circle().fill(Color.orange).frame(width: 7, height: 7).help("Waiting for your approval")
            } else if busy {
                ProgressView().controlSize(.mini)
            }
            if hover {
                Button { withAnimation(.snappy) { app.assistant.delete(conversation.id) } } label: { Image(systemName: "xmark").font(.caption2.weight(.semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete chat")
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.10) : hover ? Color.primary.opacity(0.04) : .clear))
        .onHover { hover = $0 }
        .contextMenu {
            Button("Delete chat", role: .destructive) { app.assistant.delete(conversation.id) }
        }
    }
}

struct SidebarStatus: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rel = app.updater.available, !app.updater.isDismissed || app.modules.appUpdateBusy {
                let busy = app.modules.appUpdateBusy
                UpdateStripCard(
                    tint: .green,
                    icon: "arrow.down.circle.fill",
                    title: rel.isTest ? String(localized: "Test build ready: \(String(rel.build))") : String(localized: "Update ready: \(rel.version)"),
                    subtitle: app.modules.anyBusy ? String(localized: "Can be installed once the modules are updated") : updateStateText,
                    busy: busy,
                    help: rel.shownNotes.joined(separator: "\n"),
                    notes: .init(title: rel.isTest ? String(localized: "Test build \(String(rel.build))") : "Lighthouse \(rel.version)",
                                 items: rel.shownNotes, link: rel.pageURL),
                    updateTitle: String(localized: "Update"),
                    updateDisabled: app.modules.anyBusy,
                    onNotNow: { app.updater.dismiss() },
                    onUpdate: { app.updater.install() })
            }
            ModuleUpdateStrip()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if app.isInstalled(.network) {
                        RateLabel(down: app.network.snapshot.appsInRate, up: app.network.snapshot.appsOutRate, compact: true)
                    }
                    Text("CPU \(TR.percent(app.system.snapshot.cpuTotal)) · Memory \(Fmt.memory(app.system.snapshot.memory.used))")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            // The status line gets the full width; the badges sit on their own row (next to it the text was cut to
            // "Helper serv…").
            // Only while a module uses the helper (or it still runs).
            if !app.modulesUsing(.helper).isEmpty || app.helper.isConnected {
            HStack(spacing: 6) {
                Circle().fill(helperColor).frame(width: 7, height: 7)
                Text(app.helper.isConnected ? String(localized: "Helper service active") : String(localized: "Helper service: \(app.helper.status.title)"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .help(app.helper.isConnected ? String(localized: "Helper service active") : String(localized: "Helper service: \(app.helper.status.title)"))
                Spacer(minLength: 0)
            }
            }
            let rec = app.isInstalled(.replay) && app.replay.isRecording
            let dpiOn = app.isInstalled(.dpi) && app.dpi.isActive
            let vpn = app.isInstalled(.network) && app.network.vpn.active
            if rec || dpiOn || vpn {
                HStack(spacing: 6) {
                    if rec { Pill(text: "REC", color: .red, symbol: "record.circle.fill") }
                    if dpiOn { Pill(text: "DPI", color: .mint, symbol: "globe.europe.africa.fill") }
                    if vpn { Pill(text: "VPN", color: .green, symbol: "lock.fill") }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        // Same colour as the sidebar: it sits under the list (not over it), so nothing shows through.
        .overlay(alignment: .top) { SidebarHairline() }
    }

    var helperColor: Color {
        switch app.helper.status {
        case .connected: return .green
        case .connecting, .installing: return .yellow
        default: return .orange
        }
    }

    var updateStateText: String {
        switch app.updater.state {
        case .downloading: return String(localized: "Downloading…")
        case .verifying: return String(localized: "Verifying…")
        case .installing: return String(localized: "Installing, will restart…")
        case .failed(let m): return m
        case .available: return String(localized: "Restarts Lighthouse to install")
        default: return String(localized: "Update and restart")
        }
    }
}

struct DetailRouter: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        // The ZStack stays while the screen inside is replaced, so it can run the transition.
        VStack(spacing: 0) {
        if app.isAvailable(app.section) {
            SectionAttentionStrip(section: app.section)
            SectionModuleStrip(section: app.section)
        }
        ZStack {
            screen
                .id(app.section)
                // New screen fades in rising a few points, the old one fades out, whoever changed the section.
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
        }
        .animation(.smooth(duration: 0.28), value: app.section)
        }
    }

    @ViewBuilder private var screen: some View {
        if app.section == .custom {
            if let m = app.userModules.module(app.userModuleID) {
                UserModuleView(module: m).id(m.id + "-" + String(m.reloads))
            } else {
                ContentUnavailableView("The module was removed", systemImage: "puzzlepiece.extension")
            }
        } else if let m = LHModule(section: app.section), !app.isInstalled(m) {
            ModuleMissingView(module: m)
        } else {
            sectionScreen
        }
    }

    @ViewBuilder private var sectionScreen: some View {
        Group {
            switch app.section {
            case .overview: OverviewView()
            case .network: NetworkView()
            case .performance: PerformanceView()
            case .storage: StorageView()
            case .devices: DevicesView()
            case .sound: SoundView()
            case .installs: InstallsView()
            case .lab: LabView()
            case .security: SecurityView()
            case .rules: RulesView()
            case .activity: ActivityView()
            case .dpi: DPIView()
            case .replay: ReplayView()
            case .selfControl: SelfControlView()
            case .assistant: AssistantView()
            case .custom: EmptyView()
            }
        }
    }
}

struct ToastView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        if let t = app.toast {
            HStack(spacing: 8) {
                Image(systemName: t.symbol).foregroundStyle(t.color)
                Text(t.text).font(.callout.weight(.medium))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(t.id)
        }
    }
}

struct WhatsNewView: View {
    @Environment(\.dismiss) private var dismiss
    var release: UpdateManager.Release
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading) {
                    Text("Lighthouse \(release.version)").font(.title2.weight(.bold))
                    Text("Update complete").foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("What's New").font(.headline)
            ForEach(release.shownNotes, id: \.self) { n in
                Label(n, systemImage: "sparkle").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                OpenChangesButton(url: release.pageURL)
                Spacer()
                Button("Great") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// The orange "update" mark at the end of a sidebar row: shows that a module behind the section has an update and what
/// it brings. Display only: the yellow strip at the bottom left installs (all modules at once).
struct SidebarUpdateMark: View {
    var module: ModuleUpdates.Module
    var busy: Bool
    var required: Bool
    var body: some View {
        Group {
            if busy {
                ProgressView().controlSize(.small).frame(width: 20, height: 20)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.orange.opacity(0.9)))
                    .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
            }
        }
        .help(helpText)
        .allowsHitTesting(true)
    }

    private var helpText: String {
        if busy { return String(localized: "Updating \(module.title)…") }
        let shared = module.sections.count > 1
            ? String(localized: "This section uses the \(module.title.lowercased()) it shares with \(module.sections.map(\.title).joined(separator: ", ")).\n")
            : ""
        return String(localized: "There is \(required ? String(localized: "a required") : String(localized: "a new")) update for \(module.title).\n\(shared)What's new: \(module.notes)\nYou can install it from the strip at the top of the section.")
    }
}

/// The "!" at the end of a sidebar row: the section needs something from the user (a permission, the helper…).
/// Red when the feature is stopped until then, orange when only part of it is missing. Display only: the strip at the
/// top of the section says what and has the buttons.
struct SidebarAttentionMark: View {
    var items: [AttentionItem]
    var body: some View {
        let stopped = items.contains { $0.level == .stopped }
        Image(systemName: "exclamationmark")
            .font(.system(size: 11, weight: .black))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(stopped ? Color.red : Color.orange))
            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
            .help(items.map(\.title).joined(separator: "\n"))
    }
}

/// What a section needs from the user, at the very top of the section, before anything else: what is missing, what
/// it stops, and the buttons that fix it.
struct SectionAttentionStrip: View {
    var section: AppSection
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let items = app.attention(for: section)
        if !items.isEmpty {
            VStack(spacing: 8) {
                ForEach(items) { AttentionBanner(item: $0) }
            }
            .padding(.horizontal, 20).padding(.top, 12)
        }
    }
}

private struct AttentionBanner: View {
    var item: AttentionItem
    var body: some View {
        let stopped = item.level == .stopped
        let tint: Color = stopped ? .red : .orange
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(tint.opacity(0.22)).frame(width: 40, height: 40)
                Image(systemName: item.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(stopped ? String(localized: "STOPPED") : String(localized: "LIMITED"))
                        .font(.system(size: 9.5, weight: .heavy)).tracking(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(tint))
                    Text(item.title).font(.headline)
                }
                Text(item.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !item.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(item.actions.enumerated()), id: \.offset) { _, a in
                            if a.prominent {
                                Button(a.title) { a.run() }.buttonStyle(.borderedProminent).tint(tint)
                            } else {
                                Button(a.title) { a.run() }
                            }
                        }
                    }
                    .controlSize(.regular)
                    .padding(.top, 3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(stopped ? 0.14 : 0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(stopped ? 0.55 : 0.35), lineWidth: stopped ? 1.5 : 1))
    }
}

/// Yellow strip under the app update: one or more modules (services behind sections) have an update. One click
/// installs all of them (one Mac password for the root services).
struct ModuleUpdateStrip: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let mu = app.modules
        let list = mu.running ? mu.pending : mu.visiblePending
        if mu.running || !list.isEmpty {
            UpdateStripCard(
                tint: .yellow,
                icon: "shippingbox.and.arrow.backward.fill",
                title: title(list),
                subtitle: subtitle(list),
                busy: mu.running,
                help: helpText(list),
                notes: list.isEmpty ? nil : .init(title: String(localized: "Module updates"),
                                                  items: list.map { "\($0.title): \($0.notes)" }, link: app.updater.currentPageURL),
                updateTitle: String(localized: "Update"),
                updateDisabled: mu.anyBusy || list.isEmpty || mu.appUpdateBusy,
                onNotNow: { mu.dismiss() },
                onUpdate: { mu.installAll() })
        }
    }

    private func title(_ list: [ModuleUpdates.Module]) -> String {
        let mu = app.modules
        if mu.running { return String(localized: "Updating modules…") }
        if list.isEmpty { return String(localized: "Module update could not be completed") }
        return list.count == 1 ? String(localized: "Module update: \(list[0].title)") : String(localized: "Module update: \(String(list.count)) modules")
    }

    private func subtitle(_ list: [ModuleUpdates.Module]) -> String {
        let mu = app.modules
        if mu.running { return mu.current.map { String(localized: "Installing \($0.title)") } ?? String(localized: "Preparing") }
        if list.isEmpty { return mu.lastError ?? "" }
        if mu.appUpdateBusy { return String(localized: "Can be installed once the app update is done") }
        if mu.anyBusy { return String(localized: "A service is being installed right now; can be installed when it's done") }
        if let err = mu.lastError { return String(localized: "Last try: \(err)") }
        return mu.needsPassword ? String(localized: "Your Mac password is asked once.") : (list.count == 1 ? list[0].notes : String(localized: "Installed together."))
    }

    private func helpText(_ list: [ModuleUpdates.Module]) -> String {
        list.map { m in
            "• \(m.title) (\(m.sections.map(\.title).joined(separator: ", "))): \(m.notes)"
        }.joined(separator: "\n")
    }
}

/// An update notice at the bottom of the sidebar: what is ready, and two buttons that share the bottom row,
/// "Not Now" (hides it; the gear next to the version keeps a mark) and "Update". The card itself does nothing on click.
struct UpdateStripCard: View {
    var tint: Color
    var icon: String
    var title: String
    var subtitle: String
    var busy: Bool
    var help: String
    /// What the update brings, behind a "What's new?" link on the card.
    var notes: UpdateNotes? = nil
    var updateTitle: String
    var updateDisabled: Bool
    var onNotNow: () -> Void
    var onUpdate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                if busy {
                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                } else {
                    Image(systemName: icon).foregroundStyle(tint).frame(width: 16, height: 16)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let notes, !busy { WhatsNewLink(notes: notes, tint: tint).padding(.top, 2) }
                }
                Spacer(minLength: 0)
            }
            .help(help)
            if !busy {
                HStack(spacing: 6) {
                    StripButton(title: String(localized: "Not Now"), prominent: false, tint: tint, action: onNotNow)
                        .help("Hide this reminder. You can install it later from Settings (the gear next to the version).")
                    StripButton(title: updateTitle, prominent: true, tint: tint, action: onUpdate)
                        .disabled(updateDisabled)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.22), lineWidth: 1))
    }
}

/// One half of an update card's bottom row.
struct StripButton: View {
    var title: String
    var prominent: Bool
    var tint: Color
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .foregroundStyle(prominent ? Color.black.opacity(0.85) : Color.primary.opacity(0.85))
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(prominent ? tint.opacity(hover ? 1 : 0.85) : Color.primary.opacity(hover ? 0.14 : 0.08))
                )
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
    }
}

/// The gear: opens Settings (the version lives in Settings now). An orange dot on its corner means an update was put
/// off ("Not Now"); then it opens on the Updates tab.
struct SidebarSettingsButton: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let later = (app.updater.isDismissed && app.updater.available != nil) || app.modules.isDismissed
        SidebarHeaderButton(symbol: "gearshape.fill", dot: later) {
            SettingsNav.shared.tab = later ? .updates : .general
            openSettings()
        }
        .help(later ? String(localized: "Lighthouse \(UpdateManager.currentVersion) · Settings · an update is waiting")
                    : String(localized: "Lighthouse \(UpdateManager.currentVersion) · Settings"))
    }
}

/// A puzzle piece with a plus: opens the Modules window, where modules are added and removed.
struct SidebarModulesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        SidebarHeaderButton(symbol: "puzzlepiece.extension.fill", plus: true) { openWindow(id: "modules") }
            .help(String(localized: "Modules: add or remove what Lighthouse does"))
    }
}

/// A small round button in the sidebar's header.
struct SidebarHeaderButton: View {
    var symbol: String
    var plus = false
    var dot = false
    var action: () -> Void
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(hover ? 0.14 : 0.07)))
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .overlay(alignment: .bottomTrailing) {
                    if plus {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 9, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.wtAccent)
                            .background(Circle().fill(Color.black.opacity(0.6)).padding(1))
                            .offset(x: 2, y: 2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle().fill(Color.orange)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
                            .offset(x: 1, y: -1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
    }
}

/// The last row of the modules list: opens the Modules window (the only row when nothing is installed).
struct AddModuleRow: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "modules") } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(Color.wtAccent)
                Text(app.registry.installed.isEmpty ? String(localized: "Add your first module") : String(localized: "Add Module"))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

/// A strip at the top of a section whose module (helper, DPI or Replay service) has an update: what it brings,
/// Update (installs every pending module, one Mac password) and Not Now (moves it under the version, top left).
struct SectionModuleStrip: View {
    var section: AppSection
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let mu = app.modules
        if let m = mu.module(for: section) {
            let busy = mu.running
            HStack(spacing: 10) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "shippingbox.and.arrow.backward.fill").foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(busy ? String(localized: "Updating \(m.title)…")
                         : mu.isRequired(m) ? String(localized: "\(m.title) needs an update") : String(localized: "Update for \(m.title)"))
                        .font(.callout.weight(.semibold))
                    Text(subtitle(m)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                if !busy {
                    Button("Not Now") { mu.dismiss() }
                        .controlSize(.small)
                    Button("Update") { mu.installAll() }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                        .disabled(mu.anyBusy || mu.appUpdateBusy)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.11)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.25), lineWidth: 1))
            .padding(.horizontal, 20).padding(.top, 12)
        }
    }

    private func subtitle(_ m: ModuleUpdates.Module) -> String {
        let mu = app.modules
        if mu.running { return String(localized: "Installing, this takes a few seconds") }
        if mu.appUpdateBusy { return String(localized: "Can be installed once the app update is done") }
        if let err = mu.lastError { return String(localized: "Last try: \(err). Click to try again.") }
        let others = mu.pending.filter { $0 != m }
        var t = m.notes
        if !others.isEmpty { t += " " + String(localized: "Other module updates are installed with it.") }
        if mu.needsPassword { t += " " + String(localized: "Your Mac password is asked once.") }
        return t
    }
}
