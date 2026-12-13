import Foundation
import AppKit
import SwiftUI
import ScreenCaptureKit
import AVFoundation
import UserNotifications
import CoreServices
import WatchtowerKit
import WatchtowerReplayKit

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

/// The service: runs the capture, the hotkeys, the menu bar item and the control socket for the Watchtower app.
@MainActor
final class ReplayAgent: NSObject, UNUserNotificationCenterDelegate, NSMenuDelegate {
    static let shared = ReplayAgent.make()

    enum State: String {
        case starting, recording, clearing, paused, locked, sleeping, noPermission, lowDisk, failed
        var title: String {
            switch self {
            case .starting: return "Başlatılıyor…"
            case .recording: return "Kaydediyor"
            case .clearing: return "Tampon siliniyor…"
            case .paused: return "Duraklatıldı"
            case .locked: return "Ekran kilitli — bekliyor"
            case .sleeping: return "Uyku — bekliyor"
            case .noPermission: return "Ekran kaydı izni gerekiyor"
            case .lowDisk: return "Disk dolu — durduruldu"
            case .failed: return "Hata"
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
        log("başladı, sürüm \(Replay.serviceBuild)")

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let edit = UNNotificationAction(identifier: "edit", title: "Düzenle", options: [.foreground])
        let reveal = UNNotificationAction(identifier: "reveal", title: "Finder'da göster", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "clip", actions: [edit, reveal], intentIdentifiers: [])])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        startServer()
        observe()
        applyHotkeys()
        updateStatusItem()
        engine.onStop = { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                log("yakalama durdu: \(error?.localizedDescription ?? "-")")
                if self.state == .recording {
                    self.state = .failed
                    self.message = "Ekran yakalama durdu; yeniden başlatılıyor."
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
            message = "Sistem Ayarları › Gizlilik ve Güvenlik › Ekran ve Sistem Sesi Kaydı'nda “Watchtower Replay”i açın."
            if !askedScreen {
                askedScreen = true
                CGRequestScreenCaptureAccess()
            }
            scheduleRestart(after: 4)
            return
        }
        state = .starting
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let wanted = config.displayID ?? CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                throw ReplayMediaError("Ekran bulunamadı.")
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
            let format = SegmentBuffer.Format(codec: config.codec, width: size.width, height: size.height,
                                              bitrate: config.videoBitrate(width: size.width, height: size.height), fps: config.fps)
            let cfg = config
            engine.queue.sync {
                buffer.keepSeconds = Double(cfg.bufferSeconds) + ReplayVideo.segmentSeconds
                buffer.systemAudio = cfg.systemAudio
                buffer.mic = mic != nil
                buffer.configure(format)
            }
            try await engine.start(config: config, display: display, content: content, size: size, mic: mic)
            currentMic = mic
            state = .recording
            message = nil
            log("kayıt başladı \(size.width)x\(size.height)@\(config.fps) mic=\(mic?.name ?? "-")")
        } catch {
            state = .failed
            message = "Kayıt başlatılamadı: \(error.localizedDescription)"
            log("başlatılamadı: \(error)")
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
        log("tampon silindi")
    }

    /// Stops the capture, deletes the buffer and quits (asked by Watchtower before disabling, updating or removing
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
                log("mikrofon: \(old?.name ?? "-") → \(want?.name ?? "-")")
                if config.notifyMicSwitch {
                    notify(title: want != nil ? "Mikrofon: \(want!.name)" : "Mikrofon bağlı değil",
                           body: want != nil ? "Replay Buffer artık bu mikrofonu kaydediyor." : "Öncelik listesindeki mikrofonların hiçbiri bağlı değil.")
                }
            } catch {
                log("mikrofon değiştirilemedi: \(error)")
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
            notify(title: "Replay Buffer durduruldu", body: "Diskte \(Fmt.bytes(free)) boş yer kaldı (sınır \(config.minFreeGB) GB).")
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
        notify(title: c.enabled ? "Replay Buffer başladı" : "Replay Buffer kapatıldı",
               body: c.enabled ? "Son \(ReplayFormat.duration(c.bufferSeconds)) yeniden kayıtta tutuluyor." : "Tampondaki görüntü silindi; kısayolla yeniden açabilirsiniz.")
    }

    // MARK: Saving

    func saveClip() {
        guard engine.running, state == .recording else {
            notify(title: "Kayıt alınamadı", body: state == .paused ? "Replay Buffer kapalı." : state.title)
            return
        }
        guard !saving else { return }
        saving = true
        broadcast()
        if config.sound { NSSound(named: NSSound.Name("Tink"))?.play() }
        let cfg = config
        let appName = frontAppName()
        let buffer = self.buffer
        engine.queue.async {
            buffer.snapshot(seconds: Double(cfg.bufferSeconds)) { segs in
                Task.detached(priority: .userInitiated) {
                    let result = await Self.write(segs, config: cfg, appName: appName)
                    buffer.queue.async { buffer.unlock(segs) }
                    await MainActor.run { ReplayAgent.shared.finishedSaving(result) }
                }
            }
        }
    }

