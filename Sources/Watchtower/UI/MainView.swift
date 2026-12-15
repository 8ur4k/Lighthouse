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
            .toolbar(app.replay.playing == nil ? .automatic : .hidden, for: .windowToolbar)
            .overlay(alignment: .bottomTrailing) { AgentOverlay().padding(18) }
            .overlay(alignment: .top) { ToastView().padding(.top, 10) }
            .overlay(alignment: .bottom) { DemoCaptionView().padding(.bottom, 22) }
            .overlay { AIGlowOverlay(active: app.agent.glowing) }
            .overlay {
                if let rec = app.replay.playing { ReplayPlayerOverlay(rec: rec).id(rec.id) }
            }
        }
        .sheet(isPresented: $app.showOnboarding) { OnboardingView() }
        .sheet(item: $updater.justUpdated) { rel in WhatsNewView(release: rel) }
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
        let selection = Binding<AppSection?>(get: { app.section }, set: { if let s = $0 { app.section = s } })
        return List(selection: selection) {
            Section {
                row(.overview, badge: app.insights.filter { $0.severity >= .warning }.count)
            }
            Section("Tracking") {
                row(.network)
                row(.performance)
                row(.storage)
                row(.devices)
                row(.sound)
            }
            Section("Protection") {
                row(.security, badge: app.security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count + app.security.posture.filter { $0.status == .bad }.count)
                row(.rules, badge: 0)
                row(.activity)
                row(.installs, badge: app.installs.isRecording ? 1 : 0)
            }
            Section("Access") {
                row(.dpi, badge: app.dpi.status.safeMode || app.dpi.state == .outdated ? 1 : 0)
            }
            Section("Tools") {
                row(.replay, badge: app.replay.needsAttention ? 1 : 0)
            }
            if app.ai.isAvailable {
                Section("Assistant") {
                    row(.assistant, badge: app.agent.assistantApprovals.count)
                }
            }
        }
        .listStyle(.sidebar)
        .onScrollGeometryChange(for: Bool.self, of: Sidebar.continues) { _, v in moreBelow = v }
    }

    /// More than a couple of points of the list are below the visible part.
    nonisolated static func continues(_ g: ScrollGeometry) -> Bool {
        g.contentSize.height - (g.contentOffset.y + g.containerSize.height) > 2
    }

    private func row(_ s: AppSection, badge: Int = 0) -> some View {
        let m = app.modules.module(for: s)
        return HStack(spacing: 6) {
            Label {
                Text(s.title)
            } icon: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            }
            Spacer(minLength: 4)
            if let m {
                SidebarUpdateMark(module: m, busy: app.modules.running && app.modules.current == m, required: app.modules.isRequired(m))
            }
        }
        .badge(m == nil ? badge : 0)
        .tag(s)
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
                    Text("Watchtower")
                        .font(.system(size: 15, weight: .semibold))
                        .tracking(-0.2)
                    Text("CONTROL TOWER")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                    Text(UpdateManager.currentVersion)
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                        .help("Watchtower \(UpdateManager.currentVersion) (\(String(UpdateManager.currentBuild)))")
                        .overlay(alignment: .topTrailing) { LaterUpdatesMark().fixedSize().offset(y: 19) }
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
                VStack(alignment: .trailing, spacing: 0) {
                Button {
                    app.updater.install()
                } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(app.modules.anyBusy ? Color.secondary : Color.green)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(rel.isTest ? String(localized: "Test build ready: \(String(rel.build))") : String(localized: "Update ready: \(rel.version)")).font(.caption.weight(.semibold))
                            Text(app.modules.anyBusy ? String(localized: "Can be installed once the modules are updated") : updateStateText).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(app.modules.anyBusy)
                .help(rel.notes.joined(separator: "\n"))
                if !app.modules.appUpdateBusy { NotNowButton { app.updater.dismiss() } }
                }
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.12)))
            }
            ModuleUpdateStrip()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    RateLabel(down: app.network.snapshot.appsInRate, up: app.network.snapshot.appsOutRate, compact: true)
                    Text("CPU \(TR.percent(app.system.snapshot.cpuTotal)) · Memory \(Fmt.memory(app.system.snapshot.memory.used))")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            // The status line gets the full width; the badges sit on their own row (next to it the text was cut to
            // "Helper serv…").
            HStack(spacing: 6) {
                Circle().fill(helperColor).frame(width: 7, height: 7)
                Text(app.helper.isConnected ? String(localized: "Helper service active") : String(localized: "Helper service: \(app.helper.status.title)"))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .help(app.helper.isConnected ? String(localized: "Helper service active") : String(localized: "Helper service: \(app.helper.status.title)"))
                Spacer(minLength: 0)
            }
            if app.replay.isRecording || app.dpi.isActive || app.network.vpn.active {
                HStack(spacing: 6) {
                    if app.replay.isRecording { Pill(text: "REC", color: .red, symbol: "record.circle.fill") }
                    if app.dpi.isActive { Pill(text: "DPI", color: .mint, symbol: "globe.europe.africa.fill") }
                    if app.network.vpn.active { Pill(text: "VPN", color: .green, symbol: "lock.fill") }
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
        default: return String(localized: "Update and restart")
        }
    }
}

