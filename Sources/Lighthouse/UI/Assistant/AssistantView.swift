import SwiftUI

struct AssistantView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var showNote = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        let a = app.assistant
        @Bindable var assistant = a
        let entries = a.entries
        let pending = a.isRunningHere ? app.agent.assistantApprovals : []
        VStack(spacing: 0) {
            ScreenHeader(title: a.current?.title ?? String(localized: "New chat"), subtitle: String(localized: "AI that talks with Lighthouse's data — the decision is always yours"), symbol: "sparkles", tint: .pink) {
                HStack(spacing: 8) {
                    Pill(text: "DeepSeek", color: .pink, symbol: "brain")
                    if app.ai.totalPromptTokens > 0 {
                        Text("\((app.ai.totalPromptTokens + app.ai.totalCompletionTokens).formatted()) token").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if entries.isEmpty { AssistantWelcome() }
                        ForEach(entries) { e in
                            ChatEntryView(entry: e, live: a.isRunningHere && e.id == entries.last?.id)
                                .id(e.id)
                        }
                        ForEach(pending) { req in
                            ChatApprovalView(req: req).id(req.id)
                        }
                        if let e = a.error, a.currentID != nil {
                            Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    .frame(maxWidth: 860, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: scrollKey(entries, pending.count)) { _, _ in
                    withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            VStack(spacing: 8) {
                if showNote {
                    HStack(spacing: 8) {
                        Image(systemName: "note.text").foregroundStyle(.secondary)
                        TextField("Analysis note (added to every message): e.g. \"Focus on the gaming-related ones\", \"Leave Spotify out\"", text: $assistant.note, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...3)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
                }
                HStack(alignment: .bottom, spacing: 10) {
                    Button { showNote.toggle() } label: { Image(systemName: assistant.note.isEmpty ? "note.text.badge.plus" : "note.text").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(assistant.note.isEmpty ? Color.secondary : Color.pink).help("Add analysis note")
                        .accessibilityLabel("Add analysis note")
                    TextField(a.isRunningHere ? String(localized: "You can type something new without waiting for the answer…") : String(localized: "Ask Lighthouse something…"), text: $assistant.input, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...6).focused($inputFocused)
                        .onSubmit { a.send() }
                    let empty = assistant.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if a.isRunningHere && empty {
                        Button { a.stop() } label: { Image(systemName: "stop.circle.fill").font(.title2) }.buttonStyle(.plain).foregroundStyle(.secondary).help("Stop").accessibilityLabel("Stop")
                    } else {
                        Button { a.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                            .buttonStyle(.plain).foregroundStyle(empty ? Color.secondary : Color.pink)
                            .disabled(empty)
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("Send").accessibilityLabel("Send")
                    }
                }
                .padding(12)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                Text("Only names, sizes, dates and measurements are sent to the AI; file contents are never sent. Every action waits for your approval.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 24).padding(.bottom, 14)
            .frame(maxWidth: 908)
        }
        .onAppear { inputFocused = true }
        .onChange(of: a.currentID) { _, _ in inputFocused = true }
    }

    private func scrollKey(_ entries: [ChatEntry], _ approvals: Int) -> String {
        let last = entries.last
        return "\(entries.count)-\(last?.steps.count ?? 0)-\(last?.text.count ?? 0)-\(approvals)"
    }
}

struct AssistantWelcome: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(LinearGradient(colors: [.pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 52, height: 52)
                    Image(systemName: "sparkles").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Hi! What would you like to know about your Mac?").font(.title3.weight(.semibold))
                    Text("I look at network, performance, storage, device and security data and explain it. If an action is needed, I ask you first.").font(.callout).foregroundStyle(.secondary)
                }
            }
            // A Mac without a battery gets the energy question instead of the battery one.
            let hasBattery = app.system.snapshot.battery.present
            let suggestions = AssistantModel.suggestions.map { s in
                s.0 == "battery.75percent" && !hasBattery ? ("bolt", String(localized: "What uses the most energy and heats up the Mac?")) : s
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(suggestions, id: \.1) { s in
                    Button { app.assistant.send(s.1) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: s.0).foregroundStyle(.pink).frame(width: 20)
                            Text(s.1).font(.callout).multilineTextAlignment(.leading).foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 10)
    }
}

/// One message. An answer shows its steps as a quiet, collapsed "N steps" line above the text; while it is being
/// worked on, only the current step is shown.
struct ChatEntryView: View {
    var entry: ChatEntry
    var live: Bool
    @ViewState private var expanded = false

    var body: some View {
        let e = entry
        switch e.role {
        case .user:
            HStack {
                Spacer(minLength: 120)
                Text(e.text).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.pink.opacity(0.20)))
            }
        case .assistant:
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkles").foregroundStyle(.pink).font(.callout).padding(.top, 2)
                VStack(alignment: .leading, spacing: 10) {
                    if live || !e.steps.isEmpty { steps(e) }
                    if !e.text.isEmpty { MarkdownText(text: e.text) }
                }
                Spacer(minLength: 24)
            }
        }
    }

    @ViewBuilder
    private func steps(_ e: ChatEntry) -> some View {
        let tools = e.steps.filter { $0.status != .note }
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } } label: {
                HStack(spacing: 6) {
                    if live {
                        ProgressView().controlSize(.mini)
                        Text(currentTitle(e)).lineLimit(1)
                    } else {
                        Text(tools.isEmpty ? String(localized: "Details") : String(localized: "\(String(tools.count)) steps"))
                    }
                    if !e.steps.isEmpty {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(e.steps.isEmpty)
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(e.steps) { s in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            icon(s.status).frame(width: 12)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.title).lineLimit(s.status == .note ? 4 : 1)
                                if let d = s.detail { Text(d).foregroundStyle(.quaternary).lineLimit(1) }
                            }
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.2)).frame(width: 1) }
            }
        }
    }

    private func currentTitle(_ e: ChatEntry) -> String {
        if let s = e.steps.last(where: { $0.status == .running }) { return s.title + "…" }
        return String(localized: "Thinking…")
    }

    @ViewBuilder private func icon(_ s: ChatStep.Status) -> some View {
        switch s {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark").foregroundStyle(.green.opacity(0.8))
        case .failed: Image(systemName: "exclamationmark").foregroundStyle(.orange)
        case .denied: Image(systemName: "xmark").foregroundStyle(.red.opacity(0.8))
        case .note: Image(systemName: "text.bubble").foregroundStyle(.tertiary)
        }
    }
}

