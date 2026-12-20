import Foundation
import AppKit
import LighthouseKit

/// Follows installed apps for some days after their report is finished: something harmless at install time may do
/// its real work later (a background item on day three, a line in .zshrc…).
///
/// Cost: one FSEvents stream over the install places (no root, no fs_usage), filtered on a background queue; only
/// matches reach the main thread. FSEvents does not say which process wrote a file, so a change counts for a report
/// only when it is plainly the app's: inside an item the install added, a new item named after the app (bundle id or
/// name), or a new launch item that runs the app's files. A change elsewhere cannot be tied to the app this way; for
/// that a new recording ("Record While It Runs") traces every process.
final class InstallFollowUp: @unchecked Sendable {
    struct Target: Sendable {
        var report: UUID
        /// Items the install added (key → kind).
        var own: [String: InstallCategory]
        /// Paths whose files a new launch item may run (app bundles and other added items).
        var programRoots: [String]
        /// Lowercased bundle ids and app names (≥ 4 letters) a new item's name is matched against.
        var tokens: [String]
    }

    struct Hit: Sendable {
        var report: UUID
        var change: InstallLaterChange
        var newItem: Bool
    }

    private let queue = DispatchQueue(label: "wt.installs.follow", qos: .utility)
    private var stream: InstallFSEvents?
    private var targets: [Target] = []
    private var ownIndex: [String: [Int]] = [:]
    private var reported: Set<String> = []
    /// Called on the main queue.
    var onHits: (([Hit]) -> Void)?

    func update(_ t: [Target]) {
        queue.async {
            self.targets = t
            self.ownIndex = [:]
            for (i, tg) in t.enumerated() { for k in tg.own.keys { self.ownIndex[k, default: []].append(i) } }
            if t.isEmpty {
                self.stream?.stop()
                self.stream = nil
                self.reported = []
            } else if self.stream == nil {
                let s = InstallFSEvents(queue: self.queue, latency: 3) { [weak self] evs in self?.process(evs) }
                s.start()
                self.stream = s
            }
        }
    }

    func stop() { update([]) }

    private func process(_ events: [FSActivityEvent]) {
        guard !targets.isEmpty else { return }
        let hits = Self.match(events, targets: targets, ownIndex: ownIndex, reported: &reported)
        guard !hits.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.onHits?(hits) }
    }

    /// Which events belong to which followed report (pure; `reported` keeps new items from counting twice).
    static func match(_ events: [FSActivityEvent], targets: [Target], ownIndex: [String: [Int]], reported: inout Set<String>) -> [Hit] {
        let ownData = InstallPaths.normalize(WT.userDataDir.path)
        let recent = Date().addingTimeInterval(-600)
        var hits: [Hit] = []
        for e in events {
            let path = InstallPaths.normalize(e.path)
            guard path.hasPrefix("/"), !path.hasPrefix(ownData), !InstallPaths.isNoise(path) else { continue }
            let (key, category, _) = InstallPaths.classify(path)
            guard category != .temp else { continue }
            if let idxs = ownIndex[key] {
                let gone = FSUsageOp.isDelete(e.op) && path == key && !InstallPaths.exists(key)
                let reason: InstallLaterReason = gone ? .ownItemDeleted
                    : (category == .launchAgent || category == .launchDaemon) ? .ownLaunchItemChanged
                    : (category == .app && key.hasSuffix(".app")) ? .appChanged : .ownItemChanged
                for i in idxs {
                    hits.append(Hit(report: targets[i].report, change: InstallLaterChange(t: e.time, path: path, item: key, op: e.op,
                                                                                            category: category, reason: reason), newItem: false))
                }
                continue
            }
            // Something new directly in an install place, born just now.
            guard category != .other, category != .receipt, !reported.contains(key), InstallPaths.isUnderSnapshotRoot(key),
                  InstallPaths.exists(key), InstallPaths.birth(key) > recent else { continue }
            let name = (key as NSString).lastPathComponent.lowercased()
            var program: String?
            if (category == .launchAgent || category == .launchDaemon) && key.hasSuffix(".plist") { program = launchProgram(key) }
            for tg in targets {
                guard let runsApp = claims(name: name, program: program, target: tg) else { continue }
                reported.insert(key)
                hits.append(Hit(report: tg.report, change: InstallLaterChange(t: e.time, path: key, item: key, op: "creat", category: category,
                                                                            reason: runsApp ? .newLaunchItemRunsApp : .newItemNamed), newItem: true))
                break
            }
        }
        return hits
    }

    /// Whether a Terminal line points at the app: its name / bundle id, or one of its files written in any of the
    /// usual ways (`~/…`, `$HOME/…`, `${HOME}/…`, quoted or with escaped spaces), or the name of a hidden or
    /// distinctive folder it added (`.com.apple.spotlight-helper`).
    static func shellLineMentions(_ line: String, target tg: Target) -> Bool {
        let home = InstallPaths.home.lowercased()
        var l = line.lowercased().replacingOccurrences(of: "\\ ", with: " ")
        for v in ["${home}", "$home", "\"$home\""] { l = l.replacingOccurrences(of: v, with: home) }
        l = l.replacingOccurrences(of: "~/", with: home + "/")
        if tg.tokens.contains(where: { l.contains($0) }) { return true }
        let paths = Set(tg.own.keys.map { $0.lowercased() } + tg.programRoots.map { $0.lowercased() })
        if paths.contains(where: { l.contains($0) }) { return true }
        // A distinctive folder name alone ("cd .com.apple.spotlight-helper", a relative path).
        let names = paths.map { ($0 as NSString).lastPathComponent }.filter { $0.count >= 8 && ($0.hasPrefix(".") || $0.contains("-") || $0.contains(".")) }
        return names.contains { l.contains($0) }
    }

    /// Whether a new item belongs to the followed app: nil = no, true = a launch item running its files, false = named after it.
    /// An Apple-looking name hides nothing when the item runs the app's own files (a disguise, not Apple's item).
    static func claims(name: String, program: String?, target tg: Target) -> Bool? {
        if let p = program, tg.programRoots.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { return true }
        if !name.hasPrefix("com.apple."), tg.tokens.contains(where: { name.contains($0) }) { return false }
        return nil
    }

    static func launchProgram(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path),
              let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        return (pl["Program"] as? String) ?? (pl["ProgramArguments"] as? [String])?.first ?? (pl["BundleProgram"] as? String)
    }

    /// What a report's app is recognised by.
    static func target(for r: InstallReport) -> Target {
        var own: [String: InstallCategory] = [:]
        for it in r.items where it.status == .created && it.category != .temp && it.removedAt == nil && it.path.hasPrefix("/") {
            own[it.path] = it.category
        }
        var tokens = Set<String>()
        for s in r.subjects {
            if let id = s.bundleID?.lowercased(), id.count >= 6 { tokens.insert(id) }
            let n = s.name.lowercased()
            if n.count >= 4 { tokens.insert(n); tokens.insert(n.replacingOccurrences(of: " ", with: "")) }
        }
        let roots = r.subjects.map(\.path) + own.filter { $0.value == .app || $0.value == .helperTool || $0.value == .support || $0.value == .cli }.map(\.key)
        return Target(report: r.id, own: own, programRoots: roots, tokens: tokens.filter { $0.count >= 4 }.sorted())
    }
}

