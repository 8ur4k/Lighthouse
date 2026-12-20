import Foundation
import AppKit
import DiskArbitration
import LighthouseKit

/// "What did this app do to my Mac?" — records what an installation (and the app's first launch) adds, changes and
/// removes, and keeps a report for each one.
///
/// Cost: watching for installs is free (workspace notifications for mounted disk images, the Installer and app
/// launches, plus a kernel vnode watch on /Applications). The detailed file log (`fs_usage` in the privileged helper)
/// only runs while a recording is on. Every recording also lists the well-known places before and after, so the report
/// is complete even when the helper is missing or a file event was dropped.
@MainActor
@Observable
final class InstallDetective {
    var reports: [InstallReport] = []
    var live: InstallReport?
    var isRecording: Bool { live != nil }
    /// Seconds since the last relevant change during a recording (the "it looks finished" hint).
    var quietFor: TimeInterval = 0
    var finalizing = false
    var lastMessage: String?

    var autoDetect: Bool = UserDefaults.standard.object(forKey: "installAutoDetect") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoDetect, forKey: "installAutoDetect"); configureWatchers() }
    }
    /// Days a report is kept (0 = until deleted).
    var retentionDays: Int = UserDefaults.standard.object(forKey: "installRetention") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(retentionDays, forKey: "installRetention"); prune() }
    }
    /// Days a finished report keeps following its app for later changes (0 = off). Applies to new reports.
    var followDays: Int = UserDefaults.standard.object(forKey: "installFollowDays") as? Int ?? 7 {
        didSet { UserDefaults.standard.set(followDays, forKey: "installFollowDays") }
    }
    /// Reports whose deleted / replaced items are being copied out of the snapshot.
    var backingUp: Set<UUID> = []
    /// Whether the helper may mount snapshots (Full Disk Access); nil = unknown (no helper, or one older than build 4).
    var helperFullDiskAccess: Bool?
    /// Reports whose app is recorded at its next launch ("Record While It Runs").
    var armedReports: Set<UUID> = []
    /// The report open on the Install Detective screen.
    var shownReport: UUID?
    /// Reports the AI is reviewing.
    var aiReviewing: Set<UUID> = []

    // Following apps after their report (InstallFollowUp.swift) and undo copies (InstallUndo.swift)
    @ObservationIgnored let followUp = InstallFollowUp()
    @ObservationIgnored var followTimer: Timer?
    @ObservationIgnored var followedIDs: Set<UUID> = []
    @ObservationIgnored var shellSeen: [String: String?] = [:]
    @ObservationIgnored var laterDirty: Set<UUID> = []
    @ObservationIgnored var snapshotTask: Task<String?, Never>?

    // Session state
    @ObservationIgnored private var before: [String: Date] = [:]
    @ObservationIgnored private var shellBefore: [String: String] = [:]
    @ObservationIgnored private var btmBefore: [String: InstallLoginItem]?
    @ObservationIgnored private var relevantNames: Set<String> = []
    @ObservationIgnored private var subjectIDs: Set<String> = []
    @ObservationIgnored private var lastRelevant = Date()
    @ObservationIgnored private var sessionAlive: (() -> Bool)?
    @ObservationIgnored private var autoEnds = true
    @ObservationIgnored private var maxDuration: TimeInterval = 1800
    @ObservationIgnored private var minDuration: TimeInterval = 0
    @ObservationIgnored private var resumedReport = false
    @ObservationIgnored private var tickTimer: Timer?
    @ObservationIgnored private var dirty = false
    /// App-side FSEvents (what changed, no root needed) and the paths fs_usage already named a process for.
    @ObservationIgnored private var fsWatch: InstallFSEvents?
    @ObservationIgnored private var pendingFS: [FSActivityEvent] = []
    @ObservationIgnored private var seenByHelper: [String: Date] = [:]
    /// Endpoint Security: the process tree, what belongs to the recording (programs and places), and items only other
    /// installed software touched.
    @ObservationIgnored private var lineage = ProcessLineage()
    @ObservationIgnored private var seedPaths: Set<String> = []
    @ObservationIgnored private var programBefore: [String: Bool] = [:]
    @ObservationIgnored private var otherKeys: [String: Date] = [:]
    @ObservationIgnored private var esUsed = false
    @ObservationIgnored private var closing = false

    // Watchers
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var dirSources: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private var knownApps: Set<String> = []
    @ObservationIgnored private var appScanPending = false

    var app: AppModel { AppModel.shared }
    private var folder: URL { reportsFolder }
    var reportsFolder: URL { WT.userDataDir.appendingPathComponent("installs", isDirectory: true) }

    /// Processes that install things: their writes always count during a recording.
    nonisolated static let installerNames: Set<String> = [
        "Installer", "installer", "installd", "system_installd", "package_script_service", "package_script_s", "shove",
        "Installer Progress", "PackageKit", "pkgutil", "ditto", "cp", "mv", "rsync", "Finder", "hdiutil", "diskimages-helper",
        "diskimagesiod", "DiskImageMounter", "launchctl", "sh", "bash", "zsh", "dash", "python", "python3", "perl", "ruby", "osascript",
        "chmod", "chown", "ln", "mkdir", "rm", "unzip", "Archive Utility", "bsdtar", "tar", "xattr", "dscl", "sysadminctl",
        "smd", "sfltool", "touch", "plutil", "defaults", "install", "kmutil", "systemextensionsctl", "sysextd", "curl",
        "open", "App Store", "appstoreagent", "storedownloadd", "com.apple.StreamingUnzipService", "StreamingUnzipService",
        "com.apple.Streami", "Setapp", "brew", "ruby", "git",
    ]

    // MARK: Start / watchers

    /// False while the Install Detective module is removed: no watcher, no Full Disk Access check, no recording.
    @ObservationIgnored private(set) var active = false
    @ObservationIgnored private var startedOnce = false

    /// The module was removed: everything that watches stops (reports stay on disk).
    func suspend() {
        guard active else { return }
        active = false
        if live != nil { finishNow(reason: String(localized: "Recording stopped because Install Detective was removed")) }
        configureWatchers()
        refreshFollowUp()
    }

    func start() {
        active = true
        if startedOnce { configureWatchers(); refreshFollowUp(); return }
        startedOnce = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        load()
        prune()
        app.helper.fsSink = { [weak self] batch in self?.ingest(batch, fromHelper: true) }
        app.helper.esSink = { [weak self] batch in SelfMeter.measure("installs") { self?.ingestES(batch) } }
        configureWatchers()
        cleanUpSnapshots()
        refreshFollowUp()
        // The helper's Full Disk Access is watched all the time (not only while the screen is open): without it
        // recordings are paused and the sidebar shows it.
        if !WT.isDemo {
            Task { [weak self] in
                while let self {
                    if self.active { await self.checkFullDiskAccess() }
                    // Unknown (the helper is still connecting at launch): ask again soon, not in a minute — the
                    // sidebar mark appeared only once the screen itself was opened (1.6.13 (109)).
                    let wait: UInt64 = self.helperFullDiskAccess == nil ? 2 : (self.helperFullDiskAccess == false ? 10 : 60)
                    try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                }
            }
        }
        // Copies the helper keeps for reports deleted while it was away.
        Task { [weak self] in
            for _ in 0..<30 {
                guard let self else { return }
                if self.helperCanBackUp { self.pruneHelperBackups(); return }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    func prepareForExit() {
        if live != nil { finishNow(reason: String(localized: "Recording stopped while Lighthouse was quitting")) }
        if dirty, let r = live { save(r) }
        for id in laterDirty { if let r = reports.first(where: { $0.id == id }) { save(r) } }
        laterDirty = []
        followUp.stop()
    }

    private func configureWatchers() {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
        for s in dirSources { s.cancel() }
        dirSources.removeAll()
        guard active else { return }
        // First launches of recorded apps are always followed (cheap: a launch notification).
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let running = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let info = (running?.bundleIdentifier, running?.bundleURL?.path, running?.localizedName)
            MainActor.assumeIsolated { self?.appLaunched(bundleID: info.0, path: info.1, name: info.2) }
        })
        guard autoDetect else { return }
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let url { self?.volumeMounted(url) } }
        })
        knownApps = Set(listApps())
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.applicationsChanged() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            dirSources.append(src)
        }
    }

    private func listApps() -> [String] {
        var out: [String] = []
        for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where n.hasSuffix(".app") { out.append(dir + "/" + n) }
        }
        return out
    }

    private func applicationsChanged() {
        guard !appScanPending else { return }
        appScanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.appScanPending = false
                let now = Set(self.listApps())
                let fresh = now.subtracting(self.knownApps)
                // Known names stay known: an update that swaps a bundle is not an install.
                self.knownApps.formUnion(now)
                guard let first = fresh.sorted().first, self.live == nil else { return }
                let name = (first as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
                self.startRecording(trigger: .newApp, title: name, detail: InstallPaths.display(first), auto: true) {
                    false
                }
                // Its arrival started the recording, so the before listing already holds it: it is new all the same.
                for p in fresh { self.markArrived(p) }
            }
        }
    }

    private func volumeMounted(_ url: URL) {
        // A disk image opened while a recording runs: what runs from it belongs to the installation too.
        if live != nil {
            if isDiskImage(url) { seedPaths.insert(url.path) }
            return
        }
        guard isDiskImage(url) else { return }
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
        let installable = names.filter { $0.hasSuffix(".app") || $0.hasSuffix(".pkg") || $0.hasSuffix(".mpkg") }
        guard !installable.isEmpty else { return }
        let title = installable.first { $0.hasSuffix(".app") }.map { ($0 as NSString).deletingPathExtension } ?? url.lastPathComponent
        let path = url.path
        startRecording(trigger: .diskImage, title: title, detail: url.lastPathComponent, auto: true) {
            FileManager.default.fileExists(atPath: path)
        }
        seedPaths.insert(path)   // programs run from the disk image are the installer
    }

    private func isDiskImage(_ url: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let desc = DADiskCopyDescription(disk) as? [String: Any] else { return false }
        return Self.isDiskImageModel((desc[kDADiskDescriptionDeviceModelKey as String] as? String) ?? "")
    }

    /// Not a localized comparison: with a Turkish locale "Image" folds to "ımage" (dotless ı) and never matched,
    /// so disk images started no recording at all while the interface was Turkish.
    nonisolated static func isDiskImageModel(_ model: String) -> Bool {
        model.range(of: "disk image", options: .caseInsensitive, locale: nil) != nil
    }

    private func appLaunched(bundleID: String?, path: String?, name: String?) {
        if bundleID == "com.apple.installer" {
            guard autoDetect, live == nil else { return }
            startRecording(trigger: .package, title: String(localized: "Package installation"), detail: nil, auto: true) {
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.installer").contains { !$0.isTerminated }
            }
            return
        }
        // The new app opened while its install is still being recorded: the first launch joins this recording.
        if var r = live, let path, r.subjects.contains(where: { $0.path == path }), !r.firstLaunchRecorded {
            let now = Date()
            if !r.phases.isEmpty { r.phases[r.phases.count - 1].end = now }
            r.phases.append(InstallPhase(title: String(localized: "First launch: \(name ?? String(localized: "app"))"), start: now))
            r.firstLaunchRecorded = true
            live = r
            minDuration = 30
            lastRelevant = now
            return
        }
        // "Record While It Runs" was asked for this app.
        if live == nil, let path, let r = reports.first(where: { armedReports.contains($0.id) && $0.subjects.contains { $0.path == path } }) {
            resumeWhileRunning(r)
            return
        }
        // First launch of an app a report installed (within a week): follow it and add to that report.
        guard live == nil, let path, let idx = reports.firstIndex(where: { r in
            !r.firstLaunchRecorded && r.uninstalledAt == nil && Date().timeIntervalSince(r.ended ?? r.started) < 7 * 86_400
                && r.subjects.contains { $0.path == path }
        }) else { return }
        var r = reports[idx]
        r.firstLaunchRecorded = true
        reports[idx] = r
        resume(r, title: String(localized: "First launch: \(name ?? String(localized: "app"))"), pid: nil)
    }

    // MARK: Recording

    /// Starts a recording. `alive` says whether the thing that triggered it is still going (the disk image is mounted,
    /// the Installer runs…); an automatic recording ends once it is not and nothing relevant happened for a while.
    /// Recording waits for the helper's Full Disk Access: a report without undo copies would promise more than it can do.
    var recordingBlocked: Bool { helperFullDiskAccess == false }

    func startRecording(trigger: InstallTrigger, title: String, detail: String?, auto: Bool, alive: (() -> Bool)? = nil) {
        guard live == nil else { return }
        guard !recordingBlocked else {
            lastMessage = String(localized: "\(title) was not recorded: Install Detective needs Full Disk Access.")
            Notifier.shared.send(id: "attention-installs-skipped", title: String(localized: "An installation was not recorded"),
                                 body: String(localized: "\(title) — Install Detective is paused until the helper service has Full Disk Access."), cooldown: 60)
            return
        }
        var r = InstallReport(title: title, trigger: trigger, triggerDetail: detail, started: Date())
        r.phases = [InstallPhase(title: trigger == .firstLaunch ? String(localized: "First launch") : String(localized: "Installation"), start: r.started)]
        r.fileWatchMissing = !app.helper.isConnected
        beginSession(r, auto: auto, alive: alive)
        app.log(.security, String(localized: "Install Detective started recording"), detail: "\(trigger.title): \(title)", severity: 0)
        if auto {
            Notifier.shared.send(id: "install-\(r.id)", title: String(localized: "Watching an installation"), body: String(localized: "\(title) — Lighthouse is recording what the installation adds to your Mac."), cooldown: 0)
        }
    }

    /// An item that appeared just before the recording started (it was the trigger).
    private func markArrived(_ path: String) {
        guard var r = live else { return }
        before[path] = nil
        if !r.items.contains(where: { $0.path == path }) {
            let t = InstallPaths.birth(path)
            r.items.append(InstallItem(path: path, category: .app, status: .created, touches: 0, processes: [],
                                       firstSeen: max(t, r.started.addingTimeInterval(-60)), lastSeen: max(t, r.started.addingTimeInterval(-60))))
        }
        addSubject(path, to: &r)
        addSubjectNames(path)
        live = r
    }

    /// Opens a file (disk image, package, app, archive) and records what it does.
    func openAndRecord(_ url: URL) {
        guard !recordingBlocked else { return }
        let name = url.deletingPathExtension().lastPathComponent
        startRecording(trigger: .openedFile, title: name, detail: url.lastPathComponent, auto: false)
        seedPaths.insert(url.path)
        NSWorkspace.shared.open(url)
    }

    func resume(_ report: InstallReport, title: String, pid: Int32?, alive: (() -> Bool)? = nil, maxDuration maxTime: TimeInterval = 600) {
        guard !recordingBlocked else { return }
        var r = report
        r.ended = nil
        r.phases.append(InstallPhase(title: title, start: Date()))
        resumedReport = true
        beginSession(r, auto: true, alive: alive)
        minDuration = 30
        maxDuration = maxTime
        for s in r.subjects { addSubjectNames(s.path) }
        lastMessage = String(localized: "Watching \(title)")
    }

    private func beginSession(_ r: InstallReport, auto: Bool, alive: (() -> Bool)?) {
        live = r
        refreshFollowUp()   // a followed report being recorded again is left to the recording
        // A snapshot of the disk as it is now: what the install deletes or replaces can be kept from it.
        snapshotTask = WT.isDemo ? nil : Task.detached(priority: .userInitiated) { InstallDetective.createSnapshot() }
        autoEnds = auto
        sessionAlive = alive
        minDuration = 0
        maxDuration = auto ? 1800 : 6 * 3600
        relevantNames = Self.installerNames
        subjectIDs = []
        lastRelevant = Date()
        quietFor = 0
        before = InstallPaths.snapshot()
        shellBefore = [:]
        for f in InstallPaths.shellFiles {
            if let d = FileManager.default.contents(atPath: f), d.count < 200_000, let s = String(data: d, encoding: .utf8) { shellBefore[f] = s }
        }
        btmBefore = nil
        pendingFS = []
        seenByHelper = [:]
        lineage.reset()
        seedPaths = Set(r.subjects.map(\.path))
        programBefore = [:]
        otherKeys = [:]
        esUsed = false
        fsWatch?.stop()
        let w = InstallFSEvents { [weak self] evs in
            MainActor.assumeIsolated {
                guard let self, self.live != nil, !self.finalizing else { return }
                if self.pendingFS.count < 20_000 { self.pendingFS.append(contentsOf: evs) }
            }
        }
        w.start()
        fsWatch = w
        Task { [weak self] in
            await self?.app.helper.setDetectiveFS(true)
            if let items = await self?.loginItems() { self?.btmBefore = items }
        }
        tickTimer?.invalidate()
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { SelfMeter.measure("installs") { AppModel.shared.installs.tick() } } }
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    /// Ends the recording and writes the report.
    func finish(reason: String? = nil) {
        guard live != nil, !finalizing, !closing else { return }
        // The helper sends Endpoint Security events every half second: wait for the last batch, so a change made in the
        // final moment is judged with its program (not by FSEvents alone).
        if esUsed {
            closing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.closing = false
                    self.finishNow(reason: reason)
                }
            }
            return
        }
        finishNow(reason: reason)
    }

    private func finishNow(reason: String?) {
        guard live != nil, !finalizing else { return }
        drainFSEvents(all: true)
        reviveUnrelated()
        stopFSEvents()
        guard var r = live else { return }
        if esUsed {
            r.trace = "endpointSecurity"
            r.traceLost = app.helper.esLost > 0 ? app.helper.esLost : nil
            r.traceCapped = app.helper.esCapped > 0 ? app.helper.esCapped : nil
            r.traceNote = app.helper.esError
        } else if !r.fileWatchMissing {
            r.trace = "fsUsage"
            r.traceNote = app.helper.esError
        }
        finalizing = true
        tickTimer?.invalidate()
        tickTimer = nil
        let end = Date()
        r.ended = end
        if !r.phases.isEmpty { r.phases[r.phases.count - 1].end = end }
        let beforeSnap = before
        let shell = shellBefore
        let btm = btmBefore
        let wasResumed = resumedReport
        resumedReport = false
        let snap = snapshotTask
        snapshotTask = nil
        let follow = followDays
        Task {
            await app.helper.setDetectiveFS(false)
            let after = await loginItems()
            let done = await Task.detached(priority: .utility) {
                InstallDetective.finalize(r, before: beforeSnap, shellBefore: shell)
            }.value
            var report = done
            if let btm, let after {
                let added = after.filter { btm[$0.key] == nil }.map(\.value)
                for a in added where !report.loginItems.contains(a) { report.loginItems.append(a) }
            }
            self.finalizing = false
            self.live = nil
            self.sessionAlive = nil
            // An automatic recording in which nothing worth reporting happened leaves no report.
            if report.meaningfulItems.isEmpty && report.loginItems.isEmpty && report.shellChanges.isEmpty && !wasResumed
                && report.trigger != .manual && report.trigger != .openedFile {
                self.lastMessage = String(localized: "\(report.title): nothing lasting changed, no report kept.")
                if let snap { Task.detached(priority: .utility) { if let d = await snap.value { InstallDetective.deleteSnapshot(d) } } }
                self.refreshFollowUp()
                return
            }
            if !wasResumed && follow > 0 && report.followUntil == nil { report.followUntil = end.addingTimeInterval(Double(follow) * 86_400) }
            if let i = self.reports.firstIndex(where: { $0.id == report.id }) { self.reports[i] = report } else { self.reports.insert(report, at: 0) }
            self.save(report)
            self.refreshFollowUp()
            Task { await self.backUp(report.id, snapshot: snap) }
            self.lastMessage = reason
            let risky = report.riskyItems.count + report.loginItems.count
            self.app.log(.security, String(localized: "Install report ready: \(report.title)"),
                         detail: String(localized: "\(report.created.count) items added\(risky > 0 ? String(localized: ", \(risky) changes need attention") : "")"), severity: risky > 0 ? 1 : 0)
            if report.trigger != .manual {
                Notifier.shared.send(id: "install-done-\(report.id)", title: String(localized: "Install report ready"),
                                     body: String(localized: "\(report.title): \(report.created.count) items added") + (risky > 0 ? String(localized: ", \(risky) of them run at startup or change the system.") : "."),
                                     cooldown: 0)
            }
        }
    }

    /// Stops without keeping anything.
    func discard() {
        guard live != nil else { return }
        tickTimer?.invalidate()
        tickTimer = nil
        live = nil
        sessionAlive = nil
        resumedReport = false
        stopFSEvents()
        if let snap = snapshotTask { Task.detached(priority: .utility) { if let d = await snap.value { InstallDetective.deleteSnapshot(d) } } }
        snapshotTask = nil
        refreshFollowUp()
        Task { await app.helper.setDetectiveFS(false) }
    }

    private func stopFSEvents() {
        fsWatch?.stop()
        fsWatch = nil
        pendingFS = []
        seenByHelper = [:]
    }

    /// FSEvents arrive before the helper's batch for the same write: they wait ~2 s, and a path the helper reported
    /// (with its process) in the meantime is not counted twice.
    private func drainFSEvents(all: Bool = false) {
        guard !pendingFS.isEmpty else { return }
        let now = Date()
        let ready = all ? pendingFS : pendingFS.filter { now.timeIntervalSince($0.time) >= 2 }
        guard !ready.isEmpty else { return }
        pendingFS.removeFirst(ready.count)
        let fresh = ready.filter { e in
            guard let seen = seenByHelper[InstallPaths.normalize(e.path)] else { return true }
            return abs(seen.timeIntervalSince(e.time)) > 6
        }
        seenByHelper = seenByHelper.filter { now.timeIntervalSince($0.value) < 20 }
        if !fresh.isEmpty { ingest(fresh, fromHelper: false) }
    }

    private func tick() {
        drainFSEvents()
        guard var r = live, !finalizing else { return }
        let now = Date()
        quietFor = now.timeIntervalSince(lastRelevant)
        // Network: what the installer and the new app talk to.
        let subjectPaths = Set(r.subjects.map(\.path))
        var changed = false
        for f in app.network.flows where subjectPaths.contains(f.appKey) || Self.installerNames.contains(f.procName) && f.procName != "Finder" {
            guard !f.remoteAddr.isEmpty, f.remoteAddr != "*" else { continue }
            let host = f.host ?? f.remoteAddr
            let bytes = f.bytesIn + f.bytesOut
            if let i = r.hosts.firstIndex(where: { $0.host == host && $0.process == f.appName }) {
                if bytes > r.hosts[i].bytes { r.hosts[i].bytes = bytes; changed = true }
            } else if r.hosts.count < 300 {
                r.hosts.append(InstallHost(host: host, process: f.appName, bytes: bytes))
                changed = true
            }
        }
        if changed { live = r }
        if dirty { save(r); dirty = false }

        guard autoEnds else { return }
        let elapsed = now.timeIntervalSince(r.phases.last?.start ?? r.started)
        guard elapsed >= minDuration else { return }
        let alive = sessionAlive?() ?? false
        let quietLimit: TimeInterval = alive ? 180 : 25
        if quietFor > quietLimit || elapsed > maxDuration {
            finish(reason: alive ? String(localized: "Recording finished because nothing changed for a while.") : String(localized: "Installation finished; the report is ready."))
        }
    }

    // MARK: File events

    /// Endpoint Security events: every write gets its exact program and, from the process tree, its origin.
    private func ingestES(_ batch: [ESEvent]) {
        guard live != nil, !finalizing else { return }
        esUsed = true
        let home = InstallPaths.home
        var out: [FSActivityEvent] = []
        for e in batch {
            lineage.note(e)
            switch e.op {
            case "fork", "exec", "exit", "mount", "unmount", "btm_add", "btm_remove": continue
            default: break
            }
            guard !Self.isOwnProgram(e.exe), !e.path.isEmpty else { continue }
            let chain = lineage.chain(e.pid)
            guard !chain.contains(where: { Self.isOwnProgram($0.exe) }) else { continue }
            let (origin, hit) = ProcessLineage.origin(chain, home: home, isSeed: { [unowned self] in self.isSeed($0) },
                                                      existedBefore: { [unowned self] in self.programExistedBefore($0) })
            let writer = chain.first.map(InstallWriter.init) ?? InstallWriter(name: (e.exe as NSString).lastPathComponent, path: e.exe, apple: e.platform)
            let owner = origin == .other ? hit.map(InstallWriter.init) : nil
            // Something new the installation creates is part of it at once: a program in it that runs in the same
            // batch (an app copied and started within half a second) must already count.
            if origin != .other, e.op == "create" || e.op == "rename" || e.op == "clone" || e.op == "copyfile" {
                let (key, category, _) = InstallPaths.classify(InstallPaths.normalize(e.path))
                if before[key] == nil, category != .temp, category != .cache, category != .logs, category != .other,
                   !InstallPaths.isNoise(key), !key.isEmpty {
                    seedPaths.insert(key)
                }
            }
            func add(_ path: String, _ op: String) {
                out.append(FSActivityEvent(time: e.time, pid: e.pid, process: writer.name, op: op, path: path, bytes: 0,
                                           writer: writer, origin: origin, owner: owner))
            }
            switch e.op {
            case "rename":
                add(e.path, "rename")
                if !e.path2.isEmpty, InstallPaths.classify(InstallPaths.normalize(e.path2)).0 != InstallPaths.classify(InstallPaths.normalize(e.path)).0 {
                    add(e.path2, "unlink")   // moved away from where it was
                }
            case "exchangedata":
                add(e.path, "exchangedata")
                if !e.path2.isEmpty { add(e.path2, "exchangedata") }
            default:
                add(e.path, e.fsOp)
            }
        }
        if !out.isEmpty { ingest(out, fromHelper: true) }
    }

    nonisolated static func isOwnProgram(_ exe: String) -> Bool {
        exe.contains("/Lighthouse.app/") || exe.hasPrefix(WT.helperInstallPath) || exe.contains("/Lighthouse Replay.app/")
            || exe.hasPrefix(DPI.installPath)
    }

    /// A program or place that belongs to what is being recorded.
    private func isSeed(_ path: String) -> Bool {
        let p = InstallPaths.normalize(path)
        return seedPaths.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    private func programExistedBefore(_ path: String) -> Bool {
        if let v = programBefore[path] { return v }
        let started = live?.started ?? Date()
        let birth = InstallPaths.birth(path)
        let v = birth != .distantPast && birth < started.addingTimeInterval(-2)
        if programBefore.count < 5000 { programBefore[path] = v }
        return v
    }

    private func ingest(_ batch: [FSActivityEvent], fromHelper: Bool) {
        guard var r = live, !finalizing else { return }
        var any = false
        let now = Date()
        for e in batch {
            guard FSUsageOp.isChange(e.op) else { continue }
            let path = InstallPaths.normalize(e.path)
            guard path.hasPrefix("/"), !InstallPaths.isNoise(path) else { continue }
            if ["Lighthouse", "lighthouse-mcp"].contains(e.process) || e.process.hasPrefix("LighthouseHelp") { continue }
            if path.hasPrefix(InstallPaths.normalize(WT.userDataDir.path)) { continue }   // our own reports
            let (key, category, _) = InstallPaths.classify(path)
            if fromHelper && seenByHelper.count < 50_000 { seenByHelper[path] = now }
            var origin = e.origin
            if origin == .other, let owner = e.owner {
                if isSeed(path) {
                    // Installed software writing into the recorded app or into something this install added: it is the
                    // installer (an app manager such as Setapp); what it did so far comes back at the end.
                    seedPaths.insert(owner.path)
                    origin = .install
                } else {
                    // Only places installs use are worth showing (a project folder of another app never counts anyway).
                    if category != .other && category != .temp {
                        noteUnrelated(&r, key: key, writer: e.writer ?? owner, owner: owner, time: e.time, deleted: FSUsageOp.isDelete(e.op) && path == key)
                    }
                    otherKeys[key] = now
                    continue
                }
            }
            // macOS's preferences service writes an app's settings for it: a file named after the new app is the install's.
            if origin == .system, e.writer?.name == "cfprefsd", path.contains("/Preferences/"),
               subjectIDs.contains(where: { (path as NSString).lastPathComponent.hasPrefix($0 + ".") }) {
                origin = .install
            }
            // FSEvents (no process) for an item only other installed software has been writing: theirs too.
            if !fromHelper, esUsed, let seen = otherKeys[key], now.timeIntervalSince(seen) < 30, !r.items.contains(where: { $0.path == key }) {
                if let i = r.unrelated?.firstIndex(where: { $0.path == key }) { r.unrelated?[i].count += 1 }
                continue
            }
            // With Endpoint Security the writer is known: names are no longer guessed from (a "bash" writing a temporary
            // file somewhere is not an installer just because of its name).
            guard origin == .install || isRelevant(process: e.process, path: path, key: key, category: category, items: r.items,
                                                    exact: origin == .system) else {
                r.otherEventCount += 1
                continue
            }
            any = true
            r.eventCount += 1
            if !e.process.isEmpty { r.processes[e.process, default: 0] += 1 }
            if r.events.count < InstallReport.maxEvents {
                r.events.append(InstallEvent(t: e.time, process: e.process, op: e.op, path: path, item: key))
            }
            if let i = r.items.firstIndex(where: { $0.path == key }) {
                r.items[i].touches += 1
                r.items[i].lastSeen = e.time
                if !e.process.isEmpty && !r.items[i].processes.contains(e.process) && r.items[i].processes.count < 8 { r.items[i].processes.append(e.process) }
                Self.noteWriter(&r.items[i], e.writer, origin)
                if FSUsageOp.isDelete(e.op) && path == key { r.items[i].status = .deleted }
                else if r.items[i].status == .deleted && !FSUsageOp.isDelete(e.op) { r.items[i].status = before[key] == nil ? .created : .modified }
            } else {
                let existed = before[key] != nil || (!InstallPaths.isUnderSnapshotRoot(key) && InstallPaths.birth(key) < r.started.addingTimeInterval(-2)
                                                     && InstallPaths.exists(key))
                let status: InstallItemStatus = category == .temp ? .temporary
                    : (FSUsageOp.isDelete(e.op) && path == key ? .deleted : (existed ? .modified : .created))
                var item = InstallItem(path: key, category: category, status: status, touches: 1, processes: e.process.isEmpty ? [] : [e.process],
                                       firstSeen: e.time, lastSeen: e.time)
                Self.noteWriter(&item, e.writer, origin)
                r.items.append(item)
                if category == .app && key.hasSuffix(".app") && status == .created { addSubject(key, to: &r) }
                // A program the install put down is the install when it runs.
                if status == .created && category != .temp && category != .cache && category != .logs { seedPaths.insert(key) }
            }
        }
        if any {
            lastRelevant = Date()
            quietFor = 0
            dirty = true
        }
        live = r
    }

    nonisolated static func noteWriter(_ item: inout InstallItem, _ w: InstallWriter?, _ origin: InstallOrigin?) {
        if let w, !(item.writers ?? []).contains(w), (item.writers ?? []).count < 6 { item.writers = (item.writers ?? []) + [w] }
        if origin == .install { item.origin = .install } else if origin == .system && item.origin == nil { item.origin = .system }
    }

    private func noteUnrelated(_ r: inout InstallReport, key: String, writer: InstallWriter, owner: InstallWriter, time: Date, deleted: Bool) {
        var list = r.unrelated ?? []
        if let i = list.firstIndex(where: { $0.path == key && $0.owner.path == owner.path }) {
            list[i].count += 1
            list[i].deleted = deleted ? true : nil
        } else if list.count < 500 {
            list.append(InstallUnrelated(path: key, writer: writer, owner: owner, count: 1, first: time, deleted: deleted ? true : nil))
        }
        r.unrelated = list
    }

    /// At the end: what software that turned out to be the installer did before that became clear goes back in.
    private func reviveUnrelated() {
        guard let r = live, let list = r.unrelated, !list.isEmpty else { return }
        let back = list.filter { isSeed($0.owner.path) }
        guard !back.isEmpty else { return }
        live?.unrelated = list.filter { !isSeed($0.owner.path) }
        ingest(back.map { FSActivityEvent(time: $0.first, pid: 0, process: $0.writer.name, op: $0.deleted == true ? "unlink" : "write", path: $0.path,
                                          bytes: 0, writer: $0.writer, origin: .install, owner: nil) }, fromHelper: true)
    }

    /// The installer itself: its writes count anywhere.
    static let coreInstallers: Set<String> = ["Installer", "installer", "installd", "system_installd", "package_script_service",
                                              "package_script_s", "shove", "PackageKit", "Installer Progress"]

    private func isRelevant(process: String, path: String, key: String, category: InstallCategory, items: [InstallItem], exact: Bool = false) -> Bool {
        if InstallPaths.isSensitive(path) { return true }
        let short = String(process.prefix(15))
        let named = !exact && !process.isEmpty && (relevantNames.contains(process) || relevantNames.contains(short))
        let installerName = Self.installerNames.contains(process) || Self.installerNames.contains(short)
        // The recorded app (and its helpers) may write anywhere, e.g. a dot folder in the home folder.
        if named && !installerName { return true }
        if !exact && (Self.coreInstallers.contains(process) || Self.coreInstallers.contains(short)) { return true }
        // Everything else only counts in the places installs use (a shell or git writing in a project folder does not).
        guard category != .other, category != .temp || named else { return false }
        if named { return true }
        // Something new appeared in an install place during the recording (whoever wrote it: an installer's script,
        // a just-launched app's child process…). Apple's own new folders are left out.
        let name = (key as NSString).lastPathComponent
        if InstallPaths.isUnderSnapshotRoot(key) && before[key] == nil && !name.hasPrefix("com.apple.") {
            return true
        }
        // A later change to an item this recording already found new.
        if items.contains(where: { $0.path == key && $0.status == .created }) { return true }
        // Preferences written on an app's behalf.
        if process == "cfprefsd", path.contains("/Preferences/"), subjectIDs.contains(where: { path.contains($0) }) { return true }
        return false
    }

    private func addSubject(_ path: String, to r: inout InstallReport) {
        seedPaths.insert(path)
        guard !r.subjects.contains(where: { $0.path == path }) else { return }
        let b = Bundle(path: path)
        let info = b?.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        r.subjects.append(InstallSubject(path: path, name: name, bundleID: b?.bundleIdentifier, version: info["CFBundleShortVersionString"] as? String))
        if r.trigger == .package || r.trigger == .manual, r.subjects.count == 1 { r.title = name }
        addSubjectNames(path)
    }

    /// The executables of an app (main, helpers, login items, XPC services) count as "the app" in the file log.
    private func addSubjectNames(_ path: String) {
        if let id = Bundle(path: path)?.bundleIdentifier { subjectIDs.insert(id) }
        let fm = FileManager.default
        var dirs = [path + "/Contents/MacOS", path + "/Contents/Library/LaunchServices", path + "/Contents/Helpers", path + "/Contents/Resources"]
        for sub in ["/Contents/Library/LoginItems", "/Contents/Frameworks", "/Contents/XPCServices", "/Contents/Helpers", "/Contents/Library/SystemExtensions"] {
            for n in (try? fm.contentsOfDirectory(atPath: path + sub)) ?? [] where n.hasSuffix(".app") || n.hasSuffix(".xpc") || n.hasSuffix(".systemextension") {
                dirs.append(path + sub + "/" + n + "/Contents/MacOS")
                if let id = Bundle(path: path + sub + "/" + n)?.bundleIdentifier { subjectIDs.insert(id) }
            }
        }
        for d in dirs {
            for n in (try? fm.contentsOfDirectory(atPath: d)) ?? [] {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: d + "/" + n, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: d + "/" + n) else { continue }
                relevantNames.insert(n)
                relevantNames.insert(String(n.prefix(15)))
            }
        }
    }

    // MARK: Background task management (login items)

    private func loginItems() async -> [String: InstallLoginItem]? {
        guard app.helper.isConnected, let res = try? await app.helper.request(HelperCmd.btm, [:], timeout: 60),
              let out = res["output"]?.stringValue else { return nil }
        return Self.parseBTM(out)
    }

    nonisolated static func parseBTM(_ text: String) -> [String: InstallLoginItem] {
        var out: [String: InstallLoginItem] = [:]
        var name = "", ident = "", url = "", type = ""
        func flush() {
            guard !ident.isEmpty || !url.isEmpty else { return }
            let key = ident + "|" + url
            // Legacy agents have no name and an identifier made from the program ("16.true" for /usr/bin/true): their
            // plist's file name says what they are.
            // sfltool writes the URL either as file:// or as a plain path.
            let filePath: String? = url.hasPrefix("/") ? url : (URL(string: url).flatMap { $0.isFileURL ? $0.path : nil })
            var display = name
            if let fp = filePath, fp.hasSuffix(".plist") {
                display = ((fp as NSString).lastPathComponent as NSString).deletingPathExtension
            } else if display.isEmpty || display == "(null)" {
                display = ident.isEmpty ? url : ident
                if let dot = display.firstIndex(of: "."), display[..<dot].allSatisfy(\.isNumber) { display = String(display[display.index(after: dot)...]) }
            }
            var detail = type
            if !url.isEmpty && url != "(null)" { detail += (detail.isEmpty ? "" : " · ") + (filePath ?? url) }
            out[key] = InstallLoginItem(name: display, detail: detail)
        }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") && line.hasSuffix(":") {
                flush()
                name = ""; ident = ""; url = ""; type = ""
                continue
            }
            func value(_ k: String) -> String? { line.hasPrefix(k) ? String(line.dropFirst(k.count)).trimmingCharacters(in: .whitespaces) : nil }
            if let v = value("Name:") { name = v }
            else if let v = value("Identifier:") { ident = v }
            else if let v = value("URL:") { url = v }
            else if let v = value("Type:") { type = v.components(separatedBy: " (").first ?? v }
        }
        flush()
        return out
    }

    // MARK: Finalize (background)

    nonisolated static func finalize(_ report: InstallReport, before: [String: Date], shellBefore: [String: String]) -> InstallReport {
        var r = report
        let start = r.started.addingTimeInterval(-2)
        let fm = FileManager.default

        // 1. The before/after listing: anything new in the known places the file log missed.
        let after = InstallPaths.snapshot()
        // Items only other installed software touched (proven by Endpoint Security) are not the install's.
        if let u = r.unrelated {
            let keys = Set(r.items.map(\.path))
            r.unrelated = u.filter { !keys.contains($0.path) }
            if r.unrelated?.isEmpty == true { r.unrelated = nil }
        }
        let unrelatedKeys = Set((r.unrelated ?? []).map(\.path))
        let endedAt = (r.ended ?? Date()).addingTimeInterval(1)
        for (key, birth) in after where before[key] == nil && !r.items.contains(where: { $0.path == key }) && !unrelatedKeys.contains(key)
            && birth <= endedAt {
            let (_, category, _) = InstallPaths.classify(key)
            r.items.append(InstallItem(path: key, category: category, status: .created, touches: 0, processes: [],
                                       firstSeen: max(birth, r.started), lastSeen: max(birth, r.started)))
        }
        for key in before.keys where after[key] == nil && !r.items.contains(where: { $0.path == key }) && !unrelatedKeys.contains(key) {
            // Only report deletions in places the recording could have caused (not the whole Library churn).
            let (_, category, _) = InstallPaths.classify(key)
            guard category != .cache && category != .logs else { continue }
            r.items.append(InstallItem(path: key, category: category, status: .deleted, firstSeen: r.started, lastSeen: r.ended ?? Date()))
        }

        // 1b. What a new launch item runs: a program placed outside the known places (a hidden folder, ~/Music/…) is
        // part of the install too, so it can be removed with it.
        for it in r.items where (it.category == .launchAgent || it.category == .launchDaemon) && before[it.path] == nil {
            if let p = launchPayload(it.path, items: r.items, since: start), !r.items.contains(where: { $0.path == p.key }) {
                let t = max(InstallPaths.birth(p.key), r.started)
                r.items.append(InstallItem(path: p.key, category: p.category, status: .created, touches: 0, processes: [], firstSeen: t, lastSeen: t))
            }
        }

        // 2. Final state of every item.
        for i in r.items.indices {
            let key = r.items[i].path
            guard r.items[i].category != .temp else { continue }
            let exists = InstallPaths.exists(key)
            let known = InstallPaths.isUnderSnapshotRoot(key)
            let existedBefore = known ? before[key] != nil : (InstallPaths.birth(key) < start && exists) || r.items[i].status == .modified
            if exists {
                let born = InstallPaths.birth(key)
                r.items[i].status = (!existedBefore || born >= start) ? .created : .modified
                // There before, born again during the recording: the install replaced it (an older version is gone).
                if existedBefore && born >= start && r.items[i].later != true { r.items[i].replaced = true }
                r.items[i].size = InstallPaths.size(of: key)
            } else {
                r.items[i].status = existedBefore ? .deleted : .temporary
            }
            if r.items[i].category == .launchAgent || r.items[i].category == .launchDaemon, exists {
                r.items[i].detail = launchSummary(key)
            }
        }
        // Items of the "other" kind that were only temporary are noise.
        r.items.removeAll { ($0.category == .other || $0.category == .hidden) && $0.status == .temporary }

        // 3. Apps: names, versions, signer.
        for it in r.items where it.category == .app && it.status == .created && it.path.hasSuffix(".app") && !r.subjects.contains(where: { $0.path == it.path }) {
            let b = Bundle(path: it.path)
            let info = b?.infoDictionary ?? [:]
            r.subjects.append(InstallSubject(path: it.path, name: (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                                             ?? (it.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: ""),
                                             bundleID: b?.bundleIdentifier, version: info["CFBundleShortVersionString"] as? String))
        }
        for i in r.subjects.indices {
            let p = r.subjects[i].path
            if let b = Bundle(path: p) {
                r.subjects[i].version = r.subjects[i].version ?? (b.infoDictionary?["CFBundleShortVersionString"] as? String)
                r.subjects[i].bundleID = r.subjects[i].bundleID ?? b.bundleIdentifier
            }
            r.subjects[i].size = r.items.first { $0.path == p }?.size ?? InstallPaths.size(of: p)
            let sig = SignatureCache.shared.lookupSync(p)
            r.subjects[i].signer = sig.label + (sig.authority.map { " · \($0)" } ?? "")
        }
        if r.title == String(localized: "Package installation") || r.title.isEmpty, let s = r.subjects.first { r.title = s.name }

        // 4. Package receipts: exact file lists from the system.
        for it in r.items where it.category == .receipt && it.status == .created {
            let id = (it.path as NSString).lastPathComponent
            guard !r.receipts.contains(where: { $0.id == id }) else { continue }
            let info = run("/usr/sbin/pkgutil", ["--pkg-info-plist", id])
            var version: String?, location: String?
            if let d = info.data(using: .utf8), let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] {
                version = pl["pkg-version"] as? String
                location = (pl["install-location"] as? String) ?? (pl["volume"] as? String)
            }
            let files = run("/usr/sbin/pkgutil", ["--only-files", "--files", id]).split(separator: "\n").count
            r.receipts.append(InstallReceipt(id: id, version: version, location: location, files: files))
            if r.title == String(localized: "Package installation") { r.title = id }
        }
        for i in r.items.indices where r.items[i].category == .receipt {
            let id = (r.items[i].path as NSString).lastPathComponent
            if let rc = r.receipts.first(where: { $0.id == id }) {
                r.items[i].detail = String(localized: "Package \(rc.id)") + (rc.version.map { String(localized: " · version \($0)") } ?? "") + String(localized: " · \(rc.files) files")
            }
        }

        // 5. Terminal start-up files: which lines came and went.
        for f in InstallPaths.shellFiles {
            let now = fm.contents(atPath: f).flatMap { String(data: $0, encoding: .utf8) }
            let old = shellBefore[f]
            guard now != old else { continue }
            let oldLines = (old ?? "").components(separatedBy: "\n"), newLines = (now ?? "").components(separatedBy: "\n")
            let diff = newLines.difference(from: oldLines)
            var added: [String] = [], removed: [String] = []
            for c in diff {
                switch c {
                case .insert(_, let l, _): if !l.trimmingCharacters(in: .whitespaces).isEmpty { added.append(l) }
                case .remove(_, let l, _): if !l.trimmingCharacters(in: .whitespaces).isEmpty { removed.append(l) }
                }
            }
            guard !added.isEmpty || !removed.isEmpty else { continue }
            if let i = r.shellChanges.firstIndex(where: { $0.path == f }) {
                r.shellChanges[i].added += added
                r.shellChanges[i].removed += removed
            } else {
                r.shellChanges.append(InstallShellChange(path: f, added: added, removed: removed, before: old))
            }
            if !r.items.contains(where: { $0.path == f }) {
                r.items.append(InstallItem(path: f, category: .shell, status: old == nil ? .created : .modified, firstSeen: r.started, lastSeen: r.ended ?? Date()))
            }
        }

        r.items.sort { a, b in
            if a.category.risk != b.category.risk { return a.category.risk > b.category.risk }
            if a.status != b.status { return a.status == .created }
            return a.size > b.size
        }
        r.events.sort { $0.t < $1.t }
        return r
    }

    /// The item holding a launch plist's program when the install put it outside its other items: the item under a
    /// known place, elsewhere the highest folder born during the recording. System programs and older files are not.
    nonisolated static func launchPayload(_ plist: String, items: [InstallItem], since start: Date) -> (key: String, category: InstallCategory)? {
        guard let prog = InstallFollowUp.launchProgram(plist).map(InstallPaths.normalize), prog.hasPrefix("/") else { return nil }
        let system = ["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/usr/lib/", "/bin/", "/sbin/", "/Library/Apple/"]
        guard !system.contains(where: { prog.hasPrefix($0) }), InstallPaths.exists(prog),
              !items.contains(where: { prog == $0.path || prog.hasPrefix($0.path + "/") }) else { return nil }
        let (key, category, _) = InstallPaths.classify(prog)
        if category != .other {
            guard category != .temp, InstallPaths.birth(key) >= start else { return nil }
            return (key, category)
        }
        guard InstallPaths.birth(prog) >= start else { return nil }
        var best = prog
        var cur = (prog as NSString).deletingLastPathComponent
        let stops: Set<String> = ["/", "/Users", InstallPaths.home, "/private", "/private/var", "/Library", "/Volumes"]
        while !stops.contains(cur), InstallPaths.birth(cur) >= start {
            best = cur
            cur = (cur as NSString).deletingLastPathComponent
        }
        return (best, .other)
    }

    nonisolated static func launchSummary(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path),
              let pl = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        var parts: [String] = []
        let prog = (pl["Program"] as? String) ?? (pl["ProgramArguments"] as? [String])?.first ?? (pl["BundleProgram"] as? String)
        if let prog { parts.append(String(localized: "Runs: \(InstallPaths.display(prog))")) }
        if (pl["RunAtLoad"] as? Bool) == true { parts.append(String(localized: "starts at startup")) }
        if pl["KeepAlive"] != nil, (pl["KeepAlive"] as? Bool) != false { parts.append(String(localized: "restarts if it quits")) }
        if let i = pl["StartInterval"] as? Int { parts.append(String(localized: "every \(i) s")) }
        if pl["StartCalendarInterval"] != nil { parts.append(String(localized: "scheduled")) }
        if pl["WatchPaths"] != nil { parts.append(String(localized: "when a file changes")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        OwnChildren.add(p.processIdentifier)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Clean uninstall

    struct UninstallResult {
        var removed: [String] = []
        var restored: [String] = []
        var failed: [(String, String)] = []
    }

    /// Removes what the install added: quits the app, unloads its launch items, moves user files to the Trash and asks
    /// the helper for the root-owned ones (permanent; those places are on the helper's allowed list).
    func uninstall(_ reportID: UUID, items: [InstallItem], restore: [InstallItem] = []) async -> UninstallResult {
        var result = UninstallResult()
        guard let report = reports.first(where: { $0.id == reportID }) else { return result }
        // 1. Quit the app(s).
        for s in report.subjects {
            for ra in NSWorkspace.shared.runningApplications where ra.bundleURL?.path == s.path { ra.terminate() }
        }
        try? await Task.sleep(nanoseconds: 800_000_000)
        let uid = getuid()
        var needRoot: [String] = []
        for it in items {
            // 2. Launch items: stop them first.
            if it.category == .launchAgent || it.category == .launchDaemon {
                let label = (FileManager.default.contents(atPath: it.path).flatMap {
                    try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
                })?["Label"] as? String
                if it.path.hasPrefix(InstallPaths.home) {
                    if let label { _ = Self.run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"]) }
                } else if app.helper.isConnected {
                    do {
                        _ = try await app.helper.request(HelperCmd.disableLaunchItem, ["path": .string(it.path), "label": .string(label ?? "")], timeout: 30)
                        result.removed.append(it.path)
                        continue
                    } catch {
                        result.failed.append((it.path, error.localizedDescription))
                        continue
                    }
                }
            }
            // 3. To the Trash when we can.
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: it.path), resultingItemURL: nil)
                result.removed.append(it.path)
            } catch {
                needRoot.append(it.path)
            }
        }
        // 4. Root-owned leftovers via the helper.
        if !needRoot.isEmpty {
            if app.helper.isConnected, let res = try? await app.helper.request(HelperCmd.deletePaths, ["paths": .array(needRoot.map { .string($0) })], timeout: 120) {
                let deleted = Set((res["deleted"]?.arrayValue ?? []).compactMap(\.stringValue))
                let errs = res["errors"]?.objectValue ?? [:]
                for p in needRoot {
                    if deleted.contains(p) { result.removed.append(p) } else { result.failed.append((p, errs[p]?.stringValue ?? String(localized: "Could not delete"))) }
                }
            } else {
                for p in needRoot { result.failed.append((p, String(localized: "Administrator permission needed (helper service not installed)"))) }
            }
        }
        // 5. Put back what the install deleted, replaced or changed (from the copies kept with the report).
        await restoreBackups(reportID, items: restore, result: &result)
        // 6. Mark the report.
        let now = Date()
        guard let idx = reports.firstIndex(where: { $0.id == reportID }) else { return result }
        var r = reports[idx]
        for i in r.items.indices where result.removed.contains(r.items[i].path) && r.items[i].backup?.restoredAt == nil { r.items[i].removedAt = now }
        for i in r.items.indices where result.restored.contains(r.items[i].path) { r.items[i].backup?.restoredAt = now; r.items[i].removedAt = nil }
        if r.removableItems.isEmpty { r.uninstalledAt = now }
        reports[idx] = r
        save(r)
        refreshFollowUp()
        app.log(.storage, String(localized: "\(r.title) removed without leftovers"), detail: String(localized: "\(result.removed.count) items removed") + (result.restored.isEmpty ? "" : String(localized: ", \(result.restored.count) earlier items put back")) + (result.failed.isEmpty ? "" : String(localized: ", \(result.failed.count) items could not be removed")), severity: 1)
        return result
    }

    /// Puts a terminal start-up file back the way it was before the install (the current one is kept in the data folder).
    func restoreShell(_ reportID: UUID, path: String) -> String? {
        guard let idx = reports.firstIndex(where: { $0.id == reportID }),
              let ci = reports[idx].shellChanges.firstIndex(where: { $0.path == path }) else { return String(localized: "Not found") }
        let change = reports[idx].shellChanges[ci]
        let fm = FileManager.default
        let backupDir = WT.userDataDir.appendingPathComponent("shell-backups", isDirectory: true)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        if fm.fileExists(atPath: path) {
            try? fm.copyItem(atPath: path, toPath: backupDir.appendingPathComponent((path as NSString).lastPathComponent + "-" + stamp).path)
        }
        do {
            if let before = change.before {
                try before.write(toFile: path, atomically: true, encoding: .utf8)
            } else {
                try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            }
        } catch {
            return error.localizedDescription
        }
        reports[idx].shellChanges[ci].restoredAt = Date()
        save(reports[idx])
        return nil
    }

    // MARK: Storage

    private func load() {
        let fm = FileManager.default
        let dec = JSONDecoder()
        var out: [InstallReport] = []
        for u in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            if let d = try? Data(contentsOf: u), let r = try? dec.decode(InstallReport.self, from: d) {
                // A recording cut by a crash: keep what it has, closed.
                var r = r
                if r.ended == nil { r.ended = r.events.last?.t ?? r.started }
                out.append(r)
            }
        }
        reports = out.sorted { $0.started > $1.started }
    }

    func save(_ r: InstallReport) {
        let u = folder.appendingPathComponent(r.id.uuidString + ".json")
        let rr = r
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(rr) { try? d.write(to: u, options: .atomic) }
        }
    }

    func delete(_ id: UUID) {
        let helperCopies = reports.first { $0.id == id }?.items.contains { $0.backup?.byHelper == true } ?? false
        reports.removeAll { $0.id == id }
        armedReports.remove(id)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString + ".json"))
        deleteBackups(id, hadHelperCopies: helperCopies)
        refreshFollowUp()
    }

    func deleteAll() {
        for r in reports where !r.pinned { delete(r.id) }
    }

    func togglePin(_ id: UUID) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].pinned.toggle()
        save(reports[i])
    }

    private func prune() {
        guard retentionDays > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400)
        for r in reports where !r.pinned && (r.ended ?? r.started) < cutoff { delete(r.id) }
    }
}

