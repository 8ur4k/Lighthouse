import SwiftUI

/// Floating stack in the bottom-right corner: AI approval/question cards and the live AI activity panel.
struct AgentOverlay: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            ForEach(app.agent.visibleSessions) { s in
                AgentSessionPanel(session: s)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            ForEach(app.agent.floatingApprovals) { req in
                ApprovalCard(req: req)
                    .transition(.asymmetric(insertion: .scale(scale: 0.9).combined(with: .opacity), removal: .opacity))
            }
        }
        .frame(width: 400, alignment: .trailing)
        .animation(.spring(duration: 0.4), value: app.agent.floatingApprovals.count)
    }
}

struct ApprovalCard: View {
    private var app: AppModel { AppModel.shared }
    @Bindable var req: ApprovalRequest
    @FocusState private var focused: Bool

    var riskColor: Color { [Color.wtAccent, .orange, .red][min(2, max(0, req.risk))] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(LinearGradient(colors: [.pink, .purple, .wtAccent], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(req.agent).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(req.isQuestion ? "soruyor" : String(localized: "is waiting for your approval")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !req.isQuestion { Pill(text: [String(localized: "Low impact"), String(localized: "Medium impact"), String(localized: "Attention")][min(2, req.risk)], color: riskColor) }
            }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: req.symbol).font(.title2).foregroundStyle(riskColor).frame(width: 30)
                VStack(alignment: .leading, spacing: 6) {
                    Text(req.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if !req.detail.isEmpty {
                        ScrollView {
                            Text(req.detail).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        .frame(maxHeight: 170)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if req.allowsText {
                HStack {
                    TextField(req.isQuestion ? String(localized: "Type your answer…") : String(localized: "Add a note if you like…"), text: $req.text, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                        .onSubmit { if req.isQuestion { app.agent.sendText(req) } }
                    if req.isQuestion {
                        Button { app.agent.sendText(req) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                            .buttonStyle(.plain).foregroundStyle(Color.wtAccent).disabled(req.text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.06)))
            }
            HStack(spacing: 8) {
                Spacer()
                ForEach(req.options) { o in
                    switch o.role {
                    case .primary:
                        Button(o.title) { app.agent.choose(req, option: o) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    case .destructive:
                        Button(o.title, role: .destructive) { app.agent.choose(req, option: o) }.buttonStyle(.borderedProminent).tint(.red)
                    case .cancel:
                        Button(o.title) { app.agent.choose(req, option: o) }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                    case .normal:
                        Button(o.title) { app.agent.choose(req, option: o) }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(LinearGradient(colors: [.pink.opacity(0.7), .purple.opacity(0.6), Color.wtAccent.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
    }
}

struct AgentSessionPanel: View {
    private var app: AppModel { AppModel.shared }
    var session: AgentSession
    @ViewState private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [.pink, .purple, .wtAccent], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 22, height: 22)
                    Image(systemName: session.kind == .mcp ? "point.3.connected.trianglepath.dotted" : "sparkles").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.name).font(.callout.weight(.semibold))
                    Text(session.inFlight > 0 ? String(localized: "Working…") : (session.connected ? String(localized: "Pending") : String(localized: "Connection closed"))).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if session.inFlight > 0 { ProgressView().controlSize(.small) }
                Button { withAnimation(.snappy) { expanded.toggle() } } label: { Image(systemName: expanded ? "chevron.down" : "chevron.up") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(session.steps.suffix(6)) { s in
                        HStack(alignment: .top, spacing: 7) {
                            stepIcon(s.status).frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.title).font(.caption).lineLimit(2)
                                if let d = s.detail { Text(d).font(.caption2).foregroundStyle(.tertiary).lineLimit(1) }
                            }
                            Spacer()
                            Text(TR.time(s.time)).font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                        }
                    }
                }
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }

    @ViewBuilder func stepIcon(_ s: AgentStep.Status) -> some View {
        switch s {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.caption)
        case .waiting: Image(systemName: "hourglass").foregroundStyle(.yellow).font(.caption)
        case .denied: Image(systemName: "hand.raised.fill").foregroundStyle(.red).font(.caption)
        }
    }
}
