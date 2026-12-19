import Foundation
import LighthouseKit

/// Makes a report from a finished lab run, entirely from the outside: the lab Mac's disk compared with the clean one
/// (minus what macOS changes on its own, measured once by a quiet run), the lab's network record, and the lab Mac's
/// own log. Paths of the lab Mac's home are shown as `~`, like the person's own.
enum LabAnalysis {
    static var baseIndex: URL { Lab.dir.appendingPathComponent("base-index.tsv") }
    static var noiseFile: URL { Lab.dir.appendingPathComponent("noise.txt") }
    /// The detailed copy's own listing (it holds the recorder and went through one more start): made at its first use.
    static var detailedIndex: URL { Lab.dir.appendingPathComponent("base-detailed-index.tsv") }
    static var mountPoint: URL { Lab.dir.appendingPathComponent("mnt", isDirectory: true) }

    /// Lists the clean lab Mac once (after the setup).
    static var baseFiles: URL { Lab.dir.appendingPathComponent("base-files", isDirectory: true) }
    static let shellNames = [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".profile"]

    static func indexBase(account: String) throws {
        let m = try LabDisk.mount(LabMachineFiles.disk(Lab.base), at: mountPoint)
        defer { LabDisk.unmount(m) }
        try LabDisk.save(LabDisk.list(m.root), to: baseIndex)
        // Shell start-up files as they were (their changes are shown line by line).
        try? FileManager.default.removeItem(at: baseFiles)
        try FileManager.default.createDirectory(at: baseFiles, withIntermediateDirectories: true)
        for n in shellNames {
            let src = m.root.appendingPathComponent("Users/\(account)/\(n)")
            if FileManager.default.fileExists(atPath: src.path) { try? FileManager.default.copyItem(at: src, to: baseFiles.appendingPathComponent(n)) }
        }
        for n in ["zshrc", "zprofile", "zshenv", "profile", "bashrc"] {
            let src = m.root.appendingPathComponent("private/etc/\(n)")
            if FileManager.default.fileExists(atPath: src.path) { try? FileManager.default.copyItem(at: src, to: baseFiles.appendingPathComponent("etc-" + n)) }
        }
    }

    static var quietRun: URL { Lab.dir.appendingPathComponent("quiet-run", isDirectory: true) }

    /// After the setup: lists the clean Mac and learns from the quiet run what macOS changes by itself.
    static func prepareBase(account: String) throws {
        if !FileManager.default.fileExists(atPath: baseIndex.path) { try indexBase(account: account) }
        let disk = LabMachineFiles.disk(quietRun)
        guard FileManager.default.fileExists(atPath: disk.path), let base = LabDisk.load(baseIndex) else { return }
        let m = try LabDisk.mount(disk, at: mountPoint)
        let list = LabDisk.list(m.root)
        LabDisk.unmount(m)
        var keys = Set<String>()
        for c in changes(run: list, base: base, account: account) {
            keys.insert(c.host)
            keys.insert(classify(c.host).key)
        }
        // Keys of the person's own folders stay counted (a program touching them matters).
        for f in userFolders { keys.remove(InstallPaths.home + "/" + f) }
        try keys.sorted().joined(separator: "\n").write(to: noiseFile, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: quietRun)
    }

    /// Item keys a run without any program changes anyway (from the quiet run after the setup).
    static func noise() -> Set<String> {
        guard let s = try? String(contentsOf: noiseFile, encoding: .utf8) else { return [] }
        return Set(s.split(separator: "\n").map(String.init))
    }

    struct Change {
        let rel: String          // path on the lab Mac's data volume
        let host: String         // the same path as it would be on this Mac (home → this home)
        let status: InstallItemStatus
        let entry: LabDisk.Entry
    }

