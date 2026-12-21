import Foundation
import Observation
import AppKit
import LighthouseReplayKit

struct ReplayDisplay: Identifiable, Equatable, Sendable {
    var id: UInt32
    var name: String
    var width: Int
    var height: Int
    var main: Bool
}

/// What the Replay service reports once a second.
struct ReplayStatus: Equatable, Sendable {
    var build = 0
    var state = ""
    var stateTitle = ""
    var message: String?
    var enabled = false
    var buffered = 0.0
    var target = 0.0
    var bytes = 0.0
    var fps = 0.0
    var dropped = 0
    var saving = false
    var lastClip: String?
    var micLevel = 0.0
    var mic: ReplayMic?
    var mics: [ReplayMic] = []
    var displays: [ReplayDisplay] = []
    var screenPermission = true
    var micPermission = "undetermined"
    /// "granted" / "denied" / "unknown" (the system sound tap's permission).
    var audioCapturePermission = "unknown"
    /// The sound is taken directly (Core Audio), not through ScreenCaptureKit.
    var directAudio = false
    var isolationAvailable = true
    var isolationActive = false
    var hotkeyFailed: [Int] = []
    var freeBytes = 0.0
    var displayWidth = 0
    var displayHeight = 0

    init() {}

    init(_ j: JSONValue) {
        build = j["build"]?.intValue ?? 0
        state = j["state"]?.stringValue ?? ""
        stateTitle = j["stateTitle"]?.stringValue ?? ""
        message = j["message"]?.stringValue
        enabled = j["enabled"]?.boolValue ?? false
        buffered = j["buffered"]?.doubleValue ?? 0
        target = j["target"]?.doubleValue ?? 0
        bytes = j["bytes"]?.doubleValue ?? 0
        fps = j["fps"]?.doubleValue ?? 0
        dropped = j["dropped"]?.intValue ?? 0
        saving = j["saving"]?.boolValue ?? false
        lastClip = j["lastClip"]?.stringValue
        micLevel = j["micLevel"]?.doubleValue ?? 0
        if let m = j["mic"], let uid = m["uid"]?.stringValue { mic = ReplayMic(uid: uid, name: m["name"]?.stringValue ?? uid) }
        mics = (j["mics"]?.arrayValue ?? []).compactMap { m in
            guard let uid = m["uid"]?.stringValue else { return nil }
            return ReplayMic(uid: uid, name: m["name"]?.stringValue ?? uid)
        }
        displays = (j["displays"]?.arrayValue ?? []).compactMap { d in
            guard let id = d["id"]?.intValue else { return nil }
            return ReplayDisplay(id: UInt32(id), name: d["name"]?.stringValue ?? String(localized: "Display"), width: d["width"]?.intValue ?? 0,
                                 height: d["height"]?.intValue ?? 0, main: d["main"]?.boolValue ?? false)
        }
        screenPermission = j["screenPermission"]?.boolValue ?? true
        micPermission = j["micPermission"]?.stringValue ?? "undetermined"
        audioCapturePermission = j["audioCapturePermission"]?.stringValue ?? "unknown"
        directAudio = j["directAudio"]?.boolValue ?? false
        isolationAvailable = j["isolationAvailable"]?.boolValue ?? true
        isolationActive = j["isolationActive"]?.boolValue ?? false
        hotkeyFailed = (j["hotkeyFailed"]?.arrayValue ?? []).compactMap(\.intValue)
        freeBytes = j["freeBytes"]?.doubleValue ?? 0
        displayWidth = j["displayWidth"]?.intValue ?? 0
        displayHeight = j["displayHeight"]?.intValue ?? 0
    }
}

/// Connection to the Replay Buffer service (user launchd agent `io.lighthouse.replay`). The service works on its own:
/// this shows its state, changes its settings, lists the recordings and installs, disables or removes it. Everything
/// lives in the user's folders, so none of it needs an administrator prompt.
@MainActor
@Observable
final class ReplayClient {
    enum ServiceState: Equatable {
        case notInstalled, disabled, installing, connecting, running, outdated, failed(String)
        var title: String {
            switch self {
            case .notInstalled: return String(localized: "Not installed")
            case .disabled: return String(localized: "Disabled")
            case .installing: return String(localized: "Installing…")
            case .connecting: return String(localized: "Connecting…")
            case .running: return String(localized: "Running")
            case .outdated: return String(localized: "Update needed")
            case .failed(let m): return m
            }
        }
    }

