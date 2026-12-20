import Foundation
import SwiftUI

/// One step the assistant took while answering (a tool it used, or a short note it wrote on the way).
struct ChatStep: Codable, Identifiable, Sendable, Equatable {
    enum Status: String, Codable, Sendable { case running, done, failed, denied, note }
    var id = UUID()
    var title: String
    var detail: String?
    var status: Status
}

struct ChatEntry: Codable, Identifiable, Sendable, Equatable {
    enum Role: String, Codable, Sendable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
    var steps: [ChatStep] = []
    var time = Date()
}

struct Conversation: Codable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var created = Date()
    var updated = Date()
    var entries: [ChatEntry] = []
    /// What DeepSeek saw (with tool results), so an old conversation can be continued.
    var history: [JSONValue] = []
}

/// The built-in DeepSeek assistant: chat + tool calling over the same AgentTools the MCP server exposes.
/// Conversations are kept on disk and listed in the sidebar.
@MainActor
@Observable
final class AssistantModel {
    @ObservationIgnored weak var app: AppModel?
    private(set) var conversations: [Conversation] = []
    var currentID: UUID?
    /// The conversation an answer is being worked on in (only one at a time).
    private(set) var runningID: UUID?
    var input = ""
    var note = ""
    var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var session: AgentSession?
    @ObservationIgnored private var loaded = false

    static let agentName = "DeepSeek"
    var running: Bool { runningID != nil }
    var current: Conversation? { conversations.first { $0.id == currentID } }
    var entries: [ChatEntry] { current?.entries ?? [] }
    var isRunningHere: Bool { runningID != nil && runningID == currentID }

    static var file: URL { AppPaths.dataDir.appendingPathComponent("conversations.json") }

    static let suggestions: [(String, String)] = [
        ("speedometer", String(localized: "What is slowing down my internet? Find it and tell me what I can do.")),
        ("cpu", String(localized: "Which apps strain my Mac the most, and why?")),
        ("internaldrive", String(localized: "What are the biggest things on my disk that I can safely delete?")),
        ("lock.shield", String(localized: "Is there anything suspicious on my Mac? Check startup items and extensions.")),
        ("bubble.left.and.bubble.right", String(localized: "Break down by category what Discord spends my internet on.")),
        ("battery.75percent", String(localized: "What drains my battery the most?")),
    ]

    static let system = String(localized: """
    You are Lighthouse's built-in assistant. Lighthouse is a "control tower" app that watches over and manages the user's Mac.
    The user is not technical: always write plainly, briefly and clearly in English, and explain a technical term in one sentence when you need it. If the user writes in another language, answer in that language.
    You have tools: first collect real data with the read tools, then interpret it. Don't guess; say so if you are not sure.
    If an action is needed (quit, block, limit, delete, disable…) call the matching action tool: Lighthouse shows the user an approval card inside the chat and the user decides. Never say you decided on your own. If the user declines or moves on without answering, respect it and don't try the same action again.
    When something is unclear, ask from inside the app with ask_user; use show_in_app to show the user something.
    You only receive metadata (names, sizes, dates), never file contents.
    Answer format: use Markdown. At most one short heading (with ##), short paragraphs, bullet points (with -), important numbers in **bold**. A table only when really needed. Don't pad. If the user left an analysis note, it comes first.
    """)

    var toolSpecs: [JSONValue] {
        guard let app else { return [] }
        return AgentTools.forAssistant(app).map { t in
            ["type": "function", "function": ["name": .string(t.name), "description": .string(t.description), "parameters": t.schema]]
        }
    }

    // MARK: Conversations

