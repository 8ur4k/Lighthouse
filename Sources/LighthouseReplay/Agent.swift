import Foundation
import AppKit
import SwiftUI
import ScreenCaptureKit
import AVFoundation
import UserNotifications
import CoreServices
import LighthouseKit
import LighthouseReplayKit

func log(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    let url = Replay.logURL
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), (attrs[.size] as? Int ?? 0) > 1_000_000 {
        try? FileManager.default.removeItem(at: url.appendingPathExtension("1"))
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("1"))
    }
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        try? Data(line.utf8).write(to: url)
    }
}

/// The service: runs the capture, the hotkeys, the menu bar item and the control socket for the Lighthouse app.
@MainActor
final class ReplayAgent: NSObject, UNUserNotificationCenterDelegate, NSMenuDelegate {
    static let shared = ReplayAgent.make()

    enum State: String {
        case starting, recording, clearing, paused, locked, sleeping, noPermission, noMicPermission, lowDisk, failed
        var title: String {
            switch self {
            case .starting: return String(localized: "Starting…")
            case .recording: return String(localized: "Recording")
            case .clearing: return String(localized: "Deleting the buffer…")
            case .paused: return String(localized: "Paused")
            case .locked: return String(localized: "Screen locked — waiting")
            case .sleeping: return String(localized: "Sleeping — waiting")
            case .noPermission: return String(localized: "Screen recording permission needed")
            case .noMicPermission: return String(localized: "Microphone permission needed")
            case .lowDisk: return String(localized: "Disk full — stopped")
            case .failed: return String(localized: "Error")
            }
        }
    }

    private(set) var config = ReplayConfig()
    private let buffer: SegmentBuffer
    private let engine: CaptureEngine
    private let mics = MicManager()
    private var server: UnixSocketServer?
    private var subscribers: [ObjectIdentifier: LineConnection] = [:]
    private var statusItem: NSStatusItem?
    private var state: State = .starting
    private var message: String?
    private var saving = false
    private var shuttingDown = false
    private var lastClip: URL?
    private var currentMic: ReplayMic?
    private var locked = false
    private var asleep = false
    private var lowDisk = false
    private var restarting = false
    private var restartAgain = false
    private var retryTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private var askedScreen = false
    private var hotkeyFailed: [UInt32] = []
    private var displaySize: (Int, Int) = (0, 0)
    private var tick = 0
    private var hud: NSPanel?
    // Status parts that rarely change are kept instead of read every second (the free-space query alone woke the
    // system's CacheDelete daemon each second and kept it at ~12 % CPU).
    private var cachedDisplays: [JSONValue]?
    private var cachedMics: [JSONValue]?
    private var cachedFree: Int64 = 0
    private var cachedScreenPermission = false
    private var cachedAudioCapture = "unknown"
    private var cachedMicAuth = "undetermined"

    private init(engine: CaptureEngine) {
        self.engine = engine
        self.buffer = engine.buffer
        super.init()
    }

    static func make() -> ReplayAgent { ReplayAgent(engine: CaptureEngine(bufferDir: Replay.bufferDir)) }

    // MARK: Start