/// fs_usage operation names, grouped.
enum FSUsageOp {
    static let changes: Set<String> = ["open_w", "open_c", "write", "pwrite", "writev", "rename", "renameat", "renamex_np", "renameatx_np", "unlink", "unlinkat",
                                       "rmdir", "mkdir", "mkdirat", "truncate", "ftruncate", "exchangedata", "clonefile", "clonefileat",
                                       "fclonefileat", "link", "linkat", "symlink", "symlinkat", "chmod", "fchmod", "chmodat", "chown", "fchown",
                                       "lchown", "creat", "copyfile", "fcopyfile", "setattrlist", "fsetattrlist", "setxattr", "fsetxattr",
                                       "utimes", "futimes"]
    static func isChange(_ op: String) -> Bool { changes.contains(op) || op.hasPrefix("WrData") || op.hasPrefix("WrMeta") }
    static func isDelete(_ op: String) -> Bool { op == "unlink" || op == "unlinkat" || op == "rmdir" }

    static func title(_ op: String) -> String {
        switch op {
        case "mkdir", "mkdirat": return String(localized: "Created folder")
        case "creat", "open_c": return String(localized: "Created")
        case "clonefile", "clonefileat", "fclonefileat", "copyfile", "fcopyfile": return String(localized: "Copied")
        case "rename", "renameat", "renamex_np", "renameatx_np", "exchangedata": return String(localized: "Moved / renamed")
        case "unlink", "unlinkat": return String(localized: "Deleted")
        case "rmdir": return String(localized: "Deleted folder")
        case "chmod", "fchmod", "chmodat": return String(localized: "Changed permissions")
        case "chown", "fchown", "lchown": return String(localized: "Changed owner")
        case "link", "linkat", "symlink", "symlinkat": return String(localized: "Created link")
        case "setxattr", "fsetxattr", "setattrlist", "fsetattrlist", "utimes", "futimes": return String(localized: "Changed attributes")
        case "truncate", "ftruncate": return String(localized: "Truncated")
        default: return String(localized: "Wrote")
        }
    }

    static func symbol(_ op: String) -> String {
        if isDelete(op) { return "trash" }
        switch op {
        case "mkdir", "mkdirat": return "folder.badge.plus"
        case "rename", "renameat", "renamex_np", "renameatx_np", "exchangedata": return "arrow.right.doc.on.clipboard"
        case "chmod", "fchmod", "chmodat", "chown", "fchown", "lchown": return "lock"
        case "link", "linkat", "symlink", "symlinkat": return "link"
        case "setxattr", "fsetxattr", "setattrlist", "fsetattrlist", "utimes", "futimes": return "tag"
        default: return "pencil"
        }
    }
}