    var state: ServiceState = .connecting
    var status = ReplayStatus()
    var config = ReplayConfig()
    var configLoaded = false
    var updateAvailable = false
    var busy = false
    /// Build reported by the running service (0 = unknown).
    var installedBuild = 0
    var actionError: String?
    var recordings: [ReplayRecording] = []
    /// Clips being written (edited clips saved in the background, clips the service is saving).
    var saving: [ReplayRecording] = []
    /// Progress (0…1) of edited clips being saved, by the file name they will get.
    var saveProgress: [String: Double] = [:]
    /// The recording shown in the in-app player.
    var playing: ReplayRecording?

    var isRunning: Bool { state == .running }
    var isRecording: Bool { isRunning && status.state == "recording" }
    var needsAttention: Bool {
        state == .outdated || (isRunning && ["noPermission", "noMicPermission", "failed", "lowDisk"].contains(status.state))
    }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: Replay.plistURL.path) || FileManager.default.fileExists(atPath: Replay.bundleURL.path) }
    var isDisabled: Bool { FileManager.default.fileExists(atPath: Replay.disabledMarker.path) }
    var recordingsDir: URL { config.recordingsDir }

    @ObservationIgnored private var conn: LineConnection?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var waiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var unreachableSince: Date?
    @ObservationIgnored private var pendingConfig: ReplayConfig?
    @ObservationIgnored private var configTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var onEvent: ((String, String) -> Void)?

    struct ReplayError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var bundledServiceURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Lighthouse Replay.app") }

    // MARK: Connection

    func start() {
        guard retryTimer == nil else { return }
        // Settings written by the service, so the lists show something even before it answers.
        if FileManager.default.fileExists(atPath: Replay.configURL.path) { config = ReplayConfig.load(from: Replay.configURL) }
        connect()
        reloadRecordings()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.conn == nil || self.conn?.isClosed == true { self.connect() }
            }
        }
        // Saved by the service, edited in the editor process or trashed here: all post the distributed notice.
        observers.append(DistributedNotificationCenter.default().addObserver(forName: ReplayLibrary.changedDistributed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadRecordings() }
        })
        // The editor process writing an edited clip in the background.
        observers.append(DistributedNotificationCenter.default().addObserver(forName: ReplayBackgroundSaves.progressNotification, object: nil, queue: .main) { [weak self] n in
            let file = n.userInfo?["file"] as? String
            let p = n.userInfo?["progress"] as? Double
            MainActor.assumeIsolated {
                guard let self, let file, let p else { return }
                if self.saveProgress[file] != p { self.saveProgress[file] = p }
                // The first notice comes before the hidden file exists in the list.
                let name = (file as NSString).deletingPathExtension
                if !self.saving.contains(where: { $0.name == name }) { self.reloadRecordings() }
            }
        })
        // "Settings (Lighthouse)…" in the service's menu.
        observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(Replay.openSettingsNotification), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.section = .replay
                NSApp.activate()
                NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            }
        })
    }

    /// The Replay Buffer module was removed: stop watching the service (it is uninstalled separately).
    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        for o in observers { DistributedNotificationCenter.default().removeObserver(o) }
        observers.removeAll()
        conn?.close()
        conn = nil
        state = .notInstalled
    }

    func connect() {
        guard conn == nil || conn?.isClosed == true else { return }
        guard let fd = UnixSocket.connect(path: Replay.socketPath) else {
            unreachable()
            return
        }
        unreachableSince = nil
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "wt.replay-client"))
        c.onLine = { [weak self] data in
            guard let msg = JSONValue.parse(data) else { return }
            DispatchQueue.main.async { self?.handle(msg) }
        }
        c.onClose = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.conn = nil
                for (_, w) in self.waiters { w.resume(throwing: ReplayError(message: String(localized: "Service connection closed"))) }
                self.waiters.removeAll()
                if self.state == .running || self.state == .outdated { self.state = .connecting }
            }
        }
        conn = c
        c.start()
        if state != .installing { state = .connecting }
        Task {
            do {
                let hello = try await request(ReplayCmd.hello, timeout: 6)
                let version = hello["version"]?.intValue ?? 0
                let build = hello["build"]?.intValue ?? 0
                installedBuild = build
                updateAvailable = build < Replay.serviceBuild
                state = version < Replay.version ? .outdated : .running
                if let cfg = try? await request(ReplayCmd.getConfig, timeout: 6).decode(ReplayConfig.self) {
                    if pendingConfig == nil {
                        let dirChanged = cfg.recordingsDir != config.recordingsDir
                        config = cfg
                        if dirChanged { reloadRecordings() }
                    }
                    configLoaded = true
                    // The default save shortcut became ⌘0: a copy still on the old default (⌥F10) moves once.
                    if !UserDefaults.standard.bool(forKey: "replayHotkeyCmd0") {
                        UserDefaults.standard.set(true, forKey: "replayHotkeyCmd0")
                        if config.saveHotkey == .legacySave && config.toggleHotkey != .defaultSave {
                            update { $0.saveHotkey = .defaultSave }
                        }
                    }
                }
                if let s = try? await request(ReplayCmd.subscribe, timeout: 6) { apply(status: s) }
            } catch {
                state = .failed(String(localized: "The service is not responding"))
            }
        }
    }

    private func unreachable() {
        guard state != .installing else { return }
        let next: ServiceState
        if !isInstalled {
            next = .notInstalled
            unreachableSince = nil
        } else if isDisabled {
            next = .disabled
            unreachableSince = nil
        } else {
            let since = unreachableSince ?? Date()
            unreachableSince = since
            next = Date().timeIntervalSince(since) < 12 ? .connecting : .failed(String(localized: "The service can't be reached"))
        }
        if state != next { state = next }
        if next == .notInstalled || next == .disabled, status != ReplayStatus() { status = ReplayStatus() }
    }

    private func handle(_ msg: JSONValue) {
        if let id = msg["id"]?.intValue, let w = waiters.removeValue(forKey: id) {
            if msg["ok"]?.boolValue == true {
                w.resume(returning: msg["result"] ?? .null)
            } else {
                w.resume(throwing: ReplayError(message: msg["error"]?.stringValue ?? String(localized: "Unknown error")))
            }
            return
        }
        guard msg["event"]?.stringValue == ReplayEvent.status, let data = msg["data"] else { return }
        UIBeat.shared.post { [weak self] in self?.apply(status: data) }
    }

    private func apply(status data: JSONValue) {
        let s = ReplayStatus(data)
        guard s != status else { return }
        if let clip = s.lastClip, clip != status.lastClip, status.build != 0 {
            reloadRecordings()
            onEvent?(String(localized: "Replay clip saved"), (clip as NSString).lastPathComponent)
        }
        status = s
    }

    func request(_ cmd: String, _ args: JSONValue = [:], timeout: Double = 15) async throws -> JSONValue {
        guard let conn, !conn.isClosed else { throw ReplayError(message: String(localized: "The Replay Buffer service is not connected")) }
        let id = nextID
        nextID += 1
        let msg: JSONValue = ["id": .num(id), "cmd": .string(cmd), "args": args]
        return try await withCheckedThrowingContinuation { cont in
            waiters[id] = cont
            conn.send(json: msg)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let w = self?.waiters.removeValue(forKey: id) { w.resume(throwing: ReplayError(message: String(localized: "Timed out"))) }
            }
        }
    }

    // MARK: Settings

    func update(_ change: (inout ReplayConfig) -> Void) {
        var c = config
        change(&c)
        c = c.sanitized()
        guard c != config else { return }
        let dirChanged = c.recordingsDir != config.recordingsDir
        config = c
        if dirChanged { reloadRecordings() }
        send(c)
    }

    private func send(_ c: ReplayConfig) {
        pendingConfig = c
        guard configTask == nil else { return }
        configTask = Task { [weak self] in
            while let self, let next = self.pendingConfig {
                self.pendingConfig = nil
                do {
                    let r = try await self.request(ReplayCmd.setConfig, ["config": .from(next)])
                    self.apply(status: r)
                    self.actionError = nil
                } catch {
                    self.actionError = String(localized: "The setting could not be applied: \(error.localizedDescription)")
                    if let cfg = try? await self.request(ReplayCmd.getConfig, timeout: 5).decode(ReplayConfig.self), self.pendingConfig == nil {
                        self.config = cfg
                    }
                }
            }
            self?.configTask = nil
        }
    }

    func saveNow() {
        Task { _ = try? await request(ReplayCmd.save, timeout: 5) }
    }

    func requestPermissions() {
        Task { _ = try? await request(ReplayCmd.requestPermissions, timeout: 5) }
    }

    /// Size of one second of buffer with the current settings, for the chosen display.
    var bytesPerSecond: Double {
        let d = selectedDisplay
        let w = d?.width ?? (status.displayWidth > 0 ? status.displayWidth : 2560)
        let h = d?.height ?? (status.displayHeight > 0 ? status.displayHeight : 1600)
        return config.bytesPerSecond(sourceWidth: w, sourceHeight: h)
    }

    var selectedDisplay: ReplayDisplay? {
        if let id = config.displayID, let d = status.displays.first(where: { $0.id == id }) { return d }
        return status.displays.first(where: \.main) ?? status.displays.first
    }

    // MARK: Recordings

    func reloadRecordings() {
        let dir = config.recordingsDir
        Task.detached(priority: .utility) {
            let list = ReplayLibrary.list(in: dir)
            let saving = ReplayLibrary.saving(in: dir)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.recordings != list { self.recordings = list }
                if self.saving != saving { self.saving = saving }
                let names = Set(saving.map(\.name))
                let stale = self.saveProgress.keys.filter { !names.contains(($0 as NSString).deletingPathExtension) }
                for k in stale { self.saveProgress[k] = nil }
                if let p = self.playing, !list.contains(where: { $0.id == p.id }) { self.playing = nil }
            }
        }
    }

    /// The editor runs in its own process (the bundled Replay helper with --edit): a problem there never closes Lighthouse.
    func open(_ r: ReplayRecording) {
        ReplayEditorLauncher.open(r.url, helper: bundledServiceURL.appendingPathComponent("Contents/MacOS/LighthouseReplay"))
    }

    /// Several recordings to the Trash at once (the list is reloaded once).
    func trash(_ list: [ReplayRecording]) {
        var failed: [String] = []
        for r in list {
            do { try FileManager.default.trashItem(at: r.url, resultingItemURL: nil) } catch { failed.append(r.name) }
        }
        ReplayLibrary.notifyChanged()
        if !failed.isEmpty { actionError = String(localized: "Could not move to the Trash: \(failed.joined(separator: ", "))") }
    }

    func trash(_ r: ReplayRecording) {
        do {
            try ReplayLibrary.moveToTrash(r.url)
        } catch {
            actionError = String(localized: "Could not move to the Trash: \(error.localizedDescription)")
        }
    }

    // MARK: Install / update / disable / remove

    private nonisolated static func run(_ path: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private var domain: String { "gui/\(getuid())" }

    private var plist: String {
        let stderr = Replay.logURL.deletingLastPathComponent().appendingPathComponent("replay.stderr.log").path
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(Replay.label)</string>
          <key>ProgramArguments</key><array><string>\(Replay.executableURL.path)</string></array>
          <key>AssociatedBundleIdentifiers</key><array><string>io.lighthouse.app</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
          <key>LimitLoadToSessionType</key><string>Aqua</string>
          <key>ProcessType</key><string>Interactive</string>
          <key>ThrottleInterval</key><integer>5</integer>
          <key>StandardErrorPath</key><string>\(stderr)</string>
        </dict></plist>
        """
    }

    /// Installs (or updates, or enables again) the service. Settings and recordings are kept.
    @discardableResult
    func install() async -> Bool {
        guard !busy else { return false }
        let src = bundledServiceURL
        guard FileManager.default.fileExists(atPath: src.path) else {
            actionError = String(localized: "The Replay Buffer service was not found in the app bundle.")
            return false
        }
        let previous = state
        state = .installing
        busy = true
        defer { busy = false }
        if conn != nil { _ = try? await request(ReplayCmd.quit, timeout: 3) }
        let domain = self.domain
        let plist = self.plist
        let leaf = CodeSign.ownLeafCertificateHash()
        let error: String? = await Task.detached {
            let fm = FileManager.default
            _ = Self.run("/bin/launchctl", ["bootout", "\(domain)/\(Replay.label)"])
            do {
                try fm.createDirectory(at: Replay.supportDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: Replay.plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let staged = Replay.supportDir.appendingPathComponent("Lighthouse Replay.app.new")
                try? fm.removeItem(at: staged)
                let copy = Self.run("/usr/bin/ditto", [src.path, staged.path])
                guard copy.0 == 0 else { return String(localized: "The service could not be copied: \(copy.1)") }
                if let leaf {
                    let req = "identifier \"\(Replay.label)\" and certificate leaf = H\"\(leaf)\""
                    let v = Self.run("/usr/bin/codesign", ["--verify", "--strict", "-R=\(req)", staged.path])
                    guard v.0 == 0 else {
                        try? fm.removeItem(at: staged)
                        return String(localized: "The service's signature could not be verified.")
                    }
                }
                try? fm.removeItem(at: Replay.bundleURL)
                try fm.moveItem(at: staged, to: Replay.bundleURL)
                try plist.write(to: Replay.plistURL, atomically: true, encoding: .utf8)
                try? fm.removeItem(at: Replay.disabledMarker)
            } catch {
                return error.localizedDescription
            }
            _ = Self.run("/bin/launchctl", ["enable", "\(domain)/\(Replay.label)"])
            var r = Self.run("/bin/launchctl", ["bootstrap", domain, Replay.plistURL.path])
            if r.0 != 0 {
                usleep(800_000)
                r = Self.run("/bin/launchctl", ["bootstrap", domain, Replay.plistURL.path])
            }
            return r.0 == 0 ? nil : String(localized: "The service could not be started: \(r.1)")
        }.value
        if let error {
            state = previous == .installing ? .notInstalled : previous
            actionError = error
            unreachable()
            return false
        }
        conn?.close()
        conn = nil
        state = .connecting
        actionError = nil
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            connect()
            if conn != nil { break }
        }
        onEvent?(String(localized: "Replay Buffer service installed"), String(localized: "The service starts on its own when you log in; it also runs while Lighthouse is closed."))
        return true
    }

    /// Stops the service and keeps it from starting at login; settings and recordings stay, the buffer is deleted.
    func disableService() async {
        busy = true
        defer { busy = false }
        if conn != nil { _ = try? await request(ReplayCmd.quit, timeout: 3) }
        let domain = self.domain
        await Task.detached {
            try? FileManager.default.createDirectory(at: Replay.supportDir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: Replay.disabledMarker.path, contents: Data())
            _ = Self.run("/bin/launchctl", ["bootout", "\(domain)/\(Replay.label)"])
            _ = Self.run("/bin/launchctl", ["disable", "\(domain)/\(Replay.label)"])
            // The service deletes its buffer when it quits; in case it could not, nothing of the screen stays behind.
            try? FileManager.default.removeItem(at: Replay.bufferDir)
        }.value
        conn?.close()
        conn = nil
        state = .disabled
        status = ReplayStatus()
        onEvent?(String(localized: "Replay Buffer service disabled"), String(localized: "The service is stopped and won't start when you log in either."))
    }

    func enableService() async {
        busy = true
        defer { busy = false }
        let domain = self.domain
        await Task.detached {
            try? FileManager.default.removeItem(at: Replay.disabledMarker)
            _ = Self.run("/bin/launchctl", ["enable", "\(domain)/\(Replay.label)"])
            _ = Self.run("/bin/launchctl", ["bootstrap", domain, Replay.plistURL.path])
        }.value
        state = .connecting
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            connect()
            if conn != nil { break }
        }
    }

    /// Removes the service and every trace of it: program, launchd job, settings, buffer, logs, privacy permissions;
    /// with `deleteRecordings` the recordings folder goes to the Trash too.
    func uninstall(deleteRecordings: Bool) async {
        busy = true
        defer { busy = false }
        let recordings = config.recordingsDir
        if conn != nil { _ = try? await request(ReplayCmd.quit, timeout: 3) }
        let domain = self.domain
        let trashError: String? = await Task.detached {
            let fm = FileManager.default
            _ = Self.run("/bin/launchctl", ["bootout", "\(domain)/\(Replay.label)"])
            _ = Self.run("/bin/launchctl", ["enable", "\(domain)/\(Replay.label)"])
            let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.fileExists(atPath: Replay.bundleURL.path) { _ = Self.run(lsregister, ["-u", Replay.bundleURL.path]) }
            try? fm.removeItem(at: Replay.plistURL)
            try? fm.removeItem(at: Replay.supportDir)
            let logs = Replay.logURL.deletingLastPathComponent()
            for name in ["replay.log", "replay.log.1", "replay.stderr.log"] { try? fm.removeItem(at: logs.appendingPathComponent(name)) }
            for t in Replay.traces { try? fm.removeItem(at: t) }
            for service in ["ScreenCapture", "Microphone"] { _ = Self.run("/usr/bin/tccutil", ["reset", service, Replay.label]) }
            if deleteRecordings && fm.fileExists(atPath: recordings.path) {
                do { try fm.trashItem(at: recordings, resultingItemURL: nil) } catch { return error.localizedDescription }
            }
            return nil
        }.value
        conn?.close()
        conn = nil
        state = .notInstalled
        status = ReplayStatus()
        configLoaded = false
        updateAvailable = false
        if let trashError { actionError = String(localized: "Clips could not be moved to the Trash: \(trashError)") }
        reloadRecordings()
        onEvent?(String(localized: "Replay Buffer service removed"),
                 deleteRecordings ? String(localized: "The program, settings, buffer and clips (to the Trash) were removed.") : String(localized: "The program, settings and buffer were removed; your clips are kept."))
    }
}
