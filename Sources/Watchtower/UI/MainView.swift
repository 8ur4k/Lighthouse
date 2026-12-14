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
    /// Where "Menüye dön" goes back to from the assistant.
    @ViewState private var previous: AppSection = .overview

    var body: some View {
        let inChat = app.section == .assistant && app.ai.isAvailable
        // Slides like a navigation push: the chat history comes in from the right, the menu back from the left.
        ZStack {
            if inChat {
                chatList.transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                menuList.transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(.smooth(duration: 0.35), value: inChat)
        .safeAreaInset(edge: .top, spacing: 0) { brand }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarStatus() }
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
                SidebarIconRow(symbol: "chevron.left", color: .secondary, title: "Menüye dön")
            }
            .buttonStyle(.plain)
            .padding(.vertical, 3).padding(.horizontal, 6)
            Section("Sohbetler") { ConversationList() }
        }
        .listStyle(.sidebar)
    }

    private var menuList: some View {
        let selection = Binding<AppSection?>(get: { app.section }, set: { if let s = $0 { app.section = s } })
        return List(selection: selection) {
            Section {
                row(.overview, badge: app.insights.filter { $0.severity >= .warning }.count)
            }
            Section("İzleme") {
                row(.network)
                row(.performance)
                row(.storage)
                row(.devices)
                row(.sound)
            }
            Section("Koruma") {
                row(.security, badge: app.security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count + app.security.posture.filter { $0.status == .bad }.count)
                row(.rules, badge: 0)
                row(.activity)
                row(.installs, badge: app.installs.isRecording ? 1 : 0)
            }
            Section("Erişim") {
                row(.dpi, badge: app.dpi.status.safeMode || app.dpi.state == .outdated ? 1 : 0)
            }
            Section("Araçlar") {
                row(.replay, badge: app.replay.needsAttention ? 1 : 0)
            }
            if app.ai.isAvailable {
                Section("Asistan") {
                    row(.assistant, badge: app.agent.assistantApprovals.count)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ s: AppSection, badge: Int = 0) -> some View {
        let update = SectionUpdate.for(s)
        return HStack(spacing: 6) {
            Label {
                Text(s.title)
            } icon: {
                Image(systemName: s.symbol).foregroundStyle(s.tint)
            }
            Spacer(minLength: 4)
            if let update { SidebarUpdateButton(update: update) { app.section = s } }
        }
        .badge(update == nil ? badge : 0)
        .tag(s)
    }

    private var brand: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text("Watchtower").font(.headline)
                Text("Gözlem Kulesi").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
    }
}

/// "Yeni Sohbet" and the saved conversations, newest first (like ChatGPT / Claude).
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
            SidebarIconRow(symbol: "square.and.pencil", color: .pink, title: "Yeni Sohbet")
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
            Button("Tümünü temizle") { confirmClear = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.tertiary)
                .padding(.horizontal, 6).padding(.top, 2)
                .confirmationDialog("Tüm sohbetler silinsin mi?", isPresented: $confirmClear) {
                    Button("\(String(a.conversations.count)) sohbeti sil", role: .destructive) { a.deleteAll() }
                } message: { Text("Bu işlem geri alınamaz.") }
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
                Circle().fill(Color.orange).frame(width: 7, height: 7).help("Onayınızı bekliyor")
            } else if busy {
                ProgressView().controlSize(.mini)
            }
            if hover {
                Button { withAnimation(.snappy) { app.assistant.delete(conversation.id) } } label: { Image(systemName: "xmark").font(.caption2.weight(.semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Sohbeti sil")
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.10) : hover ? Color.primary.opacity(0.04) : .clear))
        .onHover { hover = $0 }
        .contextMenu {
            Button("Sohbeti sil", role: .destructive) { app.assistant.delete(conversation.id) }
        }
    }
}