    /// Changed files of a run's disk compared with the clean index.
    static func changes(run: [String: LabDisk.Entry], base: [String: LabDisk.Entry], account: String) -> [Change] {
        let guestHome = "/Users/" + account
        func host(_ rel: String) -> String {
            if rel == guestHome || rel.hasPrefix(guestHome + "/") { return InstallPaths.home + rel.dropFirst(guestHome.count) }
            return InstallPaths.normalize(rel)
        }
        var out: [Change] = []
        for (p, e) in run {
            if let b = base[p] {
                if !e.dir, b.size != e.size || abs(b.modified - e.modified) > 0.5 { out.append(Change(rel: p, host: host(p), status: .modified, entry: e)) }
            } else {
                out.append(Change(rel: p, host: host(p), status: .created, entry: e))
            }
        }
        for (p, b) in base where run[p] == nil {
            // Only the top of a deleted tree.
            let parent = (p as NSString).deletingLastPathComponent
            if base[parent] != nil, run[parent] == nil { continue }
            out.append(Change(rel: p, host: host(p), status: .deleted, entry: b))
        }
        return out
    }

    static let userFolders = ["Documents", "Desktop", "Pictures", "Downloads", "Movies", "Music"]

    /// The item key and category of a lab path (user folders group by folder).
    static func classify(_ hostPath: String) -> (key: String, category: InstallCategory) {
        for f in userFolders {
            let root = InstallPaths.home + "/" + f
            if hostPath == root || hostPath.hasPrefix(root + "/") { return (root, .other) }
        }
        let c = InstallPaths.classify(hostPath)
        return (c.key, c.category)
    }

