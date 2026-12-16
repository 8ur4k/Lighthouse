import Foundation
import WatchtowerKit

/// "Ask AI" about a whole install report: is what it did normal for this kind of app, is anything suspicious?
/// Only metadata goes out (paths with the home folder as ~, kinds, sizes, process and server names, signatures, launch
/// item programs). Terminal file lines are file contents: only their count is sent.
extension InstallDetective {
    nonisolated static let aiItemLimit = 160

    /// The data sent to the AI and the id → path map for the items it may point at.
    nonisolated static func aiPayload(_ r: InstallReport, note: String?) -> (JSONValue, [String: String]) {
        var ids: [String: String] = [:]
        let iso = ISO8601DateFormatter()
        func days(_ d: Date) -> String { String(format: "%.1f", d.timeIntervalSince(r.ended ?? r.started) / 86_400) }
        var o: [String: JSONValue] = [
            "title": .string(AIPrivacy.text(r.title)),
            "trigger": .string(r.trigger.rawValue),
            "started": .string(iso.string(from: r.started)),
            "duration_seconds": .num(Int(r.duration)),
            "file_operations": .num(r.eventCount),
            "live_file_trace": .bool(!r.fileWatchMissing),
        ]
        if r.trace == "endpointSecurity" {
            o["process_tracing"] = .string("endpoint_security_exact" + ((r.traceLost ?? 0) + (r.traceCapped ?? 0) > 0 ? "_some_events_missed" : "_nothing_missed"))
        }
        if let u = r.unrelated, !u.isEmpty {
            // Proven by the process tree to be other, already installed software: only how many and whose.
            o["other_software_changes"] = ["items": .num(u.count),
                                           "by": .array(Array(Set(u.map { $0.owner.display })).sorted().prefix(10).map { .string(AIPrivacy.text($0)) })]
        }
        o["apps"] = .array(r.subjects.map { s in
            var a: [String: JSONValue] = ["name": .string(s.name), "path": .string(AIPrivacy.path(s.path)), "size": .string(Fmt.bytes(s.size))]
            if let b = s.bundleID { a["bundle_id"] = .string(b) }
            if let v = s.version { a["version"] = .string(v) }
            if let g = s.signer { a["code_signature"] = .string(g) }
            return .object(a)
        })
        let sorted = r.items.filter { $0.category != .temp }.sorted { a, b in
            if a.category.risk != b.category.risk { return a.category.risk > b.category.risk }
            return a.size > b.size
        }
        var list: [JSONValue] = []
        for (n, it) in sorted.prefix(aiItemLimit).enumerated() {
            let id = "i\(n + 1)"
            ids[id] = it.path
            var a: [String: JSONValue] = ["id": .string(id), "path": .string(AIPrivacy.path(it.path)), "kind": .string(it.category.rawValue),
                                          "status": .string(it.replaced == true ? "replaced" : it.status.rawValue), "size": .string(Fmt.bytes(it.size))]
            if !it.processes.isEmpty { a["written_by"] = .array(it.processes.prefix(5).map { .string($0) }) }
            if let w = it.writers, !w.isEmpty {
                a["writer_signers"] = .array(Array(Set(w.map { $0.apple == true ? "Apple" : ($0.team ?? "unsigned or ad-hoc") })).sorted().map { .string($0) })
            }
            if let origin = it.origin { a["origin"] = .string(origin == .install ? "installation_process_tree" : "apple_tool_not_linked") }
            else if it.existedBefore && it.status != .deleted && r.lab == nil { a["writer_unknown"] = .bool(true) }
            if let d = it.detail { a["detail"] = .string(AIPrivacy.text(d)) }
            if it.later == true { a["appeared_after_install_days"] = .string(days(it.firstSeen)) }
            if let t = it.laterTouches, t > 0 { a["changes_after_install"] = .num(t) }
            if it.removedAt != nil { a["removed_by_user"] = .bool(true) }
            list.append(.object(a))
        }
        o["items"] = .array(list)
        if sorted.count > aiItemLimit { o["items_not_listed"] = .num(sorted.count - aiItemLimit) }
        if !r.loginItems.isEmpty {
            o["background_items_registered"] = .array(r.loginItems.map { ["name": .string(AIPrivacy.text($0.name)), "detail": .string(AIPrivacy.text($0.detail))] })
        }
        if !r.shellChanges.isEmpty {
            o["terminal_startup_files_changed"] = .array(r.shellChanges.map {
                ["file": .string(AIPrivacy.path($0.path)), "lines_added": .num($0.added.count), "lines_removed": .num($0.removed.count)]
            })
        }
        if !r.hosts.isEmpty {
            o["servers_contacted"] = .array(r.hosts.sorted { $0.bytes > $1.bytes }.prefix(40).map {
                ["host": .string($0.host), "process": .string($0.process), "bytes": .string(Fmt.bytes($0.bytes))]
            })
        }
        if !r.receipts.isEmpty {
            o["installer_packages"] = .array(r.receipts.map { ["id": .string($0.id), "version": .str($0.version), "files": .num($0.files)] })
        }
        let topProcs = r.processes.sorted { $0.value > $1.value }.prefix(15)
        if !topProcs.isEmpty { o["processes_that_wrote_files"] = .object(Dictionary(uniqueKeysWithValues: topProcs.map { ($0.key, JSONValue.num($0.value)) })) }
        if !r.laterChanges.isEmpty {
            o["after_install"] = .array(r.laterChanges.suffix(60).map {
                ["days_after": .string(days($0.t)), "what": .string($0.reason.rawValue), "path": .string(AIPrivacy.path($0.path)),
                 "kind": .string($0.category.rawValue), "times": .num($0.count)]
            })
        }
        if let lab = r.lab { o["analysis_lab"] = LabAI.payload(lab) }
        if let note, !note.trimmingCharacters(in: .whitespaces).isEmpty { o["user_note"] = .string(note) }
        return (.object(o), ids)
    }

