import Foundation
import SwiftUI
import CryptoKit

/// What a module really did since it was added, kept in `ModuleData/<id>/trust.json` (the trust card). Counted by
/// Lighthouse itself, never reported by the module.
struct ModuleTrustRecord: Codable, Equatable {
    var since = Date()
    var lastSeen: Date?
    var runSeconds: Double = 0
    var requests = 0
    var blocked = 0
    var bytesOut: Int64 = 0
    var bytesIn: Int64 = 0
    var notifications = 0
    var codeRunBlocked = 0
    var cpuNanos: UInt64 = 0
    var workerCPUNanos: UInt64 = 0
    var workerPeakMemory: UInt64 = 0
    var storageBytes: Int64 = 0
    var hosts: [String: HostStat] = [:]

    /// This record plus what the running session counted so far.
    func adding(_ c: ModuleCounters, seconds: Double) -> ModuleTrustRecord {
        var r = self
        r.runSeconds += seconds
        r.requests += c.requests
        r.blocked += c.blocked
        r.bytesOut += c.bytesOut
        r.bytesIn += c.bytesIn
        r.notifications += c.notifications
        r.codeRunBlocked += c.codeRunBlocked
        r.cpuNanos &+= c.cpuNanos
        r.workerCPUNanos &+= c.workerCPUNanos
        r.workerPeakMemory = max(r.workerPeakMemory, c.workerPeakMemory)
        if c.storageBytes > 0 || seconds > 0 { r.storageBytes = c.storageBytes }
        for (h, s) in c.hostStats {
            var t = r.hosts[h] ?? HostStat()
            t.requests += s.requests
            t.blocked += s.blocked
            t.bytesOut += s.bytesOut
            t.bytesIn += s.bytesIn
            t.last = s.last ?? t.last
            r.hosts[h] = t
        }
        r.lastSeen = Date()
        return r
    }

    /// Average share of one core (JavaScript + program) while it ran.
    var averageCPU: Double {
        runSeconds > 30 ? Double(cpuNanos &+ workerCPUNanos) / 1e9 / runSeconds * 100 : 0
    }

    static func url(_ id: String) -> URL { UserModuleStore.dataRoot.appendingPathComponent(id).appendingPathComponent("trust.json") }

    static func load(_ id: String) -> ModuleTrustRecord {
        guard let d = try? Data(contentsOf: url(id)) else { return ModuleTrustRecord() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(ModuleTrustRecord.self, from: d)) ?? ModuleTrustRecord()
    }

    func save(_ id: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.url(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.url(id), options: .atomic)
    }
}

// MARK: - AI code review

/// An AI's reading of a module's own code, against the risks the owner cares about.
struct ModuleReview: Codable, Equatable {
    enum Risk: String, Codable { case low, medium, high }
    struct Finding: Codable, Equatable, Identifiable {
        var id: String { file + ":" + String(line ?? 0) + text }
        var file: String
        var line: Int?
        /// send_out | run_received | delete | accumulate | resources | other
        var category: String
        var severity: Risk
        var text: String
    }
    var date = Date()
    var reviewer: String
    var risk: Risk
    var summary: String
    var findings: [Finding]
    /// Hash of the reviewed code: a change makes the review "older than the code".
    var codeHash: String

    static func url(_ id: String) -> URL { UserModuleStore.dataRoot.appendingPathComponent(id).appendingPathComponent("review.json") }