struct SidebarStatus: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rel = app.updater.available {
                Button {
                    app.updater.install()
                } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Güncelleme hazır: \(rel.version)").font(.caption.weight(.semibold))
                            Text(updateStateText).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.green.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help(rel.notes.joined(separator: "\n"))
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    RateLabel(down: app.network.snapshot.appsInRate, up: app.network.snapshot.appsOutRate, compact: true)
                    Text("İşlemci \(TR.percent(app.system.snapshot.cpuTotal)) · Bellek \(Fmt.memory(app.system.snapshot.memory.used))")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
            }
            // The status line gets the full width; the badges sit on their own row (next to it the text was cut to
            // "Yardımcı ser…").
            HStack(spacing: 6) {
                Circle().fill(helperColor).frame(width: 7, height: 7)
                Text(app.helper.isConnected ? "Yardımcı servis etkin" : "Yardımcı servis: \(app.helper.status.title)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .help(app.helper.isConnected ? "Yardımcı servis etkin" : "Yardımcı servis: \(app.helper.status.title)")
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
        // Opaque: the list scrolls under this inset, and a see-through background let titles show through the text.
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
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
        case .downloading: return "İndiriliyor…"
        case .verifying: return "Doğrulanıyor…"
        case .installing: return "Kuruluyor, yeniden başlatılacak…"
        case .failed(let m): return m
        default: return "Güncelle ve yeniden başlat"
        }
    }
}

struct DetailRouter: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        // The ZStack stays while the screen inside is replaced, so it can run the transition.
        ZStack {
            screen
                .id(app.section)
                // New screen fades in rising a few points, the old one fades out, whoever changed the section.
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
        }
        .animation(.smooth(duration: 0.28), value: app.section)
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
                    Text("Güncelleme tamamlandı").foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("Yenilikler").font(.headline)
            ForEach(release.notes, id: \.self) { n in
                Label(n, systemImage: "sparkle").font(.callout)
            }
            HStack { Spacer(); Button("Harika") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// A service behind a section has a newer build in this app (or the installed one is too old): the sidebar shows a
/// button next to the section that installs it.
struct SectionUpdate {
    var title: String
    var help: String
    var busy: Bool
    var run: @MainActor () async -> Void

    @MainActor
    static func `for`(_ s: AppSection) -> SectionUpdate? {
        let app = AppModel.shared
        switch s {
        case .network, .rules, .installs:
            // The privileged helper (blocking, speed limits, packet log). Installing asks for the Mac password.
            let h = app.helper
            guard h.status == .outdated || h.status == .installing || h.helperImprovementAvailable else { return nil }
            return SectionUpdate(title: "Yardımcı servis", help: "Yardımcı servisin yeni sürümü var. Güncellemek için tıklayın (Mac şifreniz bir kez sorulur).",
                                 busy: h.status == .installing) { _ = await h.install() }
        case .dpi:
            let d = app.dpi
            guard d.state == .outdated || d.updateAvailable else { return nil }
            return SectionUpdate(title: "DPI servisi", help: "DPI Bypass servisinin yeni sürümü var. Güncellemek için tıklayın.",
                                 busy: d.state == .installing || d.busy) { _ = await d.install() }
        case .replay:
            let r = app.replay
            guard r.state == .outdated || r.updateAvailable else { return nil }
            return SectionUpdate(title: "Replay servisi", help: "Replay Buffer servisinin yeni sürümü var. Güncellemek için tıklayın.",
                                 busy: r.state == .installing || r.busy) { _ = await r.install() }
        default:
            return nil
        }
    }
}

/// The round orange "update" button at the end of a sidebar row; a spinner while it installs.
struct SidebarUpdateButton: View {
    var update: SectionUpdate
    var select: () -> Void
    @ViewState private var hover = false
    var body: some View {
        if update.busy {
            ProgressView().controlSize(.small).frame(width: 22, height: 22).help("\(update.title) güncelleniyor…")
        } else {
            Button {
                select()
                Task { await update.run() }
            } label: {
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.orange.opacity(hover ? 1 : 0.9)))
                    .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                    .scaleEffect(hover ? 1.1 : 1)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help(update.help)
        }
    }
}