    private func frontAppName() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
        // Never name an app that is censored, hidden or not part of the picture.
        if config.appMode == .all && config.rules.contains(where: { $0.app.bundleID == id }) { return nil }
        if config.appMode == .include && !config.included.contains(where: { $0.bundleID == id }) { return nil }
        if id == Bundle.main.bundleIdentifier || id == "com.apple.finder" || id == "com.apple.loginwindow" { return nil }
        return app.localizedName
    }

    nonisolated static func write(_ segs: [SegmentBuffer.Segment], config cfg: ReplayConfig, appName: String?) async -> Result<(URL, Double), Error> {
        guard !segs.isEmpty else { return .failure(ReplayMediaError("Tamponda henüz kayıt yok.")) }
        let dir = cfg.recordingsDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = ReplayLibrary.uniqueURL(in: dir, name: ReplayLibrary.clipName(app: appName), ext: cfg.container.ext)
        let pieces = segs.map { ReplayPiece(url: $0.url, laneHint: .init(system: $0.hasSystem, mic: $0.hasMic)) }
        let gains = ReplayGains(system: pow(10, cfg.systemGainDB / 20), mic: 1)
        let total = segs.reduce(0) { $0 + $1.duration }
        do {
            try await ReplayPipeline(pieces: pieces, output: out, options: ReplayOutput(container: cfg.container, video: .passthrough), gains: gains).run()
            return .success((out, total))
        } catch {
            log("birleştirme (kopyalama) başarısız, yeniden kodlanıyor: \(error)")
            do {
                try await ReplayPipeline(pieces: pieces, output: out,
                                         options: ReplayOutput(container: cfg.container, video: .encode(codec: cfg.codec, quality: cfg.quality, bitrate: nil, maxHeight: nil, maxFPS: nil)),
                                         gains: gains).run()
                return .success((out, total))
            } catch {
                return .failure(error)
            }
        }
    }

    private func finishedSaving(_ result: Result<(URL, Double), Error>) {
        saving = false
        switch result {
        case .success(let (url, seconds)):
            lastClip = url
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
            log("kaydedildi: \(url.lastPathComponent) \(Int(seconds)) sn")
            ReplayLibrary.notifyChanged()
            if config.notify {
                // Our own panel (not a system notification): it carries "Düzenle" and the QuickCut choices.
                showHUD(title: "Kayıt alındı", body: "Son \(ReplayFormat.duration(Int(seconds.rounded()))) kaydedildi (\(Fmt.bytes(size))).",
                        clip: url, seconds: seconds)
            }
        case .failure(let e):
            log("kaydedilemedi: \(e)")
            notify(title: "Kayıt kaydedilemedi", body: e.localizedDescription)
        }
        broadcast()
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

    /// QuickCut from the notice: keeps the last `minutes` of the clip (in place; the original goes to the Trash).
    private func quickCut(_ clip: URL, minutes: Int) {
        showHUD(title: "QuickCut", body: "Son \(String(minutes)) dakika ayrılıyor…", clip: nil, busy: true)
        Task.detached(priority: .userInitiated) {
            let result: Result<URL, Error>
            do { result = .success(try await ReplayQuickCut.run(url: clip, minutes: minutes)) } catch { result = .failure(error) }
            await MainActor.run {
                let agent = ReplayAgent.shared
                switch result {
                case .success(let u):
                    log("quickcut: \(u.lastPathComponent) son \(minutes) dk")
                    let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
                    agent.showHUD(title: "QuickCut hazır", body: "Kaydın son \(String(minutes)) dakikası kaldı (\(Fmt.bytes(size))). Önceki hali Çöp Kutusu'nda.",
                                  clip: u, seconds: Double(minutes * 60))
                case .failure(let e):
                    log("quickcut başarısız: \(e)")
                    agent.showHUD(title: "QuickCut yapılamadı", body: e.localizedDescription, clip: nil)
                }
            }
        }
    }

    private var hudTimer: Timer?

    private func showHUD(title: String, body: String, clip: URL?, seconds: Double = 0, busy: Bool = false) {
        hud?.close()
        hudTimer?.invalidate()
        let view = HUDView(title: title, message: body, clip: clip, seconds: seconds, busy: busy,
                           close: { [weak self] in self?.hud?.close(); self?.hud = nil },
                           quickCut: { [weak self] minutes in
                               guard let self, let clip else { return }
                               self.quickCut(clip, minutes: minutes)
                           })
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: HUDView.width, height: HUDView.height)
        let panel = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.maxX - HUDView.width - 16, y: f.maxY - HUDView.height - 16))
        }
        panel.orderFrontRegardless()
        hud = panel
        if busy { return }   // stays until the result replaces it
        scheduleHUDClose(panel, after: clip != nil ? 10 : 6)
    }

    /// Closes the panel after a while, but not while the pointer is on it (a default-mode timer also waits while
    /// the QuickCut menu is open).
    private func scheduleHUDClose(_ panel: NSPanel, after seconds: Double) {
        hudTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, self.hud === panel else { return }
                if panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
                    self.scheduleHUDClose(panel, after: 2)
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
        case .noPermission, .failed, .lowDisk: symbol = "exclamationmark.circle"
        default: symbol = "record.circle"
        }
        if button.image?.accessibilityDescription != symbol {
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
            img?.isTemplate = true
            button.image = img
        }
        button.toolTip = "Watchtower Replay — \(state.title)"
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
            let info = NSMenuItem(title: "Tamponda \(ReplayFormat.duration(Int(buffered))) / \(ReplayFormat.duration(config.bufferSeconds)) · \(Fmt.bytes(bytes))", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
        }
        if let m = message, state != .recording {
            let i = NSMenuItem(title: m, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        menu.addItem(.separator())
        let save = item("Son \(ReplayFormat.duration(config.bufferSeconds))'yı kaydet", #selector(menuSave))
        if let h = config.saveHotkey { save.title += "   (\(h.display))" }
        save.isEnabled = state == .recording && !saving
        menu.addItem(save)
        menu.addItem(item(config.enabled ? "Replay Buffer'ı duraklat" : "Replay Buffer'ı başlat", #selector(menuToggle)))
        if state == .noPermission {
            menu.addItem(item("Ekran kaydı iznini ver…", #selector(menuPermission)))
        }
        menu.addItem(.separator())
        let recent = NSMenuItem(title: "Son kayıtlar", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let clips = ReplayLibrary.list(in: config.recordingsDir).prefix(8)
        if clips.isEmpty {
            let none = NSMenuItem(title: "Henüz kayıt yok", action: nil, keyEquivalent: "")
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
        menu.addItem(item("Kayıtlar klasörünü aç", #selector(menuFolder)))
        menu.addItem(.separator())
        menu.addItem(item("Ayarlar (Watchtower)…", #selector(menuSettings)))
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
    @objc private func menuOpenClip(_ sender: NSMenuItem) {
        if let u = sender.representedObject as? URL { ReplayEditorLauncher.open(helper: Bundle.main.executableURL, u) }
    }
    @objc private func menuFolder() {
        try? FileManager.default.createDirectory(at: config.recordingsDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(config.recordingsDir)
    }
    @objc private func menuSettings() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "io.watchtower.app") else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "io.watchtower.app").isEmpty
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
        if s.start() { server = s } else { log("kontrol soketi açılamadı") }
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
            guard let c = args["config"]?.decode(ReplayConfig.self) else { fail("Geçersiz ayar"); return }
            apply(c)
            reply(statusJSON())
        case ReplayCmd.subscribe:
            subscribers[ObjectIdentifier(conn)] = conn
            reply(statusJSON())
        case ReplayCmd.save:
            saveClip()
            reply(.bool(true))
        case ReplayCmd.openEditor:
            guard let p = args["path"]?.stringValue, FileManager.default.fileExists(atPath: p) else { fail("Dosya yok"); return }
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
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            reply(.bool(true))
        case ReplayCmd.quit:
            reply(.bool(true))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated { ReplayAgent.shared.shutDown() }
            }
        default:
            fail("Bilinmeyen komut")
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
            "isolationAvailable": .bool(VoiceIsolation.isAvailable), "isolationActive": .bool(engine.denoiseActive),
            "hotkeyFailed": .array(hotkeyFailed.map { .num(Int($0)) }), "freeBytes": .num(Double(cachedFree)),
            "displayWidth": .num(displaySize.0), "displayHeight": .num(displaySize.1),
        ]
        if let m = currentMic, engine.running { j["mic"] = ["uid": .string(m.uid), "name": .string(m.name)] }
        return .object(j)
    }
}

struct HUDView: View {
    static let width: CGFloat = 430
    static let height: CGFloat = 92
    var title: String
    var message: String
    var clip: URL?
    var seconds: Double = 0
    var busy = false
    var close: () -> Void
    var quickCut: (Int) -> Void = { _ in }
    var body: some View {
        HStack(spacing: 12) {
            if busy {
                ProgressView().controlSize(.small).frame(width: 28)
            } else {
                Image(systemName: clip != nil ? "checkmark.circle.fill" : "record.circle").font(.title).foregroundStyle(clip != nil ? .green : .red)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if let clip {
                HStack(spacing: 6) {
                    Button("Düzenle") {
                        close()
                        ReplayEditorLauncher.open(helper: Bundle.main.executableURL, clip)
                    }
                    let choices = ReplayQuickCut.choices(forSeconds: seconds)
                    if !choices.isEmpty {
                        Menu {
                            Section("Yalnızca son … kalsın") {
                                ForEach(choices, id: \.self) { m in
                                    Button("Son \(String(m)) dakika") { quickCut(m) }
                                }
                            }
                        } label: {
                            Label("QuickCut", systemImage: "scissors")
                        }
                        .menuStyle(.button)
                        .fixedSize()
                        .help("Kaydın yalnızca son birkaç dakikasını sakla")
                    }
                }
            }
            Button { close() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Kapat")
        }
        .padding(14)
        .frame(width: Self.width, height: Self.height)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .preferredColorScheme(.dark)
    }
}