    static func load(_ id: String) -> ModuleReview? {
        guard let d = try? Data(contentsOf: url(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ModuleReview.self, from: d)
    }

    func save(_ id: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(self) else { return }
        try? FileManager.default.createDirectory(at: Self.url(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: Self.url(id), options: .atomic)
    }

    static func categoryTitle(_ c: String) -> String {
        switch c {
        case "send_out": return String(localized: "Sends data out")
        case "run_received": return String(localized: "Runs what it receives")
        case "delete": return String(localized: "Deletes")
        case "accumulate": return String(localized: "Collects data")
        case "resources": return String(localized: "Uses resources")
        default: return String(localized: "Other")
        }
    }
}

/// The module's own code as it would be sent for a review: module.json, JavaScript, native Swift. Nothing else.
enum ModuleCode {
    struct File { var path: String; var text: String }
    static let limit = 400_000

    static func collect(_ folder: URL) -> (files: [File], bytes: Int, hash: String, truncated: Bool) {
        var out: [File] = []
        var total = 0
        var truncated = false
        for f in ModuleFiles.list(folder) {
            let ext = (f.path as NSString).pathExtension.lowercased()
            guard f.path == ModuleManifest.fileName || ["js", "mjs", "cjs"].contains(ext) || (ext == "swift" && f.path.hasPrefix("native/")),
                  !f.path.hasPrefix(".build/") else { continue }
            guard let text = try? String(contentsOf: folder.appendingPathComponent(f.path), encoding: .utf8) else { continue }
            if total + text.utf8.count > limit { truncated = true; continue }
            total += text.utf8.count
            out.append(File(path: f.path, text: text))
        }
        var h = SHA256()
        for f in out { h.update(data: Data(f.path.utf8)); h.update(data: Data(f.text.utf8)) }
        return (out, total, h.finalize().map { String(format: "%02x", $0) }.joined(), truncated)
    }

    /// Numbered lines, so findings can name a line.
    static func numbered(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .map { String(format: "%4d  ", $0.offset + 1) + $0.element }.joined(separator: "\n")
    }

    /// What the reviewer is asked to judge: the owner's risk focus (asking for permissions is not a threat by itself).
    static var reviewBrief: String {
        String("""
        You review a Lighthouse module: a small program that runs inside Lighthouse, a macOS system app. Its JavaScript runs \
        in a sandbox with only the permissions in module.json (lh.fetch reaches only the listed hosts over HTTPS; eval and \
        new Function are blocked). A native part (native/*.swift) is NOT sandboxed: it can do anything the user can.
        Judge what the code really does, against these risks only:
        1. send_out: sending data out (what data, to where; personal data or anything beyond what the description says).
        2. run_received: receiving data or code from outside and acting on it (running downloaded code, commands or scripts, \
        loading plugins, remote control).
        3. delete: deleting or overwriting files or data that are not its own.
        4. accumulate: collecting and keeping data (what, how much, for how long).
        5. resources: excessive CPU, memory, energy or disk use (tight loops, very frequent timers, unbounded growth).
        Asking for many permissions (even Full Disk Access) is NOT a threat by itself; only what the code does with them counts.
        Do not invent problems: say "low" when the code is harmless, and point to file and line for every finding.
        """)
    }

    static var answerFormat: String {
        let lang = LiveLanguage.code == "tr" ? "Turkish" : "English"
        return "Answer ONLY with JSON: {\"risk\":\"low|medium|high\",\"summary\":\"2-4 sentences in \(lang) for a non-technical user\",\"findings\":[{\"file\":\"main.js\",\"line\":12,\"category\":\"send_out|run_received|delete|accumulate|resources|other\",\"severity\":\"low|medium|high\",\"text\":\"one or two sentences in \(lang)\"}]}"
    }

    static func payload(name: String, manifest: ModuleManifest, files: [File]) -> String {
        var s = "Module: \(name) (\(manifest.id) \(manifest.version))\nDescription: \(manifest.description ?? "-")\n\n"
        for f in files { s += "=== \(f.path) ===\n" + numbered(f.text) + "\n\n" }
        return s
    }
}

extension AIService {
    /// DeepSeek reads the module's own code (the user confirmed sending it) and answers in `ModuleReview` form.
    func reviewModule(name: String, manifest: ModuleManifest, folder: URL) async throws -> ModuleReview {
        let code = ModuleCode.collect(folder)
        let c = try await complete(messages: [
            ["role": "system", "content": .string(ModuleCode.reviewBrief + "\n" + ModuleCode.answerFormat)],
            ["role": "user", "content": .string(ModuleCode.payload(name: name, manifest: manifest, files: code.files))],
        ], json: true, temperature: 0.1, maxTokens: 3000)
        guard let t = c.content, let r = ModuleReview.parse(t, reviewer: "DeepSeek", hash: code.hash) else {
            throw AIError(message: String(localized: "The AI response could not be understood."))
        }
        return r
    }
}

extension ModuleReview {
    static func parse(_ text: String, reviewer: String, hash: String) -> ModuleReview? {
        guard let j = JSONValue.parse(text) ?? JSONValue.parse(String(text.drop { $0 != "{" })) else { return nil }
        return from(j, reviewer: reviewer, hash: hash)
    }

    static func from(_ j: JSONValue, reviewer: String, hash: String) -> ModuleReview? {
        guard let risk = j["risk"]?.stringValue.flatMap({ Risk(rawValue: $0.lowercased()) }) else { return nil }
        let findings: [Finding] = (j["findings"]?.arrayValue ?? []).prefix(40).compactMap { f in
            guard let text = f["text"]?.stringValue else { return nil }
            return Finding(file: f["file"]?.stringValue ?? "?", line: f["line"]?.intValue, category: f["category"]?.stringValue ?? "other",
                           severity: f["severity"]?.stringValue.flatMap { Risk(rawValue: $0.lowercased()) } ?? .low, text: String(text.prefix(600)))
        }
        return ModuleReview(reviewer: reviewer, risk: risk, summary: String((j["summary"]?.stringValue ?? "").prefix(1500)), findings: findings, codeHash: hash)
    }
}