    func run() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Replay.supportDir, withIntermediateDirectories: true)
        config = ReplayConfig.load(from: Replay.configURL)
        if !fm.fileExists(atPath: Replay.configURL.path) { config.save(to: Replay.configURL) }
        try? fm.createDirectory(at: config.recordingsDir, withIntermediateDirectories: true)
        engine.queue.sync { buffer.reset() }
        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        log("started, build \(Replay.serviceBuild)")

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let edit = UNNotificationAction(identifier: "edit", title: String(localized: "Edit"), options: [.foreground])
        let reveal = UNNotificationAction(identifier: "reveal", title: String(localized: "Show in Finder"), options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "clip", actions: [edit, reveal], intentIdentifiers: [])])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        startServer()
        observe()
        applyHotkeys()
        updateStatusItem()
        engine.onStop = { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                log("capture stopped: \(error?.localizedDescription ?? "-")")
                if self.state == .recording {
                    self.state = .failed
                    self.message = String(localized: "Screen capture stopped; restarting.")
                }
                self.scheduleRestart(after: 3)
            }
        }
        mics.onChange = { [weak self] in self?.microphonesChanged() }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.everySecond() }
        }
        scheduleRestart(after: 0)
    }

    private func everySecond() {
        tick += 1
        if tick % 10 == 1 {
            checkDisk()
            refreshPermissions()
        }
        broadcast()
        updateStatusItemIcon()
    }

    // MARK: Capture lifecycle

    func scheduleRestart(after seconds: Double) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
            guard !Task.isCancelled else { return }
            await self?.restart()
        }
    }

    private func restart() async {
        if restarting { restartAgain = true; return }
        restarting = true
        repeat {
            restartAgain = false
            await restartOnce()
        } while restartAgain
        restarting = false
        updateStatusItemIcon()
        broadcast()
    }

    private func restartOnce() async {
        await engine.stop()
        if shuttingDown { return }
        refreshPermissions()
        guard config.enabled else {
            // Turned off: what the buffer holds is deleted (turned on again, it starts empty: no clip ever joins
            // the time before the pause to the time after it). A clip being saved is finished first. Turning it on
            // meanwhile waits for this (restarts run one after another).
            if state != .paused {
                state = .clearing
                message = nil
                broadcast()
                await clearBuffer()
            }
            state = .paused
            message = nil
            return
        }
        if asleep { state = .sleeping; return }
        if locked { state = .locked; return }
        if lowDisk { state = .lowDisk; return }
        guard CGPreflightScreenCaptureAccess() else {
            state = .noPermission
            message = String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Screen & System Audio Recording.")
            if !askedScreen {
                askedScreen = true
                CGRequestScreenCaptureAccess()
            }
            scheduleRestart(after: 4)
            return
        }
        // The microphone is switched on but macOS refuses it: stop instead of quietly recording without it (the user
        // would find out only when a clip has no voice). Recording starts again on its own once it is allowed or
        // the microphone is switched off.
        if config.micEnabled {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                state = .noMicPermission
                message = String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Microphone, or switch the microphone off in Replay Buffer.")
                scheduleRestart(after: 4)
                return
            }
        }
        state = .starting
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let wanted = config.displayID ?? CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                throw ReplayMediaError(String(localized: "No display found."))
            }
            var pw = display.width, ph = display.height
            if let mode = CGDisplayCopyDisplayMode(display.displayID) { pw = mode.pixelWidth; ph = mode.pixelHeight }
            displaySize = (pw, ph)
            let size = config.resolution.size(forSource: pw, ph)
            var mic: ReplayMic?
            if config.micEnabled {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
                if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { mic = MicManager.pick(config) }
            }
            if config.directAudio && config.systemAudio && AudioCaptureAccess.current() == .unknown {
                // Asked once; until it is granted the sound comes through ScreenCaptureKit.
                _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in AudioCaptureAccess.request { c.resume(returning: $0) } }
            }
            var cfgForEngine = config
            if cfgForEngine.systemAudio && AudioCaptureAccess.current() == .denied { cfgForEngine.directAudio = false }
            let format = SegmentBuffer.Format(codec: config.codec, width: size.width, height: size.height,
                                              bitrate: config.videoBitrate(width: size.width, height: size.height), fps: config.fps)
            let cfg = config
            engine.queue.sync {
                buffer.keepSeconds = Double(cfg.bufferSeconds) + ReplayVideo.segmentSeconds
                buffer.systemAudio = cfg.systemAudio
                buffer.mic = mic != nil
                buffer.configure(format)
            }
            try await engine.start(config: cfgForEngine, display: display, content: content, size: size, mic: mic)
            currentMic = mic
            state = .recording
            message = nil
            let sound = engine.directActive ? "direct" : (config.directAudio ? "screencapturekit (\(engine.directError ?? "no permission"))" : "screencapturekit")
            log("recording started \(size.width)x\(size.height)@\(config.fps) mic=\(mic?.name ?? "-") sound=\(sound)")
        } catch {
            state = .failed
            message = String(localized: "Recording could not be started: \(error.localizedDescription)")
            log("could not start: \(error)")
            if !CGPreflightScreenCaptureAccess() { state = .noPermission }
            scheduleRestart(after: 6)
        }
    }

    /// Waits for a clip being saved, then deletes every buffered piece (files included).
    func clearBuffer() async {
        let deadline = Date().addingTimeInterval(600)
        while saving && Date() < deadline {
            // Not Task.sleep: a cancelled restart task would make it return at once and spin.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { c.resume() }
            }
        }
        let buffer = self.buffer
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            engine.queue.async {
                buffer.reset()
                c.resume()
            }
        }
        log("buffer deleted")
    }

    /// Stops the capture, deletes the buffer and quits (asked by Lighthouse before disabling, updating or removing
    /// the service, or by launchd at logout).
    func shutDown(then done: (() -> Void)? = nil) {
        guard !shuttingDown else { return }
        shuttingDown = true
        retryTask?.cancel()
        Task {
            await engine.stop()
            await clearBuffer()
            if let done { done() } else { exit(0) }
        }
    }

    private func microphonesChanged() {
        cachedMics = nil
        broadcast()
        guard config.micEnabled, engine.running else { return }
        let want = MicManager.pick(config)
        guard want?.uid != engine.micUID else { return }
        let settings = MicProcessor.Settings(config)
        Task {
            do {
                engine.queue.sync { buffer.mic = want != nil }
                try await engine.switchMic(want, settings: settings)
                let old = currentMic
                currentMic = want
                log("microphone: \(old?.name ?? "-") → \(want?.name ?? "-")")
                if config.notifyMicSwitch {
                    notify(title: want != nil ? String(localized: "Microphone: \(want!.name)") : String(localized: "No microphone connected"),
                           body: want != nil ? String(localized: "Replay Buffer now records this microphone.") : String(localized: "None of the microphones in the priority list are connected."))
                }
            } catch {
                log("could not change the microphone: \(error)")
                scheduleRestart(after: 1)
            }
            broadcast()
        }
    }

    private func refreshFilters() {
        filterTask?.cancel()
        filterTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled, self.engine.running,
                  let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
            await self.engine.refreshFilters(content: content, config: self.config)
        }
    }

    private func checkDisk() {
        var free = freeBytes()
        let limit0 = Int64(config.minFreeGB) * 1_000_000_000
        // statfs leaves out purgeable space; only near the limit ask the system for the real figure (expensive).
        if free < limit0 + 1_000_000_000, let v = try? Replay.supportDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let important = v.volumeAvailableCapacityForImportantUsage, important > free {
            free = important
        }
        cachedFree = free
        let limit = Int64(config.minFreeGB) * 1_000_000_000
        if !lowDisk && free > 0 && free < limit {
            lowDisk = true
            notify(title: String(localized: "Replay Buffer stopped"), body: String(localized: "Only \(Fmt.bytes(free)) of disk space left (limit \(config.minFreeGB) GB)."))
            scheduleRestart(after: 0)
        } else if lowDisk && free > limit + 1_000_000_000 {
            lowDisk = false
            scheduleRestart(after: 0)
        }
    }

    /// Free space from statfs: a cheap kernel call (the "important usage" figure asks the CacheDelete daemon).
    private func freeBytes() -> Int64 {
        var st = statfs()
        guard statfs(Replay.supportDir.path, &st) == 0 else { return 0 }
        return Int64(st.f_bavail) * Int64(st.f_bsize)
    }

    private func refreshPermissions() {
        cachedScreenPermission = CGPreflightScreenCaptureAccess()
        cachedAudioCapture = AudioCaptureAccess.current().rawValue
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: cachedMicAuth = "granted"
        case .denied, .restricted: cachedMicAuth = "denied"
        default: cachedMicAuth = "undetermined"
        }
    }

    // MARK: Observers

    private func observe() {
        let ws = NSWorkspace.shared.notificationCenter
        // willLaunch comes before the app has a window: the censor already watches every frame then.
        ws.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.appLaunched() }
        }
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if n == NSWorkspace.didLaunchApplicationNotification { self?.engine.appLaunched() }
                    self?.refreshFilters()
                }
            }
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.asleep = true
                self?.scheduleRestart(after: 0)
            }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.asleep = false
                self?.scheduleRestart(after: 2)
            }
        }
        let dn = DistributedNotificationCenter.default()
        // Lighthouse's language switch: later texts (clip notice, a newly opened editor) use the new language at once.
        dn.addObserver(forName: LiveLanguage.distributed, object: nil, queue: .main) { note in
            if let code = note.object as? String { LiveLanguage.set(code) }
        }
        dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.config.pauseWhenLocked else { return }
                self.locked = true
                self.scheduleRestart(after: 0)
            }
        }
        dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.locked else { return }
                self.locked = false
                self.scheduleRestart(after: 1)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cachedDisplays = nil
                guard let self, self.engine.running else { return }
                // A resolution or display change: the picture size has to follow.
                if let id = self.config.displayID ?? Optional(CGMainDisplayID()), let mode = CGDisplayCopyDisplayMode(id),
                   (mode.pixelWidth, mode.pixelHeight) == self.displaySize { return }
                self.scheduleRestart(after: 1.5)
            }
        }
    }

    // MARK: Settings

    func apply(_ newConfig: ReplayConfig) {
        let old = config
        let new = newConfig.sanitized()
        guard new != old else { return }
        config = new
        new.save(to: Replay.configURL)
        try? FileManager.default.createDirectory(at: new.recordingsDir, withIntermediateDirectories: true)
        applyHotkeys()
        updateStatusItem()
        let keep = Double(new.bufferSeconds) + ReplayVideo.segmentSeconds
        engine.queue.async { [buffer] in
            buffer.keepSeconds = keep
            buffer.prune()
        }
        if new.censorStyle != old.censorStyle {
            engine.queue.async { [engine] in engine.censor.style = new.censorStyle }
        }
        let restartNeeded = new.enabled != old.enabled || new.displayID != old.displayID || new.resolution != old.resolution
            || new.fps != old.fps || new.quality != old.quality || new.codec != old.codec || new.showCursor != old.showCursor
            || new.systemAudio != old.systemAudio || new.micEnabled != old.micEnabled || new.appMode != old.appMode
            || new.directAudio != old.directAudio
            || (new.pauseWhenLocked != old.pauseWhenLocked && locked)
        if !new.pauseWhenLocked && locked { locked = false }
        if restartNeeded {
            scheduleRestart(after: 0.2)
        } else {
            if new.rules != old.rules || new.included != old.included { refreshFilters() }
            if MicProcessor.Settings(new) != MicProcessor.Settings(old) { engine.updateMicSettings(MicProcessor.Settings(new)) }
            if new.micPriority != old.micPriority || new.micFallbackToDefault != old.micFallbackToDefault { microphonesChanged() }
        }
        if new.minFreeGB != old.minFreeGB { checkDisk() }
        broadcast()
    }

    private func applyHotkeys() {
        var list: [(UInt32, ReplayHotkey, () -> Void)] = []
        if let h = config.saveHotkey { list.append((1, h, { [weak self] in self?.saveClip() })) }
        if let h = config.toggleHotkey { list.append((2, h, { [weak self] in self?.toggleEnabled() })) }
        hotkeyFailed = Hotkeys.shared.set(list)
    }

    func toggleEnabled() {
        var c = config
        c.enabled.toggle()
        apply(c)
        notify(title: c.enabled ? String(localized: "Replay Buffer started") : String(localized: "Replay Buffer turned off"),
               body: c.enabled ? String(localized: "The last \(ReplayFormat.duration(c.bufferSeconds)) is being kept in the buffer again.") : String(localized: "The image in the buffer was deleted; you can turn it on again with the shortcut."))
    }

    // MARK: Saving

    /// The clip being written now (the notice drives it: QuickCut while it is written, Edit at once).
    private var job: ClipJob?

    /// Saving starts and the notice shows at once; the file is written in the background. Its name is fixed now, so
    /// the editor can be opened right away (it waits for the file).
    func saveClip() {
        guard engine.running, state == .recording else {
            notify(title: String(localized: "Clip could not be saved"), body: state == .paused ? String(localized: "Replay Buffer is off.") : state.title)
            return
        }
        guard !saving else { return }
        saving = true
        broadcast()
        if config.sound { NSSound(named: NSSound.Name("Tink"))?.play() }
        let cfg = config
        let dir = cfg.recordingsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = ReplayLibrary.uniqueURL(in: dir, name: ReplayLibrary.clipName(app: frontAppName()), ext: cfg.container.ext)
        let job = ClipJob(url: out, config: cfg)
        self.job = job
        if cfg.notify { showClipHUD(job) }
        let buffer = self.buffer
        engine.queue.async {
            buffer.snapshot(seconds: Double(cfg.bufferSeconds)) { segs in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        job.segs = segs
                        job.seconds = segs.reduce(0) { $0 + $1.duration }
                        job.notice.seconds = job.seconds
                        ReplayAgent.shared.updateSavingText(job)
                        ReplayAgent.shared.run(job)
                    }
                }
            }
        }
    }

    /// Writes the clip: everything, or only the last minutes once a QuickCut was chosen (a write already running is
    /// cancelled and started again with fewer pieces: much faster than cutting the finished file).
    private func run(_ job: ClipJob) {
        let buffer = self.buffer
        Task { @MainActor in
            let segs = job.segs ?? []
            var result: Result<Double, Error>
            while true {
                let minutes = job.quickMinutes
                let pick = minutes.map { Self.tail(segs, seconds: Double($0 * 60)) } ?? segs
                let flag = ClipJob.Flag()
                job.flag = flag
                let out = job.url, cfg = job.config
                result = await Task.detached(priority: .userInitiated) { await Self.write(pick, to: out, config: cfg, cancel: flag) }.value
                if case .failure(let e) = result, e is CancellationError, job.quickMinutes != minutes { continue }
                break
            }
            buffer.queue.async { buffer.unlock(segs) }
            finishedSaving(job, result)
        }
    }

    /// The last pieces that make up at least `seconds`.
    nonisolated static func tail(_ segs: [SegmentBuffer.Segment], seconds: Double) -> [SegmentBuffer.Segment] {
        var out: [SegmentBuffer.Segment] = []
        var total = 0.0
        for s in segs.reversed() {
            if total >= seconds - 0.05 { break }
            out.append(s)
            total += s.duration
        }
        return out.reversed()
    }

    private func frontAppName() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
        // Never name an app that is censored, hidden or not part of the picture.
        if config.appMode == .all && config.rules.contains(where: { $0.app.bundleID == id }) { return nil }
        if config.appMode == .include && !config.included.contains(where: { $0.bundleID == id }) { return nil }
        if id == Bundle.main.bundleIdentifier || id == "com.apple.finder" || id == "com.apple.loginwindow" { return nil }
        return app.localizedName
    }

    /// Joins the pieces into `out` through a hidden temporary file, so `out` only appears complete (the editor waits
    /// for it).
    nonisolated static func write(_ segs: [SegmentBuffer.Segment], to out: URL, config cfg: ReplayConfig, cancel: ClipJob.Flag) async -> Result<Double, Error> {
        guard !segs.isEmpty else { return .failure(ReplayMediaError(String(localized: "Nothing in the buffer yet."))) }
        // Its own name per attempt: a cancelled attempt's leftovers are cleaned later without touching the next one.
        let attempt = UUID().uuidString.prefix(8)
        let temp = out.deletingLastPathComponent().appendingPathComponent(".\(out.deletingPathExtension().lastPathComponent).saving-\(attempt).\(out.pathExtension)")
        let pieces = segs.map { ReplayPiece(url: $0.url, laneHint: .init(system: $0.hasSystem, mic: $0.hasMic)) }
        let gains = ReplayGains(system: pow(10, cfg.systemGainDB / 20), mic: 1)
        let total = segs.reduce(0) { $0 + $1.duration }
        /// The temporary file and AVAssetWriter's own scratch files next to it (".sb-…", left by a cancelled write).
        func cleanUp() {
            let dir = temp.deletingLastPathComponent(), prefix = temp.lastPathComponent
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        func finish() -> Result<Double, Error> {
            do {
                try? FileManager.default.removeItem(at: out)
                try FileManager.default.moveItem(at: temp, to: out)
                return .success(total)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                return .failure(error)
            }
        }
        do {
            try await ReplayPipeline(pieces: pieces, output: temp, options: ReplayOutput(container: cfg.container, video: .passthrough), gains: gains,
                                     isCancelled: { cancel.isSet }).run()
            return finish()
        } catch {
            if error is CancellationError {
                cleanUp()
                // AVAssetWriter finishes cancelling on its own and may leave a ".sb-…" scratch file a moment later.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) { cleanUp() }
                return .failure(error)
            }
            log("joining (copy) failed, re-encoding: \(error)")
            do {
                try await ReplayPipeline(pieces: pieces, output: temp,
                                         options: ReplayOutput(container: cfg.container, video: .encode(codec: cfg.codec, quality: cfg.quality, bitrate: nil, maxHeight: nil, maxFPS: nil)),
                                         gains: gains, isCancelled: { cancel.isSet }).run()
                return finish()
            } catch {
                cleanUp()
                return .failure(error)
            }
        }
    }

    private func finishedSaving(_ job: ClipJob, _ result: Result<Double, Error>) {
        saving = false
        job.done = true
        if self.job === job { self.job = nil }
        let n = job.notice
        switch result {
        case .success(let seconds):
            lastClip = job.url
            job.seconds = seconds
            n.seconds = seconds
            let size = (try? job.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
            log("saved: \(job.url.lastPathComponent) \(Int(seconds)) s\(job.quickMinutes.map { " (quickcut \($0) min)" } ?? "")")
            ReplayLibrary.notifyChanged()
            n.phase = .ready
            n.title = job.quickMinutes != nil ? String(localized: "QuickCut ready") : String(localized: "Clip ready")
            n.message = String(localized: "The last \(ReplayFormat.duration(Int(seconds.rounded()))) was saved (\(Fmt.bytes(size))).")
            if job.config.notify { scheduleHUDClose(after: 10) }
        case .failure(let e):
            log("could not save: \(e)")
            n.phase = .failed
            n.title = String(localized: "The clip could not be saved")
            n.message = e.localizedDescription
            if job.config.notify { scheduleHUDClose(after: 8) } else { notify(title: String(localized: "The clip could not be saved"), body: e.localizedDescription) }
        }
        relayoutHUD()
        broadcast()
    }

    private func updateSavingText(_ job: ClipJob) {
        let n = job.notice
        guard !job.done else { return }
        if let m = job.quickMinutes {
            n.message = String(localized: "Saving only the last \(String(m)) minutes…")
        } else {
            n.message = job.seconds > 0 ? String(localized: "Preparing the last \(ReplayFormat.duration(Int(job.seconds.rounded()))). You can press Edit right away.")
                                        : String(localized: "Preparing. You can press Edit right away.")
        }
        relayoutHUD()
    }

    // MARK: Notifications

    func notify(title: String, body: String, clip: URL? = nil) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if allowed && settings.alertSetting != .disabled {
                        let c = UNMutableNotificationContent()
                        c.title = title
                        c.body = body
                        if let clip {
                            c.userInfo = ["path": clip.path]
                            c.categoryIdentifier = "clip"
                        }
                        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
                    } else {
                        // Notifications turned off for the service: a small panel of our own instead.
                        self.showHUD(title: title, body: body, clip: clip)
                    }
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let path = response.notification.request.content.userInfo["path"] as? String
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let path, FileManager.default.fileExists(atPath: path) {
                    let url = URL(fileURLWithPath: path)
                    if action == "reveal" {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else if action != UNNotificationDismissActionIdentifier {
                        ReplayEditorLauncher.open(helper: Bundle.main.executableURL, url)
                    }
                }
            }
        }
        completionHandler()
    }

    /// QuickCut from the notice. While the clip is still being written, only the last minutes are written (fast);
    /// afterwards the finished file is cut in place (the original goes to the Trash).
    private func quickCut(_ job: ClipJob, minutes: Int) {
        let n = job.notice
        n.cutMinutes = minutes
        if !job.done {
            job.quickMinutes = minutes
            updateSavingText(job)
            if job.segs != nil { job.flag?.set() }   // restarts with the last minutes only
            return
        }
        guard n.phase == .ready else { return }
        hudTimer?.invalidate()
        n.phase = .cutting
        n.title = "QuickCut"
        n.message = String(localized: "Keeping only the last \(String(minutes)) minutes…")
        relayoutHUD()
        let url = job.url
        Task.detached(priority: .userInitiated) {
            let result: Result<URL, Error>
            do { result = .success(try await ReplayQuickCut.run(url: url, minutes: minutes)) } catch { result = .failure(error) }
            await MainActor.run {
                let agent = ReplayAgent.shared
                switch result {
                case .success(let u):
                    log("quickcut: \(u.lastPathComponent) last \(minutes) min")
                    let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
                    job.seconds = Double(minutes * 60)
                    n.seconds = job.seconds
                    n.phase = .ready
                    n.title = String(localized: "QuickCut ready")
                    n.message = String(localized: "The last \(String(minutes)) minutes were kept (\(Fmt.bytes(size))). The previous version is in the Trash.")
                case .failure(let e):
                    log("quickcut failed: \(e)")
                    n.phase = .ready
                    n.title = String(localized: "QuickCut failed")
                    n.message = e.localizedDescription
                }
                agent.relayoutHUD()
                agent.scheduleHUDClose(after: 10)
            }
        }
    }

    private var hudTimer: Timer?
    private var hudHost: NSHostingView<ClipHUDView>?

    /// A plain message in our panel (notifications turned off for the service).
    private func showHUD(title: String, body: String, clip: URL?) {
        let n = ClipNotice(phase: .info, title: title, message: body)
        presentHUD(n, job: nil)
        scheduleHUDClose(after: 6)
    }

    /// The notice of a clip being saved: shown at once, updated as the clip is written.
    private func showClipHUD(_ job: ClipJob) {
        presentHUD(job.notice, job: job)
    }

    private func presentHUD(_ notice: ClipNotice, job: ClipJob?) {
        hud?.close()
        hudTimer?.invalidate()
        let view = Self.hudView(notice, job: job,
                                edit: { [weak self] url in
                                    self?.hud?.close(); self?.hud = nil
                                    ReplayEditorLauncher.open(helper: Bundle.main.executableURL, url)
                                },
                                quickCut: { [weak self] job, m in self?.quickCut(job, minutes: m) },
                                relayout: { [weak self] in self?.relayoutHUD() },
                                close: { [weak self] in self?.hud?.close(); self?.hud = nil })
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let panel = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hud = panel
        hudHost = host
        relayoutHUD()
        panel.orderFrontRegardless()
    }

    /// The notice's view. It holds its clip strongly: once saved, nothing else does (1.4.3 held it weakly, so QuickCut
    /// vanished and Edit did nothing as soon as the clip was ready).
    static func hudView(_ notice: ClipNotice, job: ClipJob?, edit: @escaping (URL) -> Void, quickCut: @escaping (ClipJob, Int) -> Void,
                        relayout: @escaping () -> Void, close: @escaping () -> Void) -> ClipHUDView {
        ClipHUDView(notice: notice,
                    choices: { job.map { ReplayQuickCut.choices(forSeconds: $0.seconds > 0 ? $0.seconds : Double($0.config.bufferSeconds)) } ?? [] },
                    edit: { if let job { edit(job.url) } },
                    quickCut: { m in if let job { quickCut(job, m) } },
                    relayout: relayout, close: close)
    }

    /// Fits the panel to its content, keeping its top right corner where it is.
    private func relayoutHUD() {
        guard let panel = hud, let host = hudHost else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let size = host.fittingSize
                guard let screen = NSScreen.main else { return }
                let f = screen.visibleFrame
                panel.setFrame(NSRect(x: f.maxX - size.width - 16, y: f.maxY - size.height - 16, width: size.width, height: size.height), display: true)
            }
        }
    }

    /// Closes the panel after a while, but not while the pointer is on it or a clip is being written or cut.
    private func scheduleHUDClose(after seconds: Double) {
        hudTimer?.invalidate()
        guard let panel = hud else { return }
        hudTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, self.hud === panel else { return }
                let busy = (self.hudHost?.rootView.notice.phase).map { $0 == .saving || $0 == .cutting } ?? false
                if busy || panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
                    self.scheduleHUDClose(after: 2)
                } else {
                    panel.close()
                    self.hud = nil
                }
            }
        }
    }

    // MARK: Menu bar

    private func updateStatusItem() {
        if config.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
            updateStatusItemIcon()
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateStatusItemIcon() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        switch state {
        case .recording: symbol = saving ? "arrow.down.circle.fill" : "record.circle.fill"
        case .noPermission, .noMicPermission, .failed, .lowDisk: symbol = "exclamationmark.circle"
        default: symbol = "record.circle"
        }
        if button.image?.accessibilityDescription != symbol {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
            img?.isTemplate = true
            button.image = img
        }
        button.toolTip = "Lighthouse Replay — \(state.title)"
    }

    nonisolated func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated { fill(menu) }
    }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: "Replay Buffer — \(state.title)", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        if state == .recording {
            let (_, _, buffered, bytes, _, _) = engine.snapshotStats()
            let info = NSMenuItem(title: String(localized: "In buffer \(ReplayFormat.duration(Int(buffered))) / \(ReplayFormat.duration(config.bufferSeconds)) · \(Fmt.bytes(bytes))"), action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
        }
        if let m = message, state != .recording {
            let i = NSMenuItem(title: m, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let save = item(String(localized: "Save the last \(ReplayFormat.duration(config.bufferSeconds))"), #selector(menuSave))
        if let h = config.saveHotkey { save.title += "   (\(h.display))" }
        save.isEnabled = state == .recording && !saving
        menu.addItem(save)
        menu.addItem(item(config.enabled ? String(localized: "Pause Replay Buffer") : String(localized: "Start Replay Buffer"), #selector(menuToggle)))
        if state == .noPermission {
            menu.addItem(item(String(localized: "Grant screen recording permission…"), #selector(menuPermission)))
        }
        if state == .noMicPermission {
            menu.addItem(item(String(localized: "Grant microphone permission…"), #selector(menuMicPermission)))
        }
        menu.addItem(.separator())
        let recent = NSMenuItem(title: String(localized: "Recent clips"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let clips = ReplayLibrary.list(in: config.recordingsDir).prefix(8)
        if clips.isEmpty {
            let none = NSMenuItem(title: String(localized: "No clips yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for c in clips {
            let i = item("\(c.name)  ·  \(Fmt.bytes(c.size))", #selector(menuOpenClip(_:)))
            i.representedObject = c.url
            sub.addItem(i)
        }
        recent.submenu = sub
        menu.addItem(recent)
        menu.addItem(item(String(localized: "Open clips folder"), #selector(menuFolder)))
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Settings (Lighthouse)…"), #selector(menuSettings)))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    @objc private func menuSave() { saveClip() }
    @objc private func menuToggle() { toggleEnabled() }
    @objc private func menuPermission() {
        CGRequestScreenCaptureAccess()
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
    }
    @objc private func menuMicPermission() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(u) }
    }
    @objc private func menuOpenClip(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { ReplayEditorLauncher.open(helper: Bundle.main.executableURL, u) }
    }
    @objc private func menuFolder() {
        try? FileManager.default.createDirectory(at: config.recordingsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(config.recordingsDir)
    }
    @objc private func menuSettings() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.lighthouse.app") else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "io.lighthouse.app").isEmpty
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + (running ? 0.2 : 2.5)) {
                DistributedNotificationCenter.default().postNotificationName(.init(Replay.openSettingsNotification), object: nil, userInfo: nil, deliverImmediately: true)
            }
        }
    }

    // MARK: Control socket

    private func startServer() {
        let s = UnixSocketServer(path: Replay.socketPath, mode: 0o600)
        s.onAccept = { conn in
            // Only our own user (the socket file is 0600 too).
            guard conn.peerUID == getuid() else { conn.close(); return }
            conn.onLine = { data in
                guard let msg = JSONValue.parse(data) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { ReplayAgent.shared.handle(msg, conn) } }
            }
            let key = ObjectIdentifier(conn)
            conn.onClose = {
                DispatchQueue.main.async { MainActor.assumeIsolated { ReplayAgent.shared.subscribers[key] = nil } }
            }
            conn.start()
        }
        if s.start() { server = s } else { log("control socket could not be opened") }
    }

    private func handle(_ msg: JSONValue, _ conn: LineConnection) {
        let id = msg["id"] ?? .null
        let args = msg["args"] ?? [:]
        func reply(_ r: JSONValue) { conn.send(json: ["id": id, "ok": true, "result": r]) }
        func fail(_ e: String) { conn.send(json: ["id": id, "ok": false, "error": .string(e)]) }
        switch msg["cmd"]?.stringValue ?? "" {
        case ReplayCmd.hello:
            reply(["version": .num(Replay.version), "build": .num(Replay.serviceBuild)])
        case ReplayCmd.getConfig:
            reply(.from(config))
        case ReplayCmd.setConfig:
            guard let c = args["config"]?.decode(ReplayConfig.self) else { fail(String(localized: "Invalid setting")); return }
            apply(c)
            reply(statusJSON())
        case ReplayCmd.subscribe:
            subscribers[ObjectIdentifier(conn)] = conn
            reply(statusJSON())
        case ReplayCmd.save:
            saveClip()
            reply(.bool(true))
        case ReplayCmd.openEditor:
            guard let p = args["path"]?.stringValue, FileManager.default.fileExists(atPath: p) else { fail(String(localized: "No file")); return }
            ReplayEditorLauncher.open(helper: Bundle.main.executableURL, URL(fileURLWithPath: p))
            reply(.bool(true))
        case ReplayCmd.requestPermissions:
            askedScreen = true
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(u) }
            }
            if config.micEnabled && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { ReplayAgent.shared.scheduleRestart(after: 0) } } }
            } else if config.micEnabled && AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(u) }
            }
            if config.directAudio && config.systemAudio {
                switch AudioCaptureAccess.current() {
                case .unknown:
                    AudioCaptureAccess.request { _ in DispatchQueue.main.async { MainActor.assumeIsolated { ReplayAgent.shared.scheduleRestart(after: 0) } } }
                case .denied:
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") { NSWorkspace.shared.open(u) }
                case .granted:
                    break
                }
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            reply(.bool(true))
        case ReplayCmd.quit:
            reply(.bool(true))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated { ReplayAgent.shared.shutDown() }
            }
        default:
            fail(String(localized: "Unknown command"))
        }
    }

    private func broadcast() {
        guard !subscribers.isEmpty else { return }
        let s = statusJSON()
        for c in subscribers.values where !c.isClosed { c.send(json: ["event": .string(ReplayEvent.status), "data": s]) }
    }

    private func statusJSON() -> JSONValue {
        let (fps, level, buffered, bytes, dropped, writeError) = engine.snapshotStats()
        let displays: [JSONValue] = cachedDisplays ?? NSScreen.screens.compactMap { s in
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = n.uint32Value
            var w = Int(s.frame.width * s.backingScaleFactor), h = Int(s.frame.height * s.backingScaleFactor)
            if let mode = CGDisplayCopyDisplayMode(id) { w = mode.pixelWidth; h = mode.pixelHeight }
            return ["id": .num(Int(id)), "name": .string(s.localizedName), "width": .num(w), "height": .num(h),
                    "main": .bool(id == CGMainDisplayID())]
        }
        cachedDisplays = displays
        let mics: [JSONValue] = cachedMics ?? MicManager.devices().map { ["uid": .string($0.uid), "name": .string($0.name)] }
        cachedMics = mics
        var j: [String: JSONValue] = [
            "version": .num(Replay.version), "build": .num(Replay.serviceBuild),
            "state": .string(state.rawValue), "stateTitle": .string(state.title), "message": .str(message ?? writeError),
            "enabled": .bool(config.enabled),
            "buffered": .num(buffered), "target": .num(config.bufferSeconds), "bytes": .num(Double(bytes)),
            "fps": .num(fps), "dropped": .num(dropped), "saving": .bool(saving),
            "lastClip": .str(lastClip?.path), "micLevel": .num(Double(level)),
            "mics": .array(mics), "displays": .array(displays),
            "screenPermission": .bool(cachedScreenPermission), "micPermission": .string(cachedMicAuth),
            "audioCapturePermission": .string(cachedAudioCapture), "directAudio": .bool(engine.directActive),
            "isolationAvailable": .bool(VoiceIsolation.isAvailable), "isolationActive": .bool(engine.denoiseActive),
            "hotkeyFailed": .array(hotkeyFailed.map { .num(Int($0)) }), "freeBytes": .num(Double(cachedFree)),
            "displayWidth": .num(displaySize.0), "displayHeight": .num(displaySize.1),
        ]
        if let m = currentMic, engine.running { j["mic"] = ["uid": .string(m.uid), "name": .string(m.name)] }
        return .object(j)
    }
}

/// One clip being saved: its fixed file name, the pieces, and what the notice asked for.
@MainActor
final class ClipJob {
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }
    let url: URL
    let config: ReplayConfig
    var segs: [SegmentBuffer.Segment]?
    var seconds = 0.0
    var quickMinutes: Int?
    var flag: Flag?
    var done = false
    let notice: ClipNotice
    init(url: URL, config: ReplayConfig) {
        self.url = url
        self.config = config
        notice = ClipNotice(phase: .saving, title: String(localized: "Saving clip"), message: String(localized: "Preparing. You can press Edit right away."))
        notice.hasClip = true
    }
}

@MainActor
@Observable
final class ClipNotice {
    enum Phase { case info, saving, ready, cutting, failed }
    var phase: Phase
    var title: String
    var message: String
    var hasClip = false
    var seconds = 0.0
    var cutMinutes: Int?
    var choosing = false
    init(phase: Phase, title: String, message: String) {
        self.phase = phase
        self.title = title
        self.message = message
    }
}

/// The notice at the top right: what happens to the clip, "Edit" and QuickCut, usable from the first moment.
struct ClipHUDView: View {
    var notice: ClipNotice
    var choices: () -> [Int]
    var edit: () -> Void
    var quickCut: (Int) -> Void
    var relayout: () -> Void
    var close: () -> Void

    static let accent = Color(red: 0.52, green: 0.42, blue: 1.0)

    var body: some View {
        let n = notice
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 11) {
                icon.frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(n.title).font(.system(size: 13.5, weight: .semibold))
                    Text(n.message).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 22, height: 22).background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            if n.hasClip && n.phase != .failed {
                let list = choices()
                HStack(spacing: 8) {
                    HUDButton(title: String(localized: "Edit"), symbol: "pencil", tint: Self.accent, filled: true, action: edit)
                    if !list.isEmpty {
                        HUDButton(title: n.cutMinutes.map { String(localized: "QuickCut · last \(String($0)) min") } ?? "QuickCut", symbol: "scissors",
                                  tint: .orange, filled: n.choosing) { n.choosing.toggle() }
                            .disabled(n.phase == .cutting)
                    }
                    Spacer(minLength: 0)
                }
                if n.choosing && !list.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Keep only the last how many minutes?").font(.system(size: 11)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 6)], spacing: 6) {
                            ForEach(list, id: \.self) { m in
                                MinuteChip(minutes: m, selected: n.cutMinutes == m) {
                                    n.choosing = false
                                    quickCut(m)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 370)
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .preferredColorScheme(.dark)
        .onChange(of: n.choosing) { _, _ in relayout() }
        .onChange(of: n.phase) { _, _ in relayout() }
    }

    @ViewBuilder private var icon: some View {
        switch notice.phase {
        case .saving, .cutting: ProgressView().controlSize(.small)
        case .ready: Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 20)).foregroundStyle(.orange)
        case .info: Image(systemName: "record.circle").font(.system(size: 22)).foregroundStyle(.red)
        }
    }
}

struct HUDButton: View {
    var title: String
    var symbol: String
    var tint: Color
    var filled: Bool
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(filled ? Color.white : tint)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(filled ? tint.opacity(hover ? 1 : 0.88) : tint.opacity(hover ? 0.24 : 0.15)))
            .contentShape(Capsule())
            .fixedSize()
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct MinuteChip: View {
    var minutes: Int
    var selected: Bool
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            Text("\(String(minutes)) min").font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.orange : Color.white.opacity(hover ? 0.16 : 0.08)))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// `@State` is a macro in the macOS 27 SDK whose plugin ships only with Xcode; the property wrapper type works.
typealias ViewState = SwiftUI.State