    static func run(id: String, lab: LabState) -> Result<InstallReport, Error> {
        let dir = Lab.run(id)
        do {
            guard let cd = try? Data(contentsOf: dir.appendingPathComponent("run.json")),
                  let cfg = try? JSONDecoder.lab.decode(LabRunConfig.self, from: cd) else {
                throw NSError(domain: "lab", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The analysis settings are missing.")])
            }
            var status = LabRunStatus.load(id) ?? LabRunStatus()
            let account = lab.account.isEmpty ? Lab.defaultAccount : lab.account
            try prepareBase(account: account)
            if cfg.watch == .detailed, !FileManager.default.fileExists(atPath: detailedIndex.path) {
                let dm = try LabDisk.mount(LabMachineFiles.disk(Lab.detailedBase), at: mountPoint)
                let dl = LabDisk.list(dm.root)
                LabDisk.unmount(dm)
                try LabDisk.save(dl, to: detailedIndex)
            }
            guard let base = LabDisk.load(cfg.watch == .detailed ? detailedIndex : baseIndex) else {
                throw NSError(domain: "lab", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "The clean lab Mac's listing is missing.")])
            }
            let m = try LabDisk.mount(LabMachineFiles.disk(dir), at: mountPoint)
            defer { LabDisk.unmount(m) }
            let list = LabDisk.list(m.root)
            let guestEvents = LabGuestLog.events(root: m.root, from: status.started ?? cfg.created,
                                                 to: (status.ended ?? Date()).addingTimeInterval(status.timeJumps.reduce(0) { $0 + $1.seconds } + 120))
            let apps = subjects(root: m.root, list: list, base: base)

            let fileName = (cfg.file as NSString).lastPathComponent
            let placed = "/Users/\(account)/Downloads/\(fileName)"
            let noiseKeys = noise()
            var dropped = 0
            var items: [String: InstallItem] = [:]
            var events: [InstallEvent] = []
            var folders: [String: LabUserFolder] = [:]
            var changedPaths: [String: [String]] = [:]
            let start = (status.started ?? cfg.created).timeIntervalSince1970 - 5
            let end = (status.ended ?? Date()).timeIntervalSince1970 + status.timeJumps.reduce(0) { $0 + $1.seconds } + 120
            for c in changes(run: list, base: base, account: account) {
                if c.rel == placed || c.rel.hasPrefix(placed + "/") { continue }
                if InstallPaths.isNoise(c.host) { continue }
                let (key, cat) = classify(c.host)
                if noiseKeys.contains(key) || noiseKeys.contains(c.host) { dropped += 1; continue }
                if userFolders.contains(where: { key == InstallPaths.home + "/" + $0 }) {
                    var f = folders[key] ?? LabUserFolder(path: key, created: 0, modified: 0, deleted: 0)
                    switch c.status { case .created: f.created += 1; case .deleted: f.deleted += 1; default: f.modified += 1 }
                    folders[key] = f
                }
                let when = c.status == .created && c.entry.born > 0 ? c.entry.born : c.entry.modified
                let t = Date(timeIntervalSince1970: when)
                var it = items[key] ?? InstallItem(path: key, category: cat, status: c.status, firstSeen: t, lastSeen: t)
                if c.status == .created, !c.entry.dir { it.size += c.entry.size }
                // The item is created if its own key is new; a change inside an existing one makes it modified.
                if c.host == key { it.status = c.status } else if it.status == .created, list[c.rel] != nil, base[relKey(key, account)] != nil { it.status = .modified }
                it.touches += 1
                if changedPaths[key, default: []].count < 60 { changedPaths[key, default: []].append(c.host) }
                if when >= start, when <= end {
                    it.firstSeen = min(it.firstSeen, t); it.lastSeen = max(it.lastSeen, t)
                    if c.status != .deleted, !c.entry.dir, events.count < 3000 {
                        events.append(InstallEvent(t: t, process: "", op: c.status == .created ? "create" : "write", path: c.host, item: key))
                    }
                }
                items[key] = it
            }
            // Keys that exist in the clean Mac are modified, never created.
            for (k, var it) in items where it.status == .created && base[relKey(k, account)] != nil { it.status = .modified; items[k] = it }
            // What new background items run (read from the lab Mac's disk).
            for (k, var it) in items where [.launchAgent, .launchDaemon].contains(it.category) && it.status != .deleted {
                let url = m.root.appendingPathComponent(String(relKey(k, account).dropFirst()))
                if let d = NSDictionary(contentsOf: url) {
                    let prog = (d["ProgramArguments"] as? [String])?.joined(separator: " ") ?? (d["Program"] as? String) ?? ""
                    var bits: [String] = []
                    if !prog.isEmpty { bits.append(String(localized: "Runs: \(Self.guestToHost(prog, account: account))")) }
                    if d["RunAtLoad"] as? Bool == true { bits.append(String(localized: "starts at login")) }
                    if d["KeepAlive"] != nil { bits.append(String(localized: "restarted when it quits")) }
                    if let i = d["StartInterval"] as? Int { bits.append(String(localized: "every \(i) seconds")) }
                    if d["Disabled"] as? Bool == true { bits.append(String(localized: "disabled")) }
                    it.detail = bits.joined(separator: " · ")
                    items[k] = it
                }
            }
            // Shell start-up files: which lines were added or removed.
            var shellChanges: [InstallShellChange] = []
            for n in shellNames {
                let rel = "/Users/\(account)/\(n)"
                guard let now = list[rel] else { continue }
                let old = (try? String(contentsOf: baseFiles.appendingPathComponent(n), encoding: .utf8)) ?? ""
                if let b = base[rel], b.size == now.size, abs(b.modified - now.modified) < 0.5 { continue }
                let new = (try? String(contentsOf: m.root.appendingPathComponent(String(rel.dropFirst())), encoding: .utf8)) ?? ""
                let a = new.components(separatedBy: "\n"), o = old.components(separatedBy: "\n")
                let added = a.filter { !o.contains($0) && !$0.isEmpty }, removed = o.filter { !a.contains($0) && !$0.isEmpty }
                if !added.isEmpty || !removed.isEmpty {
                    shellChanges.append(InstallShellChange(path: InstallPaths.home + "/" + n, added: added.map { Self.guestToHost($0, account: account) },
                                                           removed: removed.map { Self.guestToHost($0, account: account) }, before: nil, restoredAt: nil))
                }
            }
            // Detailed mode: the recorder's events name the program of each change, and list what ran.
            var executed: [String] = []
            var agentMode: String?
            let agentURL = dir.appendingPathComponent("agent.log")
            if FileManager.default.fileExists(atPath: agentURL.path) {
                let (mode, evs) = LabAgentLog.read(agentURL, day: status.started ?? cfg.created)
                agentMode = mode.isEmpty ? nil : mode
                var detailed: [InstallEvent] = []
                for e in evs {
                    let hostPath = InstallPaths.normalize(guestToHost(e.path, account: account))
                    let name = (e.process as NSString).lastPathComponent
                    if e.op == "exec" {
                        let shown = guestToHost(e.path, account: account)
                        if !executed.contains(shown), executed.count < 150 { executed.append(shown) }
                        continue
                    }
                    if hostPath.hasPrefix(InstallPaths.home + "/Downloads/" + fileName) { continue }
                    let key = classify(hostPath).key
                    guard var it = items[key] else { continue }
                    if !name.isEmpty, !it.processes.contains(name), it.processes.count < 8 { it.processes.append(name) }
                    items[key] = it
                    if detailed.count < 3000 {
                        detailed.append(InstallEvent(t: e.t, process: name, op: e.op == "delete" ? "unlink" : e.op == "rename" ? "rename" : e.op == "create" ? "create" : "write",
                                                     path: hostPath, item: key))
                    }
                }
                if !detailed.isEmpty { events = detailed }
            }
            events.sort { $0.t < $1.t }

            // macOS's own background work, told apart by names from this Mac's sealed system volume; kept out of the
            // items (shown in its own card and given to the AI).
            var systemItems: [LabSystemItem] = []
            for (k, it) in items {
                guard let why = LabSystemWork.reason(key: k, category: it.category, status: it.status, paths: changedPaths[k] ?? [],
                                                     processes: it.processes) else { continue }
                systemItems.append(LabSystemItem(path: k, status: it.status, reason: why))
                items[k] = nil
                events.removeAll { $0.item == k }
            }

            var report = InstallReport(title: fileName, trigger: .lab, started: status.started ?? cfg.created)
            report.triggerDetail = cfg.internet == .fake ? String(localized: "fake internet") : String(localized: "mediated internet")
            report.ended = status.ended ?? Date()
            report.items = items.values.sorted { ($0.category.risk, $0.firstSeen) > ($1.category.risk, $1.firstSeen) }
            report.events = events
            report.eventCount = events.count
            report.subjects = apps
            report.trace = "lab"
            for it in items.values { for p in it.processes { report.processes[p, default: 0] += it.touches } }
            report.shellChanges = shellChanges
            var info = InstallLabInfo(runID: id, internet: cfg.internet.rawValue, https: cfg.https.rawValue, watch: cfg.watch.rawValue,
                                      macOS: lab.macOS, account: account, file: fileName)
            info.filePath = cfg.file
            info.noiseDropped = dropped
            info.systemItems = systemItems.isEmpty ? nil : systemItems.sorted { $0.path < $1.path }
            info.executed = executed
            info.agentMode = agentMode
            info.userFiles = folders.values.sorted { $0.path < $1.path }
            info.timeJumps = status.timeJumps.map(\.seconds)
            info.guestEvents = guestEvents
            LabNetSummary.fill(&info, log: dir.appendingPathComponent("network.jsonl"))
            report.hosts = info.hosts.map { InstallHost(host: $0.name, process: "", bytes: $0.up + $0.down) }
            if report.meaningfulItems.isEmpty, info.hosts.isEmpty {
                info.notes.append("quiet")
            }
            report.lab = info

            try JSONEncoder.lab.encode(report).write(to: dir.appendingPathComponent("report.json"), options: .atomic)
            status.phase = .finished
            status.save(id)
            // The run's disk is no longer needed: the report holds what was found (frees its space).
            for f in ["disk.img", "aux.img"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(f)) }
            return .success(report)
        } catch {
            var s = LabRunStatus.load(id) ?? LabRunStatus()
            s.phase = .failed
            s.message = error.localizedDescription
            s.save(id)
            return .failure(error)
        }
    }

    /// A lab Mac path inside a text, as it would read on this Mac (its home shown as this home).
    static func guestToHost(_ s: String, account: String) -> String {
        s.replacingOccurrences(of: "/Users/\(account)", with: InstallPaths.home)
    }

    private static func relKey(_ hostKey: String, _ account: String) -> String {
        if hostKey.hasPrefix(InstallPaths.home) { return "/Users/\(account)" + hostKey.dropFirst(InstallPaths.home.count) }
        return hostKey.hasPrefix("/private/") ? hostKey : hostKey
    }

    /// New apps in the lab Mac (name, bundle id, version, signature).
    static func subjects(root: URL, list: [String: LabDisk.Entry], base: [String: LabDisk.Entry]) -> [InstallSubject] {
        var out: [InstallSubject] = []
        for p in list.keys where p.hasSuffix(".app") && base[p] == nil && !p.dropLast(4).contains(".app/") {
            guard p.hasPrefix("/Applications/") || p.contains("/Applications/") else { continue }
            let url = root.appendingPathComponent(String(p.dropFirst()))
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            var s = InstallSubject(path: p, name: (p as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""))
            s.bundleID = info?["CFBundleIdentifier"] as? String
            s.version = info?["CFBundleShortVersionString"] as? String
            s.size = list.filter { $0.key.hasPrefix(p + "/") }.reduce(0) { $0 + $1.value.size }
            let (st, _, err) = LabDisk.run("/usr/bin/codesign", ["-dv", "--verbose=2", url.path])
            if st != 0 { s.signer = String(localized: "Unsigned") }
            else if let auth = err.split(separator: "\n").first(where: { $0.hasPrefix("Authority=") }) {
                s.signer = String(auth.dropFirst("Authority=".count))
            } else if err.contains("Signature=adhoc") { s.signer = String(localized: "Ad-hoc signed (no developer)") }
            out.append(s)
            if out.count >= 6 { break }
        }
        return out
    }
}