    func askAI(_ id: UUID, note: String?) async throws {
        guard let r = reports.first(where: { $0.id == id }) else { return }
        aiReviewing.insert(id)
        defer { aiReviewing.remove(id) }
        let (payload, ids) = Self.aiPayload(r, note: note)
        let review = try await app.ai.reviewInstall(payload, ids: ids)
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].aiReview = review
        save(reports[i])
    }
}

extension AIService {
    static let installSystem = String(localized: """
    You are the security analyst of Watchtower, a macOS monitoring app. The user is not technical; write plain, short English.
    You get only metadata of what one installation did on a Mac, never file contents: the app (name, bundle id, version, code signature), every place it added, replaced, changed or deleted (path, kind, status, size, which processes wrote there, what a background item runs), background items it registered, Terminal start-up files it changed (line counts only), servers contacted, installer packages, and what it did in the days after the installation.
    Judge whether this is normal for this kind of app, and point out anything suspicious, for example: starting at login or as a root service without a clear reason, privileged helpers, system extensions, Terminal start-up file changes, changes to system settings or to other apps' files, deleting things it did not create, a missing or ad-hoc signature, unexpected servers, new background items or changes long after the installation. Many of these are normal for some apps (an updater, a VPN, a driver): say so when it fits. An item marked writer_unknown changed while the recording ran, but no process of the installation was seen writing it: it may be unrelated (another app updating itself at the same time), so say that instead of blaming the installation. origin installation_process_tree means the writer was proven to be the installer, the new app or a program they started; apple_tool_not_linked means only Apple's own tools (Finder, cp, cfprefsd) wrote it. other_software_changes were made by other, already installed apps at the same time and are not part of this installation: never count them against it. Never claim certainty; you never act yourself, you only advise.
    Return ONLY this JSON:
    {"title":"short title","summary":"2-4 sentences","risk":"low"|"medium"|"high","verdict":"one-sentence advice","points":["what looks normal or worth knowing", "..."],"suspicious":[{"id":"<item id from the data>","reason":"why, 1-2 short sentences","risk":"low"|"medium"|"high"}],"actions":["a concrete step the user can take", "..."]}
    "suspicious" lists only items given in the data, by their id; leave it empty when nothing is suspicious. If the user left a note, take it into account first.
    """)

    func reviewInstall(_ payload: JSONValue, ids: [String: String], lab: Bool = false) async throws -> InstallAIReview {
        let text = payload.compactString()
        lastPayloadPreview = text
        let system = lab ? AIService.installSystem + "\n" + AIService.labSystem : AIService.installSystem
        let c = try await complete(messages: [["role": "system", "content": .string(system)], ["role": "user", "content": .string(text)]],
                                   json: true, maxTokens: 3000)
        guard let t = c.content, let j = JSONValue.parse(t) else { throw AIError(message: String(localized: "The AI response could not be understood.")) }
        let result = AIExplanation(title: j["title"]?.stringValue ?? String(localized: "Installation review"), summary: j["summary"]?.stringValue ?? "",
                                   risk: j["risk"]?.stringValue, verdict: j["verdict"]?.stringValue,
                                   points: j["points"]?.arrayValue?.compactMap(\.stringValue), actions: j["actions"]?.arrayValue?.compactMap(\.stringValue))
        var flagged: [InstallAIFlag] = []
        for f in j["suspicious"]?.arrayValue ?? [] {
            guard let id = f["id"]?.stringValue, let path = ids[id] else { continue }
            let risk = (f["risk"]?.stringValue ?? "medium").lowercased()
            flagged.append(InstallAIFlag(path: path, reason: f["reason"]?.stringValue ?? "", risk: ["low", "medium", "high"].contains(risk) ? risk : "medium"))
        }
        return InstallAIReview(date: Date(), result: result, flagged: flagged)
    }
}