/// An approval or question from the assistant, shown in the chat. Nothing waits on it: writing a new message or
/// leaving the screen is fine (a new message counts as "no").
struct ChatApprovalView: View {
    private var app: AppModel { AppModel.shared }
    @Bindable var req: ApprovalRequest

    var riskColor: Color { [Color.wtAccent, .orange, .red][min(2, max(0, req.risk))] }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: req.symbol).font(.title3).foregroundStyle(riskColor).frame(width: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                Text(req.isQuestion ? String(localized: "I have a question") : String(localized: "Your approval is needed")).font(.caption).foregroundStyle(.secondary)
                Text(req.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if !req.detail.isEmpty {
                    Text(req.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).lineLimit(12)
                }
                if req.allowsText {
                    HStack {
                        TextField(req.isQuestion ? String(localized: "Type your answer…") : String(localized: "Add a note if you like…"), text: $req.text, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...4)
                            .onSubmit { if req.isQuestion { app.agent.sendText(req) } }
                        if req.isQuestion {
                            Button { app.agent.sendText(req) } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                                .buttonStyle(.plain).foregroundStyle(Color.wtAccent).disabled(req.text.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
                }
                HStack(spacing: 8) {
                    ForEach(req.options) { o in
                        switch o.role {
                        case .primary: Button(o.title) { app.agent.choose(req, option: o) }.buttonStyle(.borderedProminent)
                        case .destructive: Button(o.title, role: .destructive) { app.agent.choose(req, option: o) }.buttonStyle(.borderedProminent).tint(.red)
                        case .cancel, .normal: Button(o.title) { app.agent.choose(req, option: o) }.buttonStyle(.bordered)
                        }
                    }
                    Spacer()
                    Text("You don't have to answer").font(.caption2).foregroundStyle(.tertiary)
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(riskColor.opacity(0.35)))
        .padding(.leading, 28)
    }
}