/// Paths of a lab machine folder.
enum LabMachineFiles {
    static func disk(_ dir: URL) -> URL { dir.appendingPathComponent("disk.img") }
}

/// The network record of a run (`network.jsonl`, written by the lab app) summed up per server.
enum LabNetSummary {
    static func fill(_ info: inout InstallLabInfo, log: URL) {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return }
        var hosts: [String: LabHost] = [:]
        var names: [String] = []
        for line in text.split(separator: "\n") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let kind = o["kind"] as? String else { continue }
            let t = Date(timeIntervalSince1970: o["t"] as? Double ?? 0)
            let dst = o["dst"] as? String ?? ""
            let name = (o["sni"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? dst
            switch kind {
            case "dns":
                if let n = o["name"] as? String, !names.contains(n) { names.append(n) }
            case "tcp":
                let outcome = o["outcome"] as? String ?? "ok"
                if outcome.hasPrefix("refused") {
                    info.refused.append(LabRefusal(t: t, target: "\(name):\(o["port"] as? Int ?? 0)", reason: outcome))
                    continue
                }
                var h = hosts[name] ?? LabHost(name: name, addresses: [], ports: [], connections: 0, up: 0, down: 0, tls: nil, first: t)
                if !dst.isEmpty, !h.addresses.contains(dst) { h.addresses.append(dst) }
                if let p = o["port"] as? Int, !h.ports.contains(p) { h.ports.append(p) }
                h.connections += 1
                h.up += Int64(o["up"] as? Int ?? 0); h.down += Int64(o["down"] as? Int ?? 0)
                if let tls = o["tls"] as? String { h.tls = tls }
                h.first = min(h.first, t)
                hosts[name] = h
            case "arp":
                info.refused.append(LabRefusal(t: t, target: o["dst"] as? String ?? "", reason: "refusedLocal"))
            case "udp":
                if let outcome = o["outcome"] as? String, outcome == "quicDropped" || outcome == "refused" {
                    if info.refused.count < 200, !info.refused.contains(where: { $0.target == "\(name):\(o["port"] as? Int ?? 0)" }) {
                        info.refused.append(LabRefusal(t: t, target: "\(name):\(o["port"] as? Int ?? 0)", reason: outcome))
                    }
                }
            case "http":
                guard info.http.count < 1000 else { continue }
                info.http.append(LabHTTP(t: t, method: o["method"] as? String ?? "", host: o["host"] as? String ?? name,
                                         path: o["path"] as? String ?? "", status: o["status"] as? Int, tls: o["tls"] as? Bool ?? false,
                                         requestBytes: o["requestBytes"] as? Int, responseBytes: o["responseBytes"] as? Int,
                                         userAgent: o["userAgent"] as? String, bodyPreview: o["bodyPreview"] as? String))
            case "tls":
                if o["outcome"] as? String == "certificateRefused", !info.certificateRefusedBy.contains(name) { info.certificateRefusedBy.append(name) }
            default: break
            }
        }
        info.hosts = hosts.values.sorted { $0.first < $1.first }
        info.dnsNames = names
    }
}

