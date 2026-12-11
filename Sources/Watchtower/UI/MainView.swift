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
            .overlay(alignment: .bottomTrailing) { AgentOverlay().padding(18) }
            .overlay(alignment: .top) { ToastView().padding(.top, 10) }
            .overlay { AIGlowOverlay(active: app.agent.glowing) }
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

    var body: some View {
        let selection = Binding<AppSection?>(get: { app.section }, set: { if let s = $0 { app.section = s } })
        List(selection: selection) {
            Section {
                row(.overview, badge: app.insights.filter { $0.severity >= .warning }.count)
            }
            Section("İzleme") {
                row(.network)
                row(.performance)
                row(.storage)
                row(.devices)
            }
            Section("Koruma") {
                row(.security, badge: app.security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count + app.security.posture.filter { $0.status == .bad }.count)
                row(.rules, badge: 0)
                row(.activity)
            }
            Section("Erişim") {
                row(.dpi, badge: app.dpi.status.safeMode || app.dpi.state == .outdated ? 1 : 0)
            }
            if app.ai.isAvailable {
                Section("Asistan") { ConversationList() }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { brand }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarStatus() }
    }

    private func row(_ s: AppSection, badge: Int = 0) -> some View {
        Label {
            Text(s.title)
        } icon: {
            Image(systemName: s.symbol).foregroundStyle(s.tint)
        }
        .badge(badge)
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
            Label { Text("Yeni Sohbet") } icon: { Image(systemName: "square.and.pencil").foregroundStyle(.pink) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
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
            HStack(spacing: 6) {
                Circle().fill(helperColor).frame(width: 7, height: 7)
                Text(app.helper.isConnected ? "Yardımcı servis etkin" : "Yardımcı servis: \(app.helper.status.title)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if app.dpi.isActive { Pill(text: "DPI", color: .mint, symbol: "globe.europe.africa.fill") }
                if app.network.vpn.active { Pill(text: "VPN", color: .green, symbol: "lock.fill") }
            }
        }
        .padding(12)
        .background(.bar.opacity(0.0001))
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
        Group {
            switch app.section {
            case .overview: OverviewView()
            case .network: NetworkView()
            case .performance: PerformanceView()
            case .storage: StorageView()
            case .devices: DevicesView()
            case .security: SecurityView()
            case .rules: RulesView()
            case .activity: ActivityView()
            case .dpi: DPIView()
            case .assistant: AssistantView()
            }
        }
        .id(app.section)
        .transition(.opacity)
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