struct DetailRouter: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        // The ZStack stays while the screen inside is replaced, so it can run the transition.
        VStack(spacing: 0) {
        SectionModuleStrip(section: app.section)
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
        Group {
            switch app.section {
            case .overview: OverviewView()
            case .network: NetworkView()
            case .performance: PerformanceView()
            case .storage: StorageView()
            case .devices: DevicesView()
            case .sound: SoundView()
            case .installs: InstallsView()
            case .security: SecurityView()
            case .rules: RulesView()
            case .activity: ActivityView()
            case .dpi: DPIView()
            case .replay: ReplayView()
            case .assistant: AssistantView()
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
                    Text("Watchtower \(release.version)").font(.title2.weight(.bold))
                    Text("Update complete").foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("What's New").font(.headline)
            ForEach(release.notes, id: \.self) { n in
                Label(n, systemImage: "sparkle").font(.callout)
            }
            HStack { Spacer(); Button("Great") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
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

/// Yellow strip under the app update: one or more modules (services behind sections) have an update. One click
/// installs all of them (one Mac password for the root services).
struct ModuleUpdateStrip: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var hover = false

    var body: some View {
        let mu = app.modules
        let list = mu.running ? mu.pending : mu.visiblePending
        if mu.running || !list.isEmpty {
            VStack(alignment: .trailing, spacing: 0) {
            Button {
                mu.installAll()
            } label: {
                HStack(spacing: 8) {
                    if mu.running {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: list.isEmpty ? "exclamationmark.triangle.fill" : "shippingbox.and.arrow.backward.fill")
                            .foregroundStyle(.yellow)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title(list)).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(subtitle(list)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(mu.anyBusy || list.isEmpty || mu.appUpdateBusy)
            .onHover { hover = $0 }
            .help(helpText(list))
            if !mu.running { NotNowButton { mu.dismiss() } }
            }
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.yellow.opacity(hover && !mu.running ? 0.2 : 0.13)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.yellow.opacity(0.25), lineWidth: 1))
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
        if let err = mu.lastError { return String(localized: "Last try: \(err). Click to try again.") }
        return mu.needsPassword ? String(localized: "Click to update (your Mac password is asked once)") : String(localized: "Click to update")
    }

    private func helpText(_ list: [ModuleUpdates.Module]) -> String {
        list.map { m in
            "• \(m.title) (\(m.sections.map(\.title).joined(separator: ", "))): \(m.notes)"
        }.joined(separator: "\n")
    }
}

/// Small "Not Now" in the corner of an update strip: hides it; the update stays under the version (top left).
struct NotNowButton: View {
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            Text("Not Now")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(hover ? 0.12 : 0.06)))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
        .padding(.trailing, 6).padding(.bottom, 6).padding(.top, -4)
        .help("Hide this reminder. The update stays available under the version at the top left.")
    }
}

/// A quiet mark under the version for updates the user put off ("Not Now"): app and/or modules. Click to install.
struct LaterUpdatesMark: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var open = false
    @ViewState private var hover = false

    var body: some View {
        let appRel = app.updater.isDismissed && !app.modules.appUpdateBusy ? app.updater.available : nil
        let mods = app.modules.isDismissed && !app.modules.running ? app.modules.pending : []
        if appRel != nil || !mods.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 3) {
                    Circle().fill(Color.orange.opacity(0.85)).frame(width: 5, height: 5)
                    Text("Update").font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(hover ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hover = $0 }
            .help("Updates you put off. Click to install.")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    if let rel = appRel {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(rel.isTest ? String(localized: "Test build \(String(rel.build))") : "Watchtower \(rel.version)").font(.headline)
                            Text(rel.notes.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary).lineLimit(6)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Update and Restart") { open = false; app.updater.install() }
                                .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, 2)
                                .disabled(app.modules.anyBusy)
                        }
                    }
                    if appRel != nil && !mods.isEmpty { Divider() }
                    if !mods.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Module updates").font(.headline)
                            ForEach(mods) { m in
                                Text("\(m.title): \(m.notes)").font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button("Update Modules") { open = false; app.modules.installAll() }
                                .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, 2)
                                .disabled(app.modules.anyBusy || app.modules.appUpdateBusy)
                        }
                    }
                }
                .padding(14)
                .frame(width: 300)
            }
        }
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
