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
        if full.count >= 3 { s = s.replacingOccurrences(of: full, with: "<kullanıcı>") }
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
        let template = """
        # Watchtower — DeepSeek API anahtarı
        # Anahtarınızı bu satırların ALTINA, tek satır olarak yapıştırın ve kaydedin (ör. sk-xxxxxxxx).
        # Anahtar eklendiği anda Watchtower'daki yapay zeka özellikleri kendiliğinden görünür.
        # Anahtarı silerseniz yapay zeka özellikleri tamamen gizlenir.
        # Bu dosya yalnızca sizin kullanıcı hesabınız tarafından okunabilir (izin 600).

        """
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
        guard let key else { throw AIError(message: "DeepSeek API anahtarı bulunamadı.") }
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
        catch { lastError = "Bağlantı hatası: \(error.localizedDescription)"; throw AIError(message: lastError!) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg: String
            switch status {
            case 401: msg = "API anahtarı geçersiz (401). Anahtar dosyasını kontrol edin."
            case 402: msg = "DeepSeek hesabınızda bakiye yok (402)."
            case 429: msg = "Çok fazla istek gönderildi; biraz bekleyip tekrar deneyin (429)."
            case 500, 502, 503: msg = "DeepSeek sunucuları şu anda yoğun (\(status)). Biraz sonra tekrar deneyin."
            default: msg = "DeepSeek hatası \(status): " + String(decoding: data.prefix(300), as: UTF8.self)
            }
            lastError = msg
            throw AIError(message: msg)
        }
        guard let j = JSONValue.parse(data), let choice = j["choices"]?[0], let msg = choice["message"] else {
            throw AIError(message: "Yanıt anlaşılamadı.")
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

    static let triageSystem = """
    Sen Watchtower adlı macOS sistem yönetim uygulamasının depolama analistisin. Sana yalnızca dosya/klasör YOLLARI, boyutları ve tarihleri verilir; içerikleri asla verilmez ve istememelisin.
    Her öğe için şunu değerlendir: macOS veya bir uygulama için ne kadar önemli, silinirse ne olur, kendini yeniden oluşturur mu, kullanıcının kişisel verisi olabilir mi.
    YALNIZCA şu JSON'u döndür:
    {"items":[{"id":"<verilen id>","importance":0-100,"deletable":0-100,"verdict":"sil"|"incele"|"koru","reason":"en fazla 2 kısa Türkçe cümle; ne olduğu ve neden","category":"önbellek|günlük|uygulama verisi|sistem|kişisel|geliştirici|indirme|yedek|medya|diğer"}],"summary":"genel değerlendirme, 1-3 cümle"}
    Kurallar: importance = tutmanın önemi; deletable = silmenin güvenli ve faydalı olma derecesi (boyut büyükse ve risk yoksa yüksek).
    Sistem dosyaları (/System, /usr, /Library/Apple, Keychains, Mail/Messages/Photos kütüphaneleri, iCloud Drive) için "koru" veya "incele" de. Kişisel belge/fotoğraf/video olabilecek şeylere asla "sil" deme; "incele" de ve nedenini yaz.
    Emin değilsen "incele" de. Gerekirse "şunu kullanmıyorsanız silebilirsiniz" gibi koşullu öneriler yaz. Kullanıcının notu varsa ona öncelik ver.
    """

    func triage(_ items: [TriageInput], note: String?) async throws -> (verdicts: [String: AIVerdict], summary: String?) {
        var verdicts: [String: AIVerdict] = [:]
        var summaries: [String] = []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        for chunkStart in stride(from: 0, to: items.count, by: 50) {
            let chunk = Array(items[chunkStart..<min(items.count, chunkStart + 50)])
            var list: [JSONValue] = []
            for (n, it) in chunk.enumerated() {
                var o: [String: JSONValue] = ["id": .string(String(n + 1)), "path": .string(AIPrivacy.path(it.path)), "type": .string(it.isDir ? "klasör" : "dosya")]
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
            guard let text = c.content, let j = JSONValue.parse(text) else { throw AIError(message: "Yapay zeka yanıtı JSON değil.") }
            for v in j["items"]?.arrayValue ?? [] {
                guard let idStr = v["id"]?.stringValue ?? v["id"]?.intValue.map(String.init), let idx = Int(idStr), idx >= 1, idx <= chunk.count else { continue }
                let verdict = AIVerdict(importance: v["importance"]?.intValue ?? 50, deletable: v["deletable"]?.intValue ?? 0,
                                        verdict: v["verdict"]?.stringValue ?? "incele", reason: v["reason"]?.stringValue ?? "",
                                        category: v["category"]?.stringValue)
                verdicts[chunk[idx - 1].path] = verdict
            }
            if let s = j["summary"]?.stringValue { summaries.append(s) }
        }
        return (verdicts, summaries.isEmpty ? nil : summaries.joined(separator: " "))
    }

    // MARK: Generic explanation (process, connection, startup item, extension, device…)

    static let explainSystem = """
    Sen Watchtower adlı macOS izleme uygulamasının uzman yardımcısısın. Kullanıcı teknik değil; sade ve kısa Türkçe kullan.
    Sana bir öğe (süreç, bağlantı, alan adı, başlangıç öğesi, uzantı, cihaz, uygulama…) hakkında yalnızca meta veriler verilir.
    Ne olduğunu, neden çalıştığını/bağlandığını, zararlı olma ihtimalini ve kullanıcının ne yapabileceğini açıkla.
    Hiçbir işlemi kendin yapmazsın; yalnızca öneri verirsin. YALNIZCA şu JSON'u döndür:
    {"title":"kısa başlık","summary":"2-4 cümle açıklama","risk":"düşük"|"orta"|"yüksek","verdict":"tek cümlelik öneri","points":["önemli ayrıntı", "..."],"actions":["kullanıcının yapabileceği somut adım", "..."]}
    """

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
            throw AIError(message: "Yapay zeka yanıtı anlaşılamadı.")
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