extension InstallDetective {
    /// Days a finished report keeps following its app (0 = off).
    static let followChoices = [0, 3, 7, 14, 30]

    /// Re-reads which reports are being followed (after a report, a delete, an uninstall, a setting change).
    func refreshFollowUp() {
        guard !WT.isDemo else { return }
        // A removed Install Detective module follows nothing.
        let following = active ? reports.filter { $0.isFollowing && $0.id != live?.id } : []
        followedIDs = Set(following.map(\.id))
        followUp.onHits = { [weak self] hits in MainActor.assumeIsolated { SelfMeter.measure("installs") { self?.applyLater(hits) } } }
        followUp.update(following.map { InstallFollowUp.target(for: $0) })
        if following.isEmpty {
            followTimer?.invalidate()
            followTimer = nil
            shellSeen = [:]
        } else if followTimer == nil {
            for f in InstallPaths.shellFiles { shellSeen[f] = Self.readShell(f) }
            let t = Timer(timeInterval: 60, repeats: true) { _ in
                MainActor.assumeIsolated { SelfMeter.measure("installs") { AppModel.shared.installs.followTick() } }
            }
            RunLoop.main.add(t, forMode: .common)
            followTimer = t
        }
    }

    func followTick() {
        // Terminal start-up files: lines added that name the app or its files.
        // A removed Install Detective module follows nothing.
        let following = active ? reports.filter { $0.isFollowing && $0.id != live?.id } : []
        for f in InstallPaths.shellFiles {
            let now = Self.readShell(f)
            let old = shellSeen[f] ?? nil
            guard now != old else { continue }
            shellSeen[f] = now
            let diff = (now ?? "").components(separatedBy: "\n").difference(from: (old ?? "").components(separatedBy: "\n"))
            var added: [String] = [], removed: [String] = []
            for c in diff {
                switch c {
                case .insert(_, let l, _): if !l.trimmingCharacters(in: .whitespaces).isEmpty { added.append(l) }
                case .remove(_, let l, _): if !l.trimmingCharacters(in: .whitespaces).isEmpty { removed.append(l) }
                }
            }
            for r in following {
                let tg = InstallFollowUp.target(for: r)
                guard added.contains(where: { InstallFollowUp.shellLineMentions($0, target: tg) }) else { continue }
                guard let i = reports.firstIndex(where: { $0.id == r.id }) else { continue }
                if let ci = reports[i].shellChanges.firstIndex(where: { $0.path == f }) {
                    reports[i].shellChanges[ci].added += added
                    reports[i].shellChanges[ci].removed += removed
                    reports[i].shellChanges[ci].restoredAt = nil
                } else {
                    reports[i].shellChanges.append(InstallShellChange(path: f, added: added, removed: removed, before: old))
                }
                applyLater([InstallFollowUp.Hit(report: r.id, change: InstallLaterChange(t: Date(), path: f, item: f, op: "write", category: .shell,
                                                                                       reason: .shellMentions), newItem: false)])
            }
        }
        // Windows that ran out.
        if Set(following.map(\.id)) != followedIDs { refreshFollowUp() }
        for id in laterDirty { if let r = reports.first(where: { $0.id == id }) { save(r) } }
        laterDirty = []
    }

