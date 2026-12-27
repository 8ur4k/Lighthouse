import Foundation
import CoreAudio

/// `Lighthouse --mixer-selftest <report>`: plays a quiet tone with afplay, takes it through a mixer route at 50 % and
/// 200 % and checks the measured level (needs the system audio recording permission: run the signed bundle with
/// `open -n … --args --mixer-selftest …`). `Lighthouse --install-selftest`: path classification, the login item parser
/// and a made-up install (files created in the user's Library and removed again).
enum FeatureSelfTests {
    private static var lines: [String] = []
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        lines.append((ok ? "✓ " : "✗ ") + name + (detail.isEmpty ? "" : " — " + detail))
        if !ok { failures += 1 }
    }

    // MARK: Mixer

    static func mixer(reportPath: String?) -> Bool {
        lines = []
        failures = 0
        let perm = AudioCapturePermission.current()
        lines.append(String(localized: "Permission state: \(perm)"))
        if perm == .unknown {
            let sem = DispatchSemaphore(value: 0)
            AudioCapturePermission.request { ok in
                lines.append(String(localized: "Permission request result: \(ok)"))
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 60)
        }
        // A 6 s, 440 Hz tone at 5 % (quiet).
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("wt-mixer-test.wav")
        writeTone(to: wav, seconds: 6, amplitude: 0.05)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = [wav.path]
        do { try p.run() } catch { check(String(localized: "afplay started"), false, "\(error)"); return finish(reportPath) }
        defer { if p.isRunning { p.terminate() } }

        var object: AudioObjectID = 0
        for _ in 0..<40 {
            for o in CAProp.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
                let pid: pid_t = CAProp.get(o, kAudioProcessPropertyPID, pid_t(0)) ?? 0
                let run: UInt32 = CAProp.get(o, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
                if pid == p.processIdentifier && run != 0 { object = o }
            }
            if object != 0 { break }
            usleep(100_000)
        }
        check(String(localized: "afplay audio process found"), object != 0)
        guard object != 0 else { return finish(reportPath) }
        let def = CAProp.defaultOutput
        let uid = CAProp.string(def, kAudioDevicePropertyDeviceUID) ?? ""
        lines.append(String(localized: "Output: \(CAProp.string(def, kAudioObjectPropertyName) ?? "?") (\(uid))"))

        func measure(_ gain: Float) -> Float? {
            do {
                let r = try AppAudioRoute(sources: [.init(key: "test", processObjects: [object], gain: gain)], deviceUID: uid)
                r.setActive(true)
                check(String(localized: "route works (\(percentText(gain)))"), r.running)
                usleep(400_000)
                _ = r.takePeaks()
                usleep(1_000_000)
                let peak = r.takePeaks()["test"]
                r.teardown()
                return peak
            } catch {
                check("route set up (\(percentText(gain)))", false, "\(error)")
                return nil
            }
        }
        let half = measure(0.5)
        let double = measure(2.0)
        if let half { check("50% level ≈ 0.025", half > 0.018 && half < 0.032, String(format: "%.4f", half)) }
        if let double { check("200% level ≈ 0.1", double > 0.075 && double < 0.12, String(format: "%.4f", double)) }
        if let half, let double, half > 0 { check("ratio ≈ 4", abs(double / half - 4) < 0.6, String(format: "%.2f", double / half)) }
        // The boosted system output: everything in one route, our tone once as "everything else" and once as an app of its own.
        var a = CAProp.addr(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = getpid(), own = AudioObjectID(0), size = UInt32(4)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &own)
        check("own audio process found", own != 0)
        // Whatever else plays right now is left alone.
        let others = CAProp.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).filter {
            $0 != object && $0 != own && (CAProp.get($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
        }
        if own != 0 {
            for apart in [false, true] {
                do {
                    let rest = AppAudioRoute.Source(key: nil, processObjects: (others + [own] + (apart ? [object] : [])).sorted(), gain: 2)
                    let r = try AppAudioRoute(sources: [rest] + (apart ? [.init(key: "test", processObjects: [object], gain: 1)] : []), deviceUID: uid)
                    r.setActive(true)
                    usleep(300_000)
                    _ = r.takePeaks()
                    usleep(600_000)
                    let peaks = r.takePeaks()
                    r.teardown()
                    let all = peaks[nil] ?? 0, one = peaks["test"] ?? 0
                    check(apart ? "system output with an app of its own level ≈ 0.05" : "system output at 200% ≈ 0.1",
                          apart ? all < 0.001 && one > 0.036 && one < 0.064 : all > 0.075 && all < 0.12, String(format: "%.4f / %.4f", all, one))
                } catch {
                    check("system output route", false, "\(error)")
                }
            }
        }
        do {
            let m = try AppAudioRoute(sources: [.init(key: "mute", processObjects: [object], gain: 0)], deviceUID: uid, muteOnly: true)
            check("mute route set up", !m.running)
            usleep(300_000)
            m.teardown()
        } catch {
            check("mute route set up", false, "\(error)")
        }
        return finish(reportPath)
    }

    private static func writeTone(to url: URL, seconds: Double, amplitude: Double) {
        let rate = 44_100, frames = Int(Double(rate) * seconds)
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + frames * 4)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(2); u32(UInt32(rate)); u32(UInt32(rate * 4)); u16(4); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(frames * 4))
        for i in 0..<frames {
            let s = Int16(amplitude * 32_767 * sin(2 * .pi * 440 * Double(i) / Double(rate)))
            u16(UInt16(bitPattern: s)); u16(UInt16(bitPattern: s))
        }
        try? d.write(to: url)
    }

    // MARK: Install detective

    static func installs(reportPath: String?) -> Bool {
        lines = []
        failures = 0
        let h = InstallPaths.home
        let c1 = InstallPaths.classify("/Applications/Foo.app/Contents/MacOS/Foo")
        check(String(localized: "app bundle is a single item"), c1.key == "/Applications/Foo.app" && c1.category == .app, c1.key)
        let c2 = InstallPaths.classify("/Applications/Adobe Foo/Foo.app/Contents/Info.plist")
        check(String(localized: "app in a folder"), c2.key == "/Applications/Adobe Foo/Foo.app", c2.key)
        let c3 = InstallPaths.classify(h + "/Library/Application Support/Foo/cache/a.db")
        check(String(localized: "support folder"), c3.key == h + "/Library/Application Support/Foo" && c3.category == .support, c3.key)
        let c4 = InstallPaths.classify("/Library/LaunchDaemons/com.foo.helper.plist")
        check("background service", c4.category == .launchDaemon && c4.category.risk == 2)
        let c5 = InstallPaths.classify("/private/var/db/receipts/com.foo.pkg.bom")
        check(String(localized: "package receipt is a single item"), c5.key == "/private/var/db/receipts/com.foo.pkg" && c5.category == .receipt, c5.key)
        let c6 = InstallPaths.classify("/private/var/folders/ab/xyz/T/foo.tmp")
        check(String(localized: "temporary file"), c6.category == .temp)
        let c7 = InstallPaths.classify(h + "/.zshrc")
        check(String(localized: "shell file"), c7.category == .shell)
        check(String(localized: "path normalization"), InstallPaths.normalize("/System/Volumes/Data/Applications/X.app") == "/Applications/X.app"
              && InstallPaths.normalize("/etc/hosts") == "/private/etc/hosts" && InstallPaths.normalize("/tmp/a") == "/private/tmp/a")
        check(String(localized: "noise is filtered out"), InstallPaths.isNoise(h + "/Library/Caches/com.apple.Safari/x") && InstallPaths.isNoise("/private/var/db/uuidtext/1")
              && !InstallPaths.isNoise("/Applications/Foo.app/x") && !InstallPaths.isNoise(h + "/Library/Application Support/Foo/x"))
        check(String(localized: "macOS's own folders are never removable"), InstallPaths.isSystemManaged("/Library/SystemExtensions/.staging")
              && InstallPaths.isSystemManaged("/Library/Receipts/.InstallHistory.FEeCTI") && !InstallPaths.isSystemManaged("/Library/LaunchDaemons/com.foo.plist")
              && !InstallPaths.isSystemManaged(h + "/.zshrc"))
        check(String(localized: "disk images are recognized in every interface language"), InstallDetective.isDiskImageModel("Disk Image")
              && InstallDetective.isDiskImageModel("DISK IMAGE") && !InstallDetective.isDiskImageModel("APPLE SSD AP1024Z"))
        let sysRep = InstallReport(title: "x", trigger: .manual, started: Date(), items: [
            InstallItem(path: "/Library/SystemExtensions/.staging", category: .systemExtension, status: .created, firstSeen: Date(), lastSeen: Date())])
        check(String(localized: "a system extension folder is not in the removable list"), sysRep.removableItems.isEmpty)
        check("sensitive location", InstallPaths.isSensitive("/Library/LaunchAgents/x.plist") && !InstallPaths.isSensitive(h + "/Documents/x"))

        let btm = """
         #1:
                         UUID: 1234
                         Name: Foo Helper
                         Type: login item (0x4)
                   Identifier: com.foo.helper
                          URL: file:///Applications/Foo.app/Contents/Library/LoginItems/Helper.app/
         #2:
                         Name: (null)
                         Type: legacy daemon (0x10010)
                   Identifier: com.bar.daemon
                          URL: file:///Library/LaunchDaemons/com.bar.daemon.plist
         #3:
                         Name: true
                         Type: legacy agent (0x10010)
                   Identifier: 8.io.example.agent
                          URL: /Users/501/Library/LaunchAgents/io.example.agent.plist
        """
        let parsed = InstallDetective.parseBTM(btm)
        check(String(localized: "BTM parsing"), parsed.count == 3 && parsed.values.contains { $0.name == "io.example.agent" } && parsed.values.contains { $0.name == "Foo Helper" && $0.detail.hasPrefix("login item") }
              && parsed.values.contains { $0.name == "com.bar.daemon" }, parsed.values.map(\.name).joined(separator: ", "))

        // A made-up install: a support folder and a preferences file appear between the two listings.
        let tag = "WTDetectiveTest-" + String(UUID().uuidString.prefix(6))
        let support = h + "/Library/Application Support/" + tag
        let pref = h + "/Library/Preferences/io.lighthouse.\(tag).plist"
        let before = InstallPaths.snapshot()
        let start = Date()
        var r = InstallReport(title: "Test", trigger: .manual, started: start)
        try? FileManager.default.createDirectory(atPath: support + "/data", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: support + "/data/blob.bin", contents: Data(count: 300_000))
        FileManager.default.createFile(atPath: pref, contents: Data("<plist/>".utf8))
        r.items.append(InstallItem(path: support, category: .support, status: .created, touches: 3, processes: ["Test"], firstSeen: start, lastSeen: start))
        r.ended = Date()
        let done = InstallDetective.finalize(r, before: before, shellBefore: [:])
        let sup = done.items.first { $0.path == support }
        let pr = done.items.first { $0.path == pref }
        check(String(localized: "item in the live recording counts as added"), sup?.status == .created, sup.map { "\($0.status)" } ?? String(localized: "none"))
        check(String(localized: "size measured"), (sup?.size ?? 0) >= 300_000, Fmt.bytes(sup?.size ?? 0))
        check(String(localized: "before/after comparison found the missed one"), pr?.status == .created && pr?.category == .preferences, pr.map { "\($0.status)" } ?? String(localized: "none"))
        check(String(localized: "in the removable list"), done.removableItems.contains { $0.path == support } && done.removableItems.contains { $0.path == pref })
        try? FileManager.default.removeItem(atPath: support)
        try? FileManager.default.removeItem(atPath: pref)
        let enc = (try? JSONEncoder().encode(done)).flatMap { try? JSONDecoder().decode(InstallReport.self, from: $0) }
        check(String(localized: "report can be saved and read"), enc?.items.count == done.items.count)
        undoAndFollowChecks(tag: tag)
        lineageChecks(tag: tag)
        return finish(reportPath)
    }

    /// Endpoint Security: who did a write, decided from the process tree (made-up pids above the system's range).
    private static func lineageChecks(tag: String) {
        let h = InstallPaths.home
        let L = ProcessLineage()
        let t = Date()
        func ev(_ pid: Int32, _ exe: String, ppid: Int32 = 1, orig: Int32 = 0, resp: Int32 = 0, platform: Bool, op: String = "write", path: String = "/x", path2: String = "") {
            L.note(ESEvent(time: t, pid: pid, ppid: ppid, originalPpid: orig, responsiblePid: resp, exe: exe, platform: platform, op: op, path: path, path2: path2))
        }
        let seeds = ["/Volumes/Foo", h + "/Applications/Foo.app"]
        func origin(_ pid: Int32, before: Bool = true) -> InstallOrigin {
            ProcessLineage.origin(L.chain(pid), home: h, isSeed: { p in seeds.contains { p == $0 || p.hasPrefix($0 + "/") } }, existedBefore: { _ in before }).0
        }
        // The disk image's app is a script (/bin/bash runs it); it starts cp.
        ev(900_100, "/bin/bash", platform: true, op: "exec", path: "/bin/bash", path2: "/Volumes/Foo/Foo.app/Contents/MacOS/run")
        ev(900_101, "/bin/bash", ppid: 900_100, platform: true, op: "fork")
        ev(900_101, "/bin/cp", ppid: 900_100, platform: true, op: "exec", path: "/bin/cp")
        check(String(localized: "a program started by the installer is the install"), origin(900_101) == .install)
        // Its child outlives it (re-parented to launchd): the original parent still links it.
        ev(900_102, "/bin/sh", ppid: 1, orig: 900_100, platform: true)
        check(String(localized: "a child that outlived the installer is still the install"), origin(900_102) == .install)
        // An XPC service working for the new app.
        ev(900_103, "/System/Library/Frameworks/X.framework/XPCServices/S.xpc/Contents/MacOS/S", resp: 900_104, platform: true)
        ev(900_104, h + "/Applications/Foo.app/Contents/MacOS/Foo", platform: false)
        check(String(localized: "a service working for the new app is the install"), origin(900_103) == .install)
        // Another app updating itself at the same time (its updater starts ditto).
        ev(900_200, "/Applications/Google Chrome.app/Contents/Frameworks/U.framework/Helpers/GoogleUpdater", platform: false)
        ev(900_201, "/usr/bin/ditto", ppid: 900_200, platform: true)
        check(String(localized: "another app updating itself is not the install"), origin(900_201) == .other)
        check(String(localized: "a program that arrived during the recording is not called old software"), origin(900_201, before: false) == .system)
        // What the user runs in Terminal (Homebrew's own ruby is not Apple's) decides by the usual rules.
        ev(900_300, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", platform: true)
        ev(900_301, "/bin/zsh", ppid: 900_300, platform: true)
        ev(900_302, "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby", ppid: 900_301, platform: false)
        check(String(localized: "a command run in Terminal is the user's"), origin(900_302) == .system)
        ev(900_400, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", platform: true)
        check(String(localized: "Finder copying is judged by the place"), origin(900_400) == .system)
        let w = InstallWriter(L.chain(900_101).first!)
        check(String(localized: "the writer of a script app is named after its script"), InstallWriter(L.chain(900_100).first!).name == "run" && w.name == "cp")

        // An item only another app touched is left out even when the before/after listing finds it new.
        let foreign = h + "/Library/Application Support/io.lighthouse.\(tag).other"
        let before = InstallPaths.snapshot()
        var r = InstallReport(title: "Test", trigger: .manual, started: Date())
        try? FileManager.default.createDirectory(atPath: foreign, withIntermediateDirectories: true)
        let updater = InstallWriter(name: "GoogleUpdater", path: "/Applications/Google Chrome.app/x/GoogleUpdater", team: "EQHXZ8M8AV")
        r.unrelated = [InstallUnrelated(path: foreign, writer: updater, owner: updater, count: 3, first: Date())]
        r.ended = Date()
        let done = InstallDetective.finalize(r, before: before, shellBefore: [:])
        check(String(localized: "another app's new folder stays out of the report"), !done.items.contains { $0.path == foreign } && done.unrelated?.count == 1)
        try? FileManager.default.removeItem(atPath: foreign)
        let (payload, _) = InstallDetective.aiPayload(done, note: nil)
        check(String(localized: "AI data: other apps' changes only as a count"), payload.compactString().contains("other_software_changes") && !payload.compactString().contains(h + "/"))
    }

    /// Replaced / changed / deleted items, their copies, following the app after the report, the AI payload.
    private static func undoAndFollowChecks(tag: String) {
        let fm = FileManager.default
        let h = InstallPaths.home
        let pref = h + "/Library/Preferences"
        let replaced = pref + "/io.lighthouse.\(tag).replaced.plist"
        let changed = pref + "/io.lighthouse.\(tag).changed.plist"
        let deleted = pref + "/io.lighthouse.\(tag).deleted.plist"
        for p in [replaced, changed, deleted] { fm.createFile(atPath: p, contents: Data("<plist>before</plist>".utf8)) }
        let before = InstallPaths.snapshot()
        var r = InstallReport(title: "Test", trigger: .manual, started: Date().addingTimeInterval(2.5))
        usleep(700_000)
        try? fm.removeItem(atPath: replaced)
        fm.createFile(atPath: replaced, contents: Data("<plist>new</plist>".utf8))
        try? Data("<plist>changed</plist>".utf8).write(to: URL(fileURLWithPath: changed))
        try? fm.removeItem(atPath: deleted)
        // As the live stream reports them: both were there before.
        r.items.append(InstallItem(path: changed, category: .preferences, status: .modified, touches: 1, processes: ["Test"], firstSeen: Date(), lastSeen: Date()))
        r.items.append(InstallItem(path: replaced, category: .preferences, status: .modified, touches: 2, processes: ["Test"], firstSeen: Date(), lastSeen: Date()))
        r.ended = Date()
        let done = InstallDetective.finalize(r, before: before, shellBefore: [:])
        let rep = done.items.first { $0.path == replaced }, ch = done.items.first { $0.path == changed }, del = done.items.first { $0.path == deleted }
        check(String(localized: "a replaced item is told apart"), rep?.status == .created && rep?.replaced == true, rep.map { "\($0.status) \($0.replaced ?? false)" } ?? String(localized: "none"))
        check(String(localized: "changed and deleted items found"), ch?.status == .modified && del?.status == .deleted,
              "\(ch.map { "\($0.status)" } ?? "-") / \(del.map { "\($0.status)" } ?? "-")")
        let cands = Set(InstallDetective.backupCandidates(done).map(\.path))
        check(String(localized: "copies are kept of replaced, changed and deleted items"), cands.isSuperset(of: [replaced, changed, deleted]), String(cands.count))
        var big = InstallItem(path: "/Applications/Big.app", category: .app, status: .modified, firstSeen: Date(), lastSeen: Date())
        big.size = 1_700_000_000
        var bigGone = big
        bigGone.status = .deleted
        var bigByInstaller = big
        bigByInstaller.processes = ["cp"]
        let bigCands = Set(InstallDetective.backupCandidates(InstallReport(title: "x", trigger: .manual, started: Date(), items: [big])).map(\.status))
        check(String(localized: "a big app that changed on its own is not copied; deleted or changed by the installer it is"),
              bigCands.isEmpty
              && InstallDetective.backupCandidates(InstallReport(title: "x", trigger: .manual, started: Date(), items: [bigGone])).count == 1
              && InstallDetective.backupCandidates(InstallReport(title: "x", trigger: .manual, started: Date(), items: [bigByInstaller])).count == 1)
        var repOther = InstallItem(path: h + "/Library/Preferences/other.plist", category: .preferences, status: .created, firstSeen: Date(), lastSeen: Date())
        repOther.replaced = true
        check(String(localized: "a replaced item (another app's file) is never offered for removal"),
              InstallReport(title: "x", trigger: .manual, started: Date(), items: [repOther]).removableItems.isEmpty)
        check(String(localized: "no copies of caches or temporary files"), !InstallDetective.backupCandidates(InstallReport(title: "x", trigger: .manual, started: Date(), items: [
            InstallItem(path: h + "/Library/Caches/x", category: .cache, status: .deleted, firstSeen: Date(), lastSeen: Date()),
            InstallItem(path: "§temp", category: .temp, status: .deleted, firstSeen: Date(), lastSeen: Date())])).contains { _ in true })
        check(String(localized: "home folder items are copied by the app"), InstallDetective.keptByApp(changed) && !InstallDetective.keptByApp("/Library/LaunchDaemons/x.plist"))
        // Copy out (here from the live disk instead of a snapshot: mount root "") and back.
        let store = NSTemporaryDirectory() + "wt-backup-\(tag)"
        let out = InstallDetective.copyOut([changed], from: "", to: store)
        let copy = store + changed
        check(String(localized: "a copy is made and measured"), out.saved[changed] != nil && fm.contents(atPath: copy) == Data("<plist>changed</plist>".utf8),
              out.errors.values.joined(separator: ", "))
        try? fm.removeItem(atPath: store)
        for p in [replaced, changed, deleted] { try? fm.removeItem(atPath: p) }

        // Following: a new item named after the app, a change inside its own item, its own item deleted.
        let id = UUID()
        let own = h + "/Library/Application Support/" + tag + "-own"
        try? fm.createDirectory(atPath: own, withIntermediateDirectories: true)
        var fr = InstallReport(title: tag, trigger: .manual, started: Date())
        fr.subjects = [InstallSubject(path: "/Applications/\(tag).app", name: tag, bundleID: "io.example.\(tag.lowercased())")]
        fr.items = [InstallItem(path: own, category: .support, status: .created, firstSeen: Date(), lastSeen: Date())]
        fr.id = id
        let tg = InstallFollowUp.target(for: fr)
        let named = h + "/Library/Application Support/io.example.\(tag.lowercased()).cache"
        try? fm.createDirectory(atPath: named, withIntermediateDirectories: true)
        let other = h + "/Library/Application Support/WTUnrelated-" + String(UUID().uuidString.prefix(6))
        try? fm.createDirectory(atPath: other, withIntermediateDirectories: true)
        var seen = Set<String>()
        func ev(_ p: String, _ op: String) -> FSActivityEvent { FSActivityEvent(time: Date(), pid: 0, process: "", op: op, path: p, bytes: 0) }
        let hits = InstallFollowUp.match([ev(own + "/state.db", "write"), ev(named, "mkdir"), ev(other, "mkdir")], targets: [tg],
                                         ownIndex: [own: [0]], reported: &seen)
        check(String(localized: "following: a write in its own files is counted"), hits.contains { $0.change.reason == .ownItemChanged && $0.change.item == own })
        check(String(localized: "following: a new item with the app's name is found"), hits.contains { $0.newItem && $0.change.item == named && $0.change.reason == .newItemNamed })
        check(String(localized: "following: other apps' new items are left out"), !hits.contains { $0.change.item == other })
        let again = InstallFollowUp.match([ev(named, "write")], targets: [tg], ownIndex: [own: [0]], reported: &seen)
        check(String(localized: "following: a new item counts once"), again.isEmpty)
        try? fm.removeItem(atPath: own)
        let gone = InstallFollowUp.match([ev(own, "rmdir")], targets: [tg], ownIndex: [own: [0]], reported: &seen)
        check(String(localized: "following: its own item deleted"), gone.first?.change.reason == .ownItemDeleted)
        check(String(localized: "following: an Apple-looking launch item running the app's files is caught"),
              InstallFollowUp.claims(name: "com.apple.spotlight.indexer.plist", program: own + "/mdworker_shared", target: tg) == true
              && InstallFollowUp.claims(name: "com.apple.foo.plist", program: "/usr/libexec/foo", target: tg) == nil)
        let hiddenOwn = h + "/Library/Application Support/.com.apple.\(tag.lowercased())-helper"
        var sr = fr
        sr.items.append(InstallItem(path: hiddenOwn, category: .support, status: .created, firstSeen: Date(), lastSeen: Date()))
        let stg = InstallFollowUp.target(for: sr)
        check(String(localized: "following: a Terminal line running the app's files is caught, however the path is written"),
              InstallFollowUp.shellLineMentions("\"$HOME/Library/Application Support/.com.apple.\(tag.lowercased())-helper/run\" &", target: stg)
              && InstallFollowUp.shellLineMentions("~/Library/Application\\ Support/.com.apple.\(tag.lowercased())-helper/run", target: stg)
              && !InstallFollowUp.shellLineMentions("export PATH=\"$HOME/.local/bin:$PATH\"", target: stg))
        check(String(localized: "hidden items in a home or /Users/Shared stay removable"),
              !InstallPaths.isSystemManaged("/Users/Shared/.cache-x") && !InstallPaths.isSystemManaged(h + "/Library/Application Support/.x"))
        check(String(localized: "hidden items in the home folder are an install place"),
              InstallPaths.classify(h + "/.miner-x/run").key == h + "/.miner-x" && InstallPaths.classify(h + "/.miner-x/run").category == .hidden
              && InstallPaths.classify(h + "/.zshrc").category == .shell && InstallPaths.classify(h + "/.local/bin/tool").category == .cli
              && InstallPaths.isUnderSnapshotRoot(h + "/.miner-x"))
        // A launch item's program in a folder born during the recording is part of the install.
        let payDir = h + "/Library/wt-payload-\(tag)/inner"
        try? fm.createDirectory(atPath: payDir, withIntermediateDirectories: true)
        fm.createFile(atPath: payDir + "/run", contents: Data())
        let plist = NSTemporaryDirectory() + "wt-\(tag).plist"
        if let pd = try? PropertyListSerialization.data(fromPropertyList: ["Label": "x", "ProgramArguments": [payDir + "/run"]], format: .xml, options: 0) {
            fm.createFile(atPath: plist, contents: pd)
        }
        let pay = InstallDetective.launchPayload(plist, items: [], since: Date().addingTimeInterval(-60))
        let sys = InstallDetective.launchPayload(plist, items: [InstallItem(path: InstallPaths.normalize(payDir), category: .other, status: .created,
                                                                            firstSeen: Date(), lastSeen: Date())], since: Date().addingTimeInterval(-60))
        check(String(localized: "a new launch item's program folder is part of the install"),
              pay?.key == h + "/Library/wt-payload-\(tag)" && pay?.category == .other && sys == nil, pay?.key ?? "nil")
        try? fm.removeItem(atPath: h + "/Library/wt-payload-\(tag)")
        try? fm.removeItem(atPath: plist)
        try? fm.removeItem(atPath: named)
        try? fm.removeItem(atPath: other)

        // AI: metadata only (home as ~, Terminal lines as counts), items addressable by id.
        var ar = fr
        ar.items.append(InstallItem(path: h + "/.zshrc", category: .shell, status: .modified, firstSeen: Date(), lastSeen: Date()))
        ar.shellChanges = [InstallShellChange(path: h + "/.zshrc", added: ["export SECRET_TOKEN=abc123"], removed: [], before: "old")]
        let (payload, ids) = InstallDetective.aiPayload(ar, note: nil)
        let text = payload.compactString()
        check(String(localized: "AI data: no file contents, no home path"), !text.contains("SECRET_TOKEN") && !text.contains(h + "/") && text.contains("lines_added"))
        check(String(localized: "AI data: items have ids"), ids.values.contains(own) && ids.count == ar.items.count)
    }

    private static func finish(_ path: String?) -> Bool {
        lines.append(failures == 0 ? String(localized: "OK") : String(localized: "\(failures) FAILED"))
        let text = lines.joined(separator: "\n") + "\n"
        if let path { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
        print(text, terminator: "")
        return failures == 0
    }
}