/// The lab Mac's own log, read from its disk afterwards (`log show` on a log archive made of its diagnostics folders):
/// programs that started, asked for permissions, added login items, were checked by Gatekeeper / XProtect.
/// Tells macOS's own background changes in the lab Mac apart (App Store caches, Family Sharing, Gatekeeper's database…).
/// Only data (caches, preferences, other places) can be called so: launch items, apps, helpers, shell files never are,
/// whatever their name (malware likes com.apple names). A change a non-Apple program made (detailed mode) never is.
enum LabSystemWork {
    /// Names of Apple's own services: labels (and their last part) and program names from the sealed system volume.
    static let appleNames: Set<String> = {
        var names: Set<String> = []
        for dir in ["/System/Library/LaunchDaemons", "/System/Library/LaunchAgents"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".plist") {
                guard let d = NSDictionary(contentsOfFile: dir + "/" + f) else { continue }
                if let label = d["Label"] as? String {
                    names.insert(label.lowercased())
                    if let last = label.split(separator: ".").last, last.count >= 5 { names.insert(String(last).lowercased()) }
                }
                let prog = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
                if let p = prog { let n = (p as NSString).lastPathComponent; if n.count >= 5 { names.insert(n.lowercased()) } }
            }
        }
        return names
    }()
    /// Every program name of Apple's launchd services, short ones too (for the log: tccd, cfprefsd…).
    static let appleProgramNames: Set<String> = {
        var names: Set<String> = []
        for dir in ["/System/Library/LaunchDaemons", "/System/Library/LaunchAgents"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".plist") {
                guard let d = NSDictionary(contentsOfFile: dir + "/" + f) else { continue }
                if let label = d["Label"] as? String, let last = label.split(separator: ".").last { names.insert(String(last).lowercased()) }
                let prog = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
                if let p = prog { names.insert((p as NSString).lastPathComponent.lowercased()) }
            }
        }
        for dir in ["/System/Library/CoreServices", "/System/Applications", "/System/Applications/Utilities"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                names.insert((f as NSString).deletingPathExtension.lowercased())
            }
        }
        return names
    }()

    /// Last words of Apple's own app names with a space ("System Settings" → "settings").
    static let appleAppLastWords: Set<String> = {
        var words: Set<String> = []
        for dir in ["/System/Library/CoreServices", "/System/Applications", "/System/Applications/Utilities"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") && f.contains(" ") {
                if let w = (f as NSString).deletingPathExtension.split(separator: " ").last { words.insert(w.lowercased()) }
            }
        }
        return words
    }()

    /// A log subject (bundle id or path) that is macOS's own.
    static func appleSubject(_ s: String) -> Bool {
        s.hasPrefix("com.apple.") || s.hasPrefix("/System/") || s.hasPrefix("/usr/") || s.hasPrefix("/Library/Apple/")
    }

    static let dataCategories: Set<InstallCategory> = [.cache, .preferences, .other, .support, .container, .logs, .temp]

    /// `loose` also takes framework names and "<name>d" services: only outside Application Support, where programs
    /// name their own folders freely (a "Weather" app vs Apple's Weather framework).
    static func appleName(_ component: String, loose: Bool = false) -> Bool {
        var n = component.lowercased()
        for ext in [".plist", ".db", ".sqlite", ".savedstate", ".bundle"] where n.hasSuffix(ext) { n = String(n.dropLast(ext.count)) }
        if n.hasSuffix(".aapbz") { return true }    // Apple's own analysis archives (Photos, Spotlight)
        return n.hasPrefix("com.apple.") || n.hasPrefix("group.com.apple.") || n.hasPrefix("systemgroup.com.apple.") || appleNames.contains(n)
            || (loose && n.count >= 6 && (appleNames.contains(n + "d") || appleFrameworks.contains(n)))
    }

    /// Names of macOS's own frameworks (KeyboardServices, MediaAnalysis…): their data folders carry the same name.
    static let appleFrameworks: Set<String> = {
        var names: Set<String> = []
        for dir in ["/System/Library/Frameworks", "/System/Library/PrivateFrameworks"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".framework") {
                let n = String(f.dropLast(10)).lowercased()
                if n.count >= 6 { names.insert(n) }
            }
        }
        return names
    }()

    static func reason(key: String, category: InstallCategory, status: InstallItemStatus, paths: [String], processes: [String]) -> String? {
        guard dataCategories.contains(category) else { return nil }
        let last = (key as NSString).lastPathComponent.lowercased()
        let appleKey = ["com.apple.", "group.com.apple.", "systemgroup.com.apple."].contains(where: { last.hasPrefix($0) })
        // fs_usage cuts a name at its first space ("System Settings" → "Settings"): only trusted on a folder named Apple's.
        func apple(_ p: String) -> Bool {
            let n = p.lowercased()
            return appleNames.contains(n) || appleProgramNames.contains(n) || ["bash", "sh", "zsh"].contains(n)
                || (appleKey && appleAppLastWords.contains(n))
        }
        if processes.contains(where: { !$0.isEmpty && !apple($0) }) {
            // Detailed mode named a program that is not one of Apple's services: not ours to dismiss.
            return nil
        }
        if appleName((key as NSString).lastPathComponent, loose: category != .support) { return "appleService" }
        let rest = paths.map { p -> [String] in
            let tail = p.hasPrefix(key) ? String(p.dropFirst(key.count)) : p
            return tail.split(separator: "/").map(String.init)
        }
        if !rest.isEmpty, rest.allSatisfy({ comps in comps.contains(where: { appleName($0) }) }) { return "appleFolder" }
        if status == .modified, key.hasPrefix("/private/var/db/") { return "systemDatabase" }
        return nil
    }
}