    nonisolated static func readShell(_ f: String) -> String? {
        guard let d = FileManager.default.contents(atPath: f), d.count < 200_000 else { return nil }
        return String(data: d, encoding: .utf8)
    }

    func applyLater(_ hits: [InstallFollowUp.Hit]) {
        var newItems = false
        for (id, group) in Dictionary(grouping: hits, by: \.report) {
            guard id != live?.id, let i = reports.firstIndex(where: { $0.id == id }), reports[i].isFollowing else { continue }
            var r = reports[i]
            var later = r.later ?? []
            for h in group {
                let c = h.change
                if h.newItem {
                    guard !r.items.contains(where: { $0.path == c.item }) else { continue }
                    var it = InstallItem(path: c.item, category: c.category, status: .created, size: InstallPaths.size(of: c.item), touches: 1,
                                         processes: [], firstSeen: c.t, lastSeen: c.t)
                    it.later = true
                    if c.category == .launchAgent || c.category == .launchDaemon { it.detail = InstallDetective.launchSummary(c.item) }
                    r.items.append(it)
                    newItems = true
                } else if let j = r.items.firstIndex(where: { $0.path == c.item }) {
                    r.items[j].laterTouches = (r.items[j].laterTouches ?? 0) + 1
                    r.items[j].laterSeen = c.t
                }
                // Ordinary writes inside its own files are only counted on the item.
                guard c.reason != .ownItemChanged else { continue }
                if let k = later.lastIndex(where: { $0.item == c.item && $0.reason == c.reason && c.t.timeIntervalSince($0.t) < 3600 }) {
                    later[k].count += 1
                    later[k].t = c.t
                    continue
                }
                later.append(c)
                if later.count > 500 { later.removeFirst(later.count - 500) }
                if c.reason.serious || (h.newItem && c.category.risk >= 2) {
                    let days = max(1, Int(c.t.timeIntervalSince(r.ended ?? r.started) / 86_400))
                    Notifier.shared.send(id: "install-later-\(r.id)-\(c.item.hashValue)", title: String(localized: "\(r.title) did something after installing"),
                                         body: String(localized: "\(c.reason.title): \(InstallPaths.display(c.item)) (\(days) days after the install)."), cooldown: 0)
                    app.log(.security, String(localized: "\(r.title) did something after installing"), detail: "\(c.reason.title): \(InstallPaths.display(c.item))", severity: 1)
                }
            }
            r.later = later
            reports[i] = r
            laterDirty.insert(id)
        }
        if newItems { refreshFollowUp() }
    }

    /// Stops following a report's app.
    func stopFollowing(_ id: UUID) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].followStopped = true
        save(reports[i])
        refreshFollowUp()
    }

    /// Follows it again for the chosen number of days from now.
    func followAgain(_ id: UUID) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].followStopped = nil
        reports[i].followUntil = Date().addingTimeInterval(Double(max(followDays, 7)) * 86_400)
        save(reports[i])
        refreshFollowUp()
    }

    /// A full recording (every process, fs_usage) while the report's app runs: now if it is running, else at its next launch.
    func recordWhileRunning(_ id: UUID) {
        guard live == nil, let r = reports.first(where: { $0.id == id }) else { return }
        let paths = Set(r.subjects.map(\.path))
        if NSWorkspaceRunning.isRunning(paths) {
            resumeWhileRunning(r)
        } else {
            armedReports.insert(id)
            lastMessage = String(localized: "\(r.title) will be recorded the next time it opens.")
        }
    }

    func resumeWhileRunning(_ r: InstallReport) {
        armedReports.remove(r.id)
        let paths = Set(r.subjects.map(\.path))
        resume(r, title: String(localized: "Use: \(r.title)"), pid: nil, alive: { NSWorkspaceRunning.isRunning(paths) }, maxDuration: 3 * 3600)
    }
}

enum NSWorkspaceRunning {
    @MainActor static func isRunning(_ bundlePaths: Set<String>) -> Bool {
        NSWorkspace.shared.runningApplications.contains { !$0.isTerminated && ($0.bundleURL.map { bundlePaths.contains($0.path) } ?? false) }
    }
}
