import Foundation
import SwiftUI

/// Strips anything personal from what we send to an AI: home folder → "~", data-volume prefix removed.
enum AIPrivacy {
    static func path(_ p: String) -> String {
        var s = StorageModel.canonical(p)
        let home = NSHomeDirectory()
        if s == home { return "~" }
        if s.hasPrefix(home + "/") { s = "~" + s.dropFirst(home.count) }
        let user = NSUserName()
        if user.count >= 3 { s = s.replacingOccurrences(of: "/Users/\(user)", with: "~") }
        return s
    }
    static func text(_ t: String) -> String {
        var s = t.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let full = NSFullUserName()
        if full.count >= 3 { s = s.replacingOccurrences(of: full, with: String(localized: "<user>")) }
        return s
    }
}

struct AIExplanation: Codable, Sendable, Hashable {
    var title: String
    var summary: String
    var risk: String?
    var verdict: String?
    var points: [String]?
    var actions: [String]?
}

struct AIChatMessage: Identifiable, Sendable {
    enum Role: String, Sendable { case user, assistant, tool, system }
    let id = UUID()
    var role: Role
    var text: String
    var toolCalls: [AIToolCall] = []
    var toolCallID: String?
    var toolName: String?
    var time = Date()
    var hiddenFromUI = false
}

struct AIToolCall: Sendable, Hashable {
    var id: String
    var name: String
    var arguments: String
}

@MainActor
@Observable
final class AIService {
    var isAvailable = false
    var busy = 0
    var lastError: String?
    var totalPromptTokens = 0
    var totalCompletionTokens = 0
    var lastPayloadPreview: String?

    @ObservationIgnored private var key: String?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    @ObservationIgnored let model = "deepseek-chat"

    var keyFile: URL { WT.deepSeekKeyFile }