enum LabGuestLog {
    /// Info.plist of a log archive: its oldest and newest time references (boot UUID, continuous time, wall time),
    /// read from the timesync files (boot records 0xbbb0, 48 bytes; sync records "Ts", 32 bytes).
    static func archiveInfo(timesync: URL) -> [String: Any]? {
        var refs: [(boot: String, ct: UInt64, wall: Int64)] = []
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: timesync.path)) ?? []).filter { $0.hasSuffix(".timesync") }.sorted()
        for name in names {
            guard let d = FileManager.default.contents(atPath: timesync.appendingPathComponent(name).path) else { continue }
            let b = [UInt8](d)
            func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
            func u64(_ i: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[i + $1]) << (8 * UInt64($1)) } }
            var i = 0, boot = ""
            while i + 32 <= b.count {
                if u16(i) == 0xbbb0 {
                    let size = Int(u16(i + 2))
                    guard size >= 40, i + 40 <= b.count else { break }
                    boot = UUID(uuid: (b[i+8], b[i+9], b[i+10], b[i+11], b[i+12], b[i+13], b[i+14], b[i+15],
                                       b[i+16], b[i+17], b[i+18], b[i+19], b[i+20], b[i+21], b[i+22], b[i+23])).uuidString
                    refs.append((boot, 0, Int64(bitPattern: u64(i + 32))))
                    i += size
                } else if b[i] == 0x54, b[i + 1] == 0x73, b[i + 2] == 0x20, !boot.isEmpty {
                    refs.append((boot, u64(i + 8), Int64(bitPattern: u64(i + 16))))
                    i += 32
                } else { break }
            }
        }
        guard let first = refs.first, let last = refs.last else { return nil }
        func ref(_ r: (boot: String, ct: UInt64, wall: Int64)) -> [String: Any] {
            ["ContinuousTime": NSNumber(value: r.ct), "UUID": r.boot, "WallTime": NSNumber(value: r.wall)]
        }
        var info: [String: Any] = ["OSArchiveVersion": 4, "ArchiveIdentifier": UUID().uuidString, "EndTimeRef": ref(last)]
        for key in ["PersistMetadata", "SpecialMetadata", "SignpostMetadata", "HighVolumeMetadata", "LiveMetadata"] {
            info[key] = ["OldestTimeRef": ref(first)]
        }
        return info
    }

    static func events(root: URL, from: Date, to: Date) -> [LabGuestEvent] {
        let fm = FileManager.default
        let diag = root.appendingPathComponent("private/var/db/diagnostics"), uuid = root.appendingPathComponent("private/var/db/uuidtext")
        guard fm.fileExists(atPath: diag.path) else { return [] }
        let archive = fm.temporaryDirectory.appendingPathComponent("wtlab-\(UUID().uuidString).logarchive")
        defer { try? fm.removeItem(at: archive) }
        do {
            try fm.createDirectory(at: archive, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: diag.path)) ?? [] {
                try? fm.copyItem(at: diag.appendingPathComponent(name), to: archive.appendingPathComponent(name))
            }
            for name in (try? fm.contentsOfDirectory(atPath: uuid.path)) ?? [] {
                try? fm.copyItem(at: uuid.appendingPathComponent(name), to: archive.appendingPathComponent(name))
            }
            // `log show` reads a folder only with the time metadata `log collect` writes: built from the guest's timesync files.
            guard let info = archiveInfo(timesync: archive.appendingPathComponent("timesync")) else { return [] }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: archive.appendingPathComponent("Info.plist"))
        } catch { return [] }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; f.locale = Locale(identifier: "en_US_POSIX")
        let predicate = """
        (process == "launchd" AND eventMessage CONTAINS "Successfully spawned") OR \
        (subsystem == "com.apple.syspolicy" AND (eventMessage CONTAINS[c] "gk" OR eventMessage CONTAINS[c] "assessment" OR \
         eventMessage CONTAINS[c] "quarantine" OR eventMessage CONTAINS[c] "prompt")) OR \
        (subsystem == "com.apple.xprotect") OR \
        (subsystem == "com.apple.backgroundtaskmanagement" AND eventMessage CONTAINS[c] "item") OR \
        (subsystem == "com.apple.TCC" AND eventMessage CONTAINS "AUTHREQ_SUBJECT") OR \
        (process == "kernel" AND eventMessage CONTAINS "Sandbox:" AND eventMessage CONTAINS " deny") OR \
        (subsystem == "com.apple.securityd" AND eventMessage CONTAINS[c] "trust")
        """
        let (st, out, _) = LabDisk.run("/usr/bin/log", ["show", archive.path, "--start", f.string(from: from), "--end", f.string(from: to),
                                                        "--style", "ndjson", "--predicate", predicate])
        guard st == 0 else { return [] }
        var events: [LabGuestEvent] = []
        var perKind: [String: Int] = [:]
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let tf = DateFormatter(); tf.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"; tf.locale = Locale(identifier: "en_US_POSIX")
        for line in String(decoding: out, as: UTF8.self).split(separator: "\n") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let msg = o["eventMessage"] as? String else { continue }
            let ts = (o["timestamp"] as? String).flatMap { tf.date(from: $0) } ?? from
            let proc = ((o["processImagePath"] as? String) as NSString?)?.lastPathComponent ?? ""
            let sub = o["subsystem"] as? String ?? ""
            let kind: String
            if proc == "launchd" { kind = "spawn" }
            else if sub.contains("xprotect") { kind = "xprotect" }
            else if sub.contains("syspolicy") { kind = "gatekeeper" }
            else if sub.contains("backgroundtask") { kind = "loginItem" }
            else if sub.contains("TCC") { kind = "permission" }
            else if proc == "kernel" { kind = "sandbox" }
            else { kind = "trust" }
            // macOS's own: permission checks of Apple's services, routine certificate checks, Apple's services starting.
            if kind == "permission", let r = msg.range(of: "subject=") {
                let subject = msg[r.upperBound...].prefix { $0 != "," && $0 != " " }
                if LabSystemWork.appleSubject(String(subject)) { continue }
            }
            if kind == "trust", msg.range(of: "trust settings", options: .caseInsensitive) == nil { continue }
            // Background items: the registrations themselves, not the store being saved; never the lab's own recorder.
            if kind == "loginItem", ["store saved", "Items:", "getItemWithIdentifier"].contains(where: { msg.contains($0) }) { continue }
            if msg.contains("io.lighthouse.lab") || msg.contains("Lighthouse Lab Recorder")
                || msg.contains(LegacyCleanup.labRecorder) || msg.contains(LegacyCleanup.labRecorderFolder) { continue }   // base images made before 1.6.9
            if kind == "spawn", let name = LabAI.spawnedName(msg), LabSystemWork.appleProgramNames.contains(name.lowercased()) { continue }
            // Each kind has its own cap: Apple's daemons write hundreds of sandbox lines, which must not crowd out
            // the Gatekeeper or login item lines.
            perKind[kind, default: 0] += 1
            if perKind[kind]! > (kind == "sandbox" ? 100 : 400) { continue }
            events.append(LabGuestEvent(t: ts, process: proc, kind: kind, text: String(msg.prefix(400))))
        }
        return events
    }
}
