import Foundation
import LighthouseKit

/// The Analysis Lab's extra part of the AI data: what the file did on the lab's network and in the lab Mac's own log.
/// Metadata only: server names, request methods and paths without their query values, sizes, counts.
enum LabAI {
    static func payload(_ l: InstallLabInfo) -> JSONValue {
        var o: [String: JSONValue] = [
            "where": .string("a throwaway macOS virtual machine with a made-up, lived-in user; nothing reached the real Mac"),
            "internet": .string(l.internet == "fake" ? "fake_internet_every_server_answered_by_the_lab" : "real_internet_through_the_lab_logged"),
            "https": .string(l.https == "read" ? "read_with_the_labs_own_root_certificate" : "left_encrypted"),
            "watching": .string(l.watch == "detailed" ? "agent_inside_the_vm" : "nothing_inside_the_vm_disk_and_network_compared_afterwards"),
            "macos": .string(l.macOS),
            "bytes_sent": .string(Fmt.bytes(l.bytesOut)),
            "bytes_received": .string(Fmt.bytes(l.bytesIn)),
        ]
        if !l.timeJumps.isEmpty { o["clock_moved_forward_days"] = .array(l.timeJumps.map { .string(String(format: "%.2f", $0 / 86_400)) }) }
        o["servers"] = .array(l.hosts.sorted { $0.up + $0.down > $1.up + $1.down }.prefix(40).map { h in
            var a: [String: JSONValue] = ["host": .string(h.name), "ports": .array(h.ports.map { .num($0) }), "connections": .num(h.connections),
                                          "sent": .string(Fmt.bytes(h.up)), "received": .string(Fmt.bytes(h.down))]
            if let t = h.tls { a["tls"] = .string(t) }
            return .object(a)
        })
        if !l.http.isEmpty {
            o["web_requests"] = .array(l.http.prefix(60).map { r in
                var a: [String: JSONValue] = ["method": .string(r.method), "host": .string(r.host), "path": .string(pathOnly(r.path)), "https": .bool(r.tls)]
                if let s = r.status { a["status"] = .num(s) }
                if let b = r.requestBytes, b > 0 { a["sent_body"] = .string(Fmt.bytes(Int64(b))) }
                if let u = r.userAgent { a["user_agent"] = .string(String(u.prefix(120))) }
                return .object(a)
            })
            if l.http.count > 60 { o["web_requests_not_listed"] = .num(l.http.count - 60) }
        }
        if !l.executed.isEmpty {
            o["programs_that_ran"] = .array(l.executed.filter { !$0.hasPrefix("/System/") && !$0.hasPrefix("/usr/libexec/") }.prefix(40).map { .string(AIPrivacy.path($0)) })
        }
        if !l.dnsNames.isEmpty { o["names_looked_up"] = .array(l.dnsNames.prefix(60).map { .string($0) }) }
        if !l.refused.isEmpty {
            var byReason: [String: Int] = [:]
            for r in l.refused { byReason[r.reason, default: 0] += 1 }
            o["blocked_by_the_lab"] = .object(byReason.mapValues { .num($0) })
            o["blocked_targets"] = .array(Array(Set(l.refused.map(\.target))).sorted().prefix(20).map { .string($0) })
        }
        if !l.certificateRefusedBy.isEmpty { o["refused_the_labs_certificate"] = .array(l.certificateRefusedBy.prefix(20).map { .string($0) }) }
        if !l.userFiles.isEmpty {
            o["users_own_files_touched"] = .array(l.userFiles.map {
                ["folder": .string(AIPrivacy.path($0.path)), "created": .num($0.created), "changed": .num($0.modified), "deleted": .num($0.deleted)]
            })
        }
        if let sys = l.systemItems, !sys.isEmpty {
            // Kept out of the items by name only (Apple service names, com.apple folders): the AI may still judge them.
            o["kept_apart_as_macos_own_background_work_by_name"] = .array(sys.prefix(40).map {
                ["path": .string(AIPrivacy.path($0.path)), "status": .string($0.status.rawValue), "why": .string($0.reason)]
            })
        }
        if !l.guestEvents.isEmpty {
            var kinds: [String: Int] = [:]
            for e in l.guestEvents { kinds[e.kind, default: 0] += 1 }
            o["vm_log_events"] = .object(kinds.mapValues { .num($0) })
            let started = Array(Set(l.guestEvents.filter { $0.kind == "spawn" }.compactMap { spawnedName($0.text) })).sorted()
            if !started.isEmpty { o["programs_started"] = .array(started.prefix(30).map { .string($0) }) }
            let other = l.guestEvents.filter { $0.kind != "spawn" }.prefix(25).map { e -> JSONValue in
                ["kind": .string(e.kind), "process": .string(e.process), "text": .string(AIPrivacy.text(String(e.text.prefix(200))))]
            }
            if !other.isEmpty { o["vm_log_lines"] = .array(Array(other)) }
        }
        return .object(o)
    }

    /// A path without query values (`/api/x?id=…` → `/api/x?id`).
    static func pathOnly(_ p: String) -> String {
        guard let q = p.firstIndex(of: "?") else { return String(p.prefix(160)) }
        let keys = p[p.index(after: q)...].split(separator: "&").map { $0.split(separator: "=").first.map(String.init) ?? "" }
        return String((String(p[..<q]) + "?" + keys.joined(separator: "&")).prefix(160))
    }

    /// The program name in launchd's "Successfully spawned <label>[pid]" line.
    static func spawnedName(_ text: String) -> String? {
        guard let r = text.range(of: "Successfully spawned ") else { return nil }
        let rest = text[r.upperBound...]
        return rest.split(separator: "[").first.map { String($0).trimmingCharacters(in: .whitespaces) }
    }
}

extension AIService {
    static let labSystem = String(localized: """
    This installation ran in Lighthouse's Analysis Lab, a throwaway virtual Mac, so nothing of it is on the user's Mac yet: the user wants to know whether it is safe to install for real. analysis_lab adds what it did on the lab's network (servers, web requests, names looked up, what the lab blocked: mail servers, the local network, too many new addresses) and lines of the lab Mac's own log. Watch for: sending the user's files or data out (large uploads, requests right after touching Documents/Desktop/Pictures), contacting many unknown servers, refusing the lab's certificate (it hides what it sends), trying the local network or mail servers, programs that start later (after the clock was moved forward), deleting or encrypting the user's own files. Changes in the made-up user's folders were made by this file (nothing else ran). In "verdict" say plainly whether to install it on the real Mac.
    """)
}