    func start() {
        ensureKeyFile()
        reloadKey()
        // The data folder rarely changes; a light poll keeps the feature list in sync with the key file.
        poll = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.reloadKey() } }
    }

    func ensureKeyFile() {
        let fm = FileManager.default
        try? fm.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: keyFile.path) else { return }
        let template = String(localized: """
        # Lighthouse — DeepSeek API key
        # Paste your key BELOW these lines, on a single line, and save (e.g. sk-xxxxxxxx).
        # As soon as a key is added, Lighthouse's AI features appear on their own.
        # If you delete the key, the AI features are hidden completely.
        # Only your user account can read this file (permission 600).
        """)
        fm.createFile(atPath: keyFile.path, contents: template.data(using: .utf8), attributes: [.posixPermissions: 0o600])
    }

    func reloadKey() {
        guard let text = try? String(contentsOf: keyFile, encoding: .utf8) else {
            if isAvailable { isAvailable = false }
            key = nil
            return
        }
        let k = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        let valid = k.map { $0.count >= 20 && !$0.contains(" ") } ?? false
        let newKey = valid ? k : nil
        if key != newKey { key = newKey }
        if isAvailable != valid { isAvailable = valid }
        // Keep the file private even if the user re-created it with an editor.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: keyFile.path), let perm = attrs[.posixPermissions] as? NSNumber, perm.intValue != 0o600 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        }
    }

    struct AIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Raw chat call

    struct Completion: Sendable {
        var content: String?
        var toolCalls: [AIToolCall]
        var finishReason: String?
    }

    func complete(messages: [JSONValue], tools: [JSONValue]? = nil, json: Bool = false, temperature: Double = 0.2, maxTokens: Int = 4000) async throws -> Completion {
        guard let key else { throw AIError(message: String(localized: "DeepSeek API key not found.")) }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages),
            "temperature": .number(temperature),
            "max_tokens": .number(Double(maxTokens)),
            "stream": .bool(false),
        ]
        if json { body["response_format"] = ["type": "json_object"] }
        if let tools, !tools.isEmpty { body["tools"] = .array(tools); body["tool_choice"] = "auto" }
        var req = URLRequest(url: endpoint, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = JSONValue.object(body).compactString().data(using: .utf8)
        busy += 1
        defer { busy -= 1 }
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { lastError = String(localized: "Connection error: \(error.localizedDescription)"); throw AIError(message: lastError!) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg: String
            switch status {
            case 401: msg = String(localized: "The API key is invalid (401). Check the key file.")
            case 402: msg = String(localized: "Your DeepSeek account has no balance (402).")
            case 429: msg = String(localized: "Too many requests; wait a little and try again (429).")
            case 500, 502, 503: msg = String(localized: "DeepSeek servers are busy right now (\(status)). Try again a little later.")
            default: msg = String(localized: "DeepSeek error \(status): ") + String(decoding: data.prefix(300), as: UTF8.self)
            }
            lastError = msg
            throw AIError(message: msg)
        }
        guard let j = JSONValue.parse(data), let choice = j["choices"]?[0], let msg = choice["message"] else {
            throw AIError(message: String(localized: "The response could not be understood."))
        }
        if let u = j["usage"] {
            totalPromptTokens += u["prompt_tokens"]?.intValue ?? 0
            totalCompletionTokens += u["completion_tokens"]?.intValue ?? 0
        }
        var calls: [AIToolCall] = []
        for c in msg["tool_calls"]?.arrayValue ?? [] {
            calls.append(AIToolCall(id: c["id"]?.stringValue ?? UUID().uuidString, name: c["function"]?["name"]?.stringValue ?? "",
                                    arguments: c["function"]?["arguments"]?.stringValue ?? "{}"))
        }
        lastError = nil
        return Completion(content: msg["content"]?.stringValue, toolCalls: calls, finishReason: choice["finish_reason"]?.stringValue)
    }

    // MARK: Storage triage (names + hierarchy only, never contents)

    struct TriageInput: Sendable {
        var path: String
        var isDir: Bool
        var size: Int64
        var modified: Date?
        var accessed: Date?
        var owner: String?
        var hint: String?
    }

    static let triageSystem = String(localized: """
    You are the storage analyst of Lighthouse, a macOS system management app. You are only given file/folder PATHS, sizes and dates; never their contents, and you must not ask for them.
    For each item judge: how important it is for macOS or an app, what happens if it is deleted, whether it recreates itself, whether it may be the user's personal data.
    Return ONLY this JSON:
    {"items":[{"id":"<given id>","importance":0-100,"deletable":0-100,"verdict":"delete"|"review"|"keep","reason":"at most 2 short sentences in English; what it is and why","category":"cache|log|app data|system|personal|developer|download|backup|media|other"}],"summary":"overall assessment, 1-3 sentences"}
    Rules: importance = how important it is to keep; deletable = how safe and useful deleting it is (high when it is large and there is no risk).
    For system files (/System, /usr, /Library/Apple, Keychains, Mail/Messages/Photos libraries, iCloud Drive) say "keep" or "review". Never say "delete" for anything that may be a personal document/photo/video; say "review" and give the reason.
    If unsure, say "review". Where useful, give conditional advice such as "you can delete this if you don't use it". If the user left a note, it comes first.
    """)

    func triage(_ items: [TriageInput], note: String?) async throws -> (verdicts: [String: AIVerdict], summary: String?) {
        var verdicts: [String: AIVerdict] = [:]
        var summaries: [String] = []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        for chunkStart in stride(from: 0, to: items.count, by: 50) {
            let chunk = Array(items[chunkStart..<min(items.count, chunkStart + 50)])
            var list: [JSONValue] = []
            for (n, it) in chunk.enumerated() {
                var o: [String: JSONValue] = ["id": .string(String(n + 1)), "path": .string(AIPrivacy.path(it.path)), "type": .string(it.isDir ? String(localized: "folder") : String(localized: "file"))]
                o["size"] = .string(Fmt.bytes(it.size))
                if let m = it.modified { o["modified"] = .string(iso.string(from: m)) }
                if let a = it.accessed { o["last_used"] = .string(iso.string(from: a)) }
                if let ow = it.owner { o["owner_guess"] = .string(ow) }
                if let h = it.hint { o["local_hint"] = .string(h) }
                list.append(.object(o))
            }
            var user: [String: JSONValue] = ["items": .array(list)]
            if let note, !note.trimmingCharacters(in: .whitespaces).isEmpty { user["user_note"] = .string(note) }
            let userText = JSONValue.object(user).compactString()
            lastPayloadPreview = userText
            let c = try await complete(messages: [["role": "system", "content": .string(AIService.triageSystem)], ["role": "user", "content": .string(userText)]], json: true, maxTokens: 6000)
            guard let text = c.content, let j = JSONValue.parse(text) else { throw AIError(message: String(localized: "The AI response is not JSON.")) }
            for v in j["items"]?.arrayValue ?? [] {
                guard let idStr = v["id"]?.stringValue ?? v["id"]?.intValue.map(String.init), let idx = Int(idStr), idx >= 1, idx <= chunk.count else { continue }
                let verdict = AIVerdict(importance: v["importance"]?.intValue ?? 50, deletable: v["deletable"]?.intValue ?? 0,
                                        verdict: v["verdict"]?.stringValue ?? "review", reason: v["reason"]?.stringValue ?? "",
                                        category: v["category"]?.stringValue)
                verdicts[chunk[idx - 1].path] = verdict
            }
            if let s = j["summary"]?.stringValue { summaries.append(s) }
        }
        return (verdicts, summaries.isEmpty ? nil : summaries.joined(separator: " "))
    }

    // MARK: Generic explanation (process, connection, startup item, extension, device…)

    static let explainSystem = String(localized: """
    You are the expert helper of Lighthouse, a macOS monitoring app. The user is not technical; use plain, short English.
    You are given only metadata about one item (process, connection, domain, startup item, extension, device, app…).
    Explain what it is, why it runs/connects, how likely it is to be harmful, and what the user can do.
    You never act yourself; you only advise. Return ONLY this JSON:
    {"title":"short title","summary":"2-4 sentence explanation","risk":"low"|"medium"|"high","verdict":"one-sentence advice","points":["important detail", "..."],"actions":["a concrete step the user can take", "..."]}
    """)

    func explain(kind: String, facts: [String: String], note: String?) async throws -> AIExplanation {
        var o: [String: JSONValue] = ["kind": .string(kind)]
        var f: [String: JSONValue] = [:]
        for (k, v) in facts { f[k] = .string(AIPrivacy.text(v)) }
        o["facts"] = .object(f)
        if let note, !note.isEmpty { o["user_note"] = .string(note) }
        let text = JSONValue.object(o).compactString()
        lastPayloadPreview = text
        let c = try await complete(messages: [["role": "system", "content": .string(AIService.explainSystem)], ["role": "user", "content": .string(text)]], json: true, maxTokens: 1500)
        guard let t = c.content, let data = t.data(using: .utf8), let e = try? JSONDecoder().decode(AIExplanation.self, from: data) else {
            throw AIError(message: String(localized: "The AI response could not be understood."))
        }
        return e
    }

    func previewExplainPayload(kind: String, facts: [String: String], note: String?) -> String {
        var o: [String: JSONValue] = ["kind": .string(kind)]
        var f: [String: JSONValue] = [:]
        for (k, v) in facts { f[k] = .string(AIPrivacy.text(v)) }
        o["facts"] = .object(f)
        if let note, !note.isEmpty { o["user_note"] = .string(note) }
        return JSONValue.object(o).prettyString()
    }
}