    /// Demo mode only (`--demo`): shows made-up conversations.
    func setDemo(_ list: [Conversation]) {
        conversations = list
        currentID = list.first?.id
    }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: Self.file) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        if var list = try? dec.decode([Conversation].self, from: data) {
            // A step that was still running when the app quit never finished.
            for c in list.indices {
                for e in list[c].entries.indices {
                    for s in list[c].entries[e].steps.indices where list[c].entries[e].steps[s].status == .running {
                        list[c].entries[e].steps[s].status = .failed
                    }
                }
            }
            conversations = list.sorted { $0.updated > $1.updated }
        }
    }

    private func save() {
        let list = conversations
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(list) else { return }
        let url = Self.file
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func newChat() {
        currentID = nil
        error = nil
    }

    func open(_ id: UUID) {
        currentID = id
        error = nil
    }

    func delete(_ id: UUID) {
        if runningID == id { stop() }
        conversations.removeAll { $0.id == id }
        if currentID == id { currentID = nil }
        save()
    }

    func deleteAll() {
        stop()
        conversations.removeAll()
        currentID = nil
        error = nil
        save()
    }

    private func mutate(_ id: UUID, _ f: (inout Conversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        f(&conversations[i])
    }

    private func mutateAnswer(_ id: UUID, _ f: (inout ChatEntry) -> Void) {
        mutate(id) { c in
            guard let i = c.entries.lastIndex(where: { $0.role == .assistant }) else { return }
            f(&c.entries[i])
        }
    }

    // MARK: Asking

    func send(_ raw: String? = nil) {
        guard let app else { return }
        let text = (raw ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Writing again while an answer (or an approval) is pending just moves on: the old one is stopped.
        if running { stop(reason: String(localized: "The user wrote a new message without answering")) }
        input = ""
        error = nil
        let id: UUID
        if let c = currentID, conversations.contains(where: { $0.id == c }) {
            id = c
        } else {
            var title = text.replacingOccurrences(of: "\n", with: " ")
            if title.count > 48 { title = String(title.prefix(47)) + "…" }
            let c = Conversation(title: title)
            conversations.insert(c, at: 0)
            id = c.id
            currentID = id
        }
        var content = text
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { content += String(localized: "\n\n[User's analysis note: \(n)]") }
        mutate(id) { c in
            c.entries.append(ChatEntry(role: .user, text: text))
            c.entries.append(ChatEntry(role: .assistant, text: ""))
            c.history.append(["role": "user", "content": .string(content)])
            Self.trim(&c.history)
            c.updated = Date()
        }
        // Most recent first in the sidebar.
        if let i = conversations.firstIndex(where: { $0.id == id }), i != 0 { conversations.insert(conversations.remove(at: i), at: 0) }
        save()
        if session == nil || session?.connected == false { session = app.agent.openSession(name: Self.agentName, kind: .deepseek) }
        runningID = id
        task = Task { @MainActor in
            await self.loop(app, id: id)
            if self.runningID == id { self.runningID = nil }
            self.save()
        }
    }

    func stop(reason: String = String(localized: "Stopped")) {
        task?.cancel()
        task = nil
        if let id = runningID {
            mutateAnswer(id) { e in
                for i in e.steps.indices where e.steps[i].status == .running { e.steps[i].status = .failed }
                if e.text.isEmpty { e.text = String(localized: "_Answer stopped._") }
            }
            save()
        }
        runningID = nil
        for a in app?.agent.approvals ?? [] where a.agent == Self.agentName { app?.agent.resolve(a, .denied(note: reason)) }
    }

    private static func trim(_ history: inout [JSONValue]) {
        guard history.count > 48 else { return }
        history.removeFirst(history.count - 40)
        while let first = history.first, first["role"]?.stringValue != "user" { history.removeFirst() }
    }

    private func loop(_ app: AppModel, id: UUID) async {
        let tools = toolSpecs
        let registry = Dictionary(uniqueKeysWithValues: AgentTools.forAssistant(app).map { ($0.name, $0) })
        for _ in 0..<12 {
            if Task.isCancelled { return }
            guard let history = conversations.first(where: { $0.id == id })?.history else { return }
            let c: AIService.Completion
            do {
                c = try await app.ai.complete(messages: [["role": "system", "content": .string(AssistantModel.system)]] + history, tools: tools, temperature: 0.3, maxTokens: 3000)
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
                mutateAnswer(id) { e in if e.text.isEmpty { e.text = String(localized: "_No answer received._") } }
                return
            }
            if Task.isCancelled { return }
            if c.toolCalls.isEmpty {
                let text = c.content ?? ""
                mutate(id) { conv in
                    conv.history.append(["role": "assistant", "content": .string(text)])
                    conv.updated = Date()
                }
                mutateAnswer(id) { e in e.text = text }
                return
            }
            mutate(id) { conv in
                conv.history.append(["role": "assistant", "content": .string(c.content ?? ""),
                                     "tool_calls": .array(c.toolCalls.map { ["id": .string($0.id), "type": "function", "function": ["name": .string($0.name), "arguments": .string($0.arguments)]] })])
            }
            if let t = c.content?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                mutateAnswer(id) { e in e.steps.append(ChatStep(title: t, status: .note)) }
            }
            for call in c.toolCalls {
                if Task.isCancelled { return }
                let args = JSONValue.parse(call.arguments) ?? [:]
                guard let tool = registry[call.name] else {
                    mutate(id) { $0.history.append(["role": "tool", "tool_call_id": .string(call.id), "content": .string(String(localized: "Unknown tool"))]) }
                    continue
                }
                let summary = AgentServer.argSummary(args)
                let stepID = session?.begin(tool.title, tool: tool.name, detail: summary)
                let step = ChatStep(title: tool.title, detail: summary?.isEmpty == false ? summary : nil, status: .running)
                mutateAnswer(id) { e in e.steps.append(step) }
                let ctx = AgentContext(agentName: Self.agentName, session: session, app: app)
                var resultText: String
                var status: ChatStep.Status
                do {
                    let r = try await tool.handler(args, ctx)
                    let denied = r["status"]?.stringValue == "denied"
                    if let stepID { session?.finish(stepID, status: denied ? .denied : .done) }
                    resultText = r.compactString()
                    status = denied ? .denied : .done
                } catch {
                    if let stepID { session?.finish(stepID, status: .failed, detail: error.localizedDescription) }
                    resultText = "{\"error\":\"\(error.localizedDescription.replacingOccurrences(of: "\"", with: "'"))\"}"
                    status = .failed
                }
                if Task.isCancelled { return }
                mutateAnswer(id) { e in
                    if let i = e.steps.firstIndex(where: { $0.id == step.id }) { e.steps[i].status = status }
                }
                if resultText.count > 14000 { resultText = String(resultText.prefix(14000)) + String(localized: "…(shortened)") }
                mutate(id) { $0.history.append(["role": "tool", "tool_call_id": .string(call.id), "content": .string(resultText)]) }
            }
            save()
        }
        mutateAnswer(id) { e in e.text = String(localized: "This question needed too many steps; could you ask a narrower one?") }
    }
}
