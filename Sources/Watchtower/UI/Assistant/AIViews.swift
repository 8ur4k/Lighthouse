import SwiftUI

/// "Ask AI" button. Invisible when no DeepSeek key is configured.
struct AIExplainButton: View {
    private var app: AppModel { AppModel.shared }
    var kind: String
    var subject: String
    var facts: () -> [String: String]
    var compact = false
    @ViewState private var show = false

    var body: some View {
        if app.ai.isAvailable {
            Button {
                show.toggle()
            } label: {
                if compact { Image(systemName: "sparkles") } else { Label("Ask AI", systemImage: "sparkles") }
            }
            .help("Let AI explain this item (only metadata is sent)")
            .accessibilityLabel("Ask AI")
            .popover(isPresented: $show, arrowEdge: .bottom) {
                AIExplainPopover(kind: kind, subject: subject, facts: facts())
            }
        }
    }
}

struct AIExplainPopover: View {
    private var app: AppModel { AppModel.shared }
    var kind: String
    var subject: String
    var facts: [String: String]
    @ViewState private var note = ""
    @ViewState private var result: AIExplanation?
    @ViewState private var error: String?
    @ViewState private var loading = false
    @ViewState private var showPayload = false
    @ViewState private var resultHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(LinearGradient(colors: [.pink, .purple, .wtAccent], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(subject).font(.headline).lineLimit(1)
                Spacer()
            }
            if let r = result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(r.title).font(.title3.weight(.semibold))
                            Spacer()
                            if let risk = r.risk { Pill(text: "Risk: \(risk)", color: risk.contains("high") || risk.contains("yüksek") ? .red : (risk.contains("medium") || risk.contains("orta") ? .orange : .green)) }
                        }
                        Text(r.summary).font(.callout)
                        if let v = r.verdict { Label(v, systemImage: "hand.point.right.fill").font(.callout.weight(.medium)).foregroundStyle(Color.wtAccent) }
                        if let p = r.points, !p.isEmpty {
                            VStack(alignment: .leading, spacing: 4) { ForEach(p, id: \.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) } }
                        }
                        if let a = r.actions, !a.isEmpty {
                            Text("What you can do").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) { ForEach(a, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.callout) } }
                        }
                        Text("AI only makes suggestions; it never acts by itself.").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resultHeight = $0 }
                }
                // A scroll view in a popover has no height of its own (it showed nothing until something else changed
                // the layout): give it the answer's height, up to 360.
                .frame(height: min(max(resultHeight, 40), 360))
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            TextField("Analysis note (optional) — e.g. \"I didn't install this\"", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...3)
            DisclosureGroup("Data to be sent", isExpanded: $showPayload) {
                ScrollView { Text(app.ai.previewExplainPayload(kind: kind, facts: facts, note: note)).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 140)
            }
            .font(.caption)
            HStack {
                Text("File contents are never sent.").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button {
                    run()
                } label: {
                    if loading { ProgressView().controlSize(.small) } else { Text(result == nil ? String(localized: "Analyze") : String(localized: "Analyze again")) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(loading)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func run() {
        loading = true
        error = nil
        Task {
            do { result = try await app.ai.explain(kind: kind, facts: facts, note: note) }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

/// Inline AI verdict chip used in storage lists.
struct AIVerdictChip: View {
    var verdict: AIVerdict
    var body: some View {
        let color: Color = AIVerdict.isDelete(verdict.verdict) ? .green : (AIVerdict.isKeep(verdict.verdict) ? .red : .orange)
        HStack(spacing: 3) {
            Image(systemName: "sparkles").font(.system(size: 8, weight: .bold))
            Text(AIVerdict.label(verdict.verdict)).font(.caption2.weight(.bold))
            Text("\(verdict.deletable)").font(.caption2.monospacedDigit()).opacity(0.8)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.15)))
        .help(verdict.reason)
    }
}
