import Foundation
import AppKit
import AVFoundation
import CoreAudio
import CoreMedia
import ScreenCaptureKit
import LighthouseReplayKit

/// Screen Share mode: a window of this service, placed outside every display (never seen, never in the mouse's way,
/// yet "on screen" for ScreenCaptureKit), that shows the screen with the Replay censor rules applied and plays a sound
/// mix of its own. A call/stream app shares this window ("Lighthouse Screen Share") instead of the screen: the other
/// side gets the censored picture and only this window's sound.
///
/// The sound mix is every app's original sound except hidden/censored apps, Lighthouse itself (the mixer's copies) and
/// apps that recorded sound during this session (a call app's voices never go back into its own stream). Lighthouse
/// mutes this process to the speakers with a `.muted` process tap (measured 2026-12-20: captures still get it at full
/// level) and only then allows the sound (`setAudioAllowed`): nothing is ever heard twice by the user.
/// A whole-display share would also get the muted mix, so it plays only while the mode is on.
@MainActor
final class StreamHost {
    static let shared = StreamHost()

    private(set) var on = false
    private(set) var audioAllowed = false
    private(set) var error: String?
    /// Apps left out of the sound because they recorded during this session (names, for the app).
    private(set) var excludedNames: [String] = []
    private var excludedBundles: Set<String> = []
    private var window: NSWindow?
    private var layer: AVSampleBufferDisplayLayer?
    private var capture: StreamCapture?
    private var player: StreamAudioPlayer?
    private var recordingTimer: Timer?
    private var config = ReplayConfig()
    private var observingScreens = false
    var onChange: (() -> Void)?

    var fps: Double { capture?.fps ?? 0 }

    func setOn(_ want: Bool, config cfg: ReplayConfig) {
        guard want != on else { return }
        config = cfg
        if want { start() } else { stop() }
        onChange?()
    }

    func setAudioAllowed(_ allowed: Bool) {
        guard allowed != audioAllowed else { return }
        audioAllowed = allowed && on
        player?.allowed = audioAllowed
        onChange?()
    }

    /// The Lighthouse connection that asked for the mode closed (Lighthouse quit or crashed): its mute tap is gone, so
    /// the mix would be heard; the mode ends.
    func ownerGone() {
        guard on else { return }
        log("screen share: Lighthouse went away, mode off")
        stop()
        onChange?()
    }

    func configChanged(_ cfg: ReplayConfig) {
        config = cfg
        guard on else { return }
        capture?.censor.style = cfg.censorStyle
        refreshFilters()
    }

    func appLaunched() { capture?.appLaunched() }

    func refreshFilters() {
        guard on, let capture else { return }
        let cfg = config, excluded = excludedBundles
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
            await capture.refresh(content: content, config: cfg, excluded: excluded)
        }
    }

    // MARK: Start / stop

    private func start() {
        on = true
        error = nil
        excludedBundles = []
        excludedNames = []
        audioAllowed = false
        let p = StreamAudioPlayer()
        player = p
        do { try p.start() } catch { self.error = String(localized: "Sound could not be prepared: \(error.localizedDescription)") }
        checkRecording()
        let t = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { StreamHost.shared.checkRecording() } }
        RunLoop.main.add(t, forMode: .common)
        recordingTimer = t
        let cfg = config, excluded = excludedBundles
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let wanted = cfg.displayID ?? CGMainDisplayID()
                guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else {
                    throw ReplayMediaError(String(localized: "No display found."))
                }
                guard self.on else { return }
                let (layer, size) = self.makeWindow(display: display)
                let c = StreamCapture(layer: layer, player: p)
                self.capture = c
                try await c.start(config: cfg, display: display, content: content, size: size, excluded: excluded)
                log("screen share: on, \(size.width)×\(size.height)")
            } catch {
                self.error = error.localizedDescription
                log("screen share failed: \(error)")
            }
            self.onChange?()
        }
    }

    private func stop() {
        on = false
        audioAllowed = false
        recordingTimer?.invalidate()
        recordingTimer = nil
        player?.stop()
        player = nil
        if let c = capture { Task { await c.stop() } }
        capture = nil
        window?.orderOut(nil)
        window = nil
        layer = nil
        excludedNames = []
        excludedBundles = []
        log("screen share: off")
    }

    // MARK: Window

    /// Outside the union of all displays (with room to spare): no display shows it and the pointer cannot reach it.
    private static func hiddenOrigin(size: NSSize) -> NSPoint {
        let union = NSScreen.screens.reduce(NSRect.zero) { $0.union($1.frame) }
        return NSPoint(x: union.maxX + 4000, y: union.maxY + 4000)
    }

    private func makeWindow(display: SCDisplay) -> (AVSampleBufferDisplayLayer, (width: Int, height: Int)) {
        var pw = display.width, ph = display.height
        if let mode = CGDisplayCopyDisplayMode(display.displayID) { pw = mode.pixelWidth; ph = mode.pixelHeight }
        // At most 2560 wide: plenty for a stream, and the censor's cost grows with the pixels.
        let k = min(1, 2560 / Double(max(pw, 1)))
        let size = (width: max(2, Int(Double(pw) * k / 2) * 2), height: max(2, Int(Double(ph) * k / 2) * 2))
        let points = NSSize(width: display.width, height: display.height)
        let w = NSWindow(contentRect: NSRect(origin: Self.hiddenOrigin(size: points), size: points), styleMask: [.borderless],
                         backing: .buffered, defer: false)
        w.title = String(localized: "Lighthouse Screen Share")
        w.isReleasedWhenClosed = false
        w.hasShadow = false
        w.isOpaque = true
        w.backgroundColor = .black
        w.ignoresMouseEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(origin: .zero, size: points))
        v.wantsLayer = true
        let l = AVSampleBufferDisplayLayer()
        l.videoGravity = .resizeAspect
        l.backgroundColor = CGColor.black
        l.frame = v.bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer?.addSublayer(l)
        w.contentView = v
        w.orderFrontRegardless()
        w.setFrameOrigin(Self.hiddenOrigin(size: points))
        window = w
        layer = l
        if !observingScreens {
            observingScreens = true
            // A display added or moved: the window goes outside the new arrangement.
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard let w = StreamHost.shared.window else { return }
                    w.setFrameOrigin(StreamHost.hiddenOrigin(size: w.frame.size))
                }
            }
        }
        return (l, size)
    }

    // MARK: Apps that record sound

    /// Every app that records sound now (Core Audio's per-process input flag) is left out of the mix for the rest of
    /// the session: a call app may stop its input while its microphone is muted, and its voices must still stay out.
    private func checkRecording() {
        guard on else { return }
        var added = false
        for (pid, bundle) in StreamHost.recordingApps() where !excludedBundles.contains(bundle.id) {
            if bundle.id.hasPrefix("io.lighthouse.") { continue }
            excludedBundles.insert(bundle.id)
            excludedNames.append(bundle.name)
            log("screen share: \(bundle.name) (pid \(pid)) records sound, left out of the mix")
            added = true
        }
        if added {
            refreshFilters()
            onChange?()
        }
    }

    struct BundleInfo { let id: String; let name: String; let path: String }

    static func recordingApps() -> [(pid_t, BundleInfo)] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        func u32(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
            var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0
            var sz = UInt32(4)
            return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &v) == noErr ? v : 0
        }
        var out: [(pid_t, BundleInfo)] = []
        for o in ids where u32(o, kAudioProcessPropertyIsRunningInput) != 0 {
            let pid = pid_t(bitPattern: u32(o, kAudioProcessPropertyPID))
            guard pid > 0, pid != getpid(), let b = outerBundle(pid) else { continue }
            out.append((pid, b))
        }
        return out
    }

    /// The outermost .app around a process's executable (a helper inside Discord.app counts as Discord).
    static func outerBundle(_ pid: pid_t) -> BundleInfo? {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        let path = String(cString: buf)
        guard let r = path.range(of: ".app/") else { return nil }
        let appPath = String(path[..<r.upperBound].dropLast())
        guard let b = Bundle(path: appPath), let id = b.bundleIdentifier else { return nil }
        let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        return BundleInfo(id: id, name: name, path: appPath)
    }
}

/// The streams behind Screen Share mode: picture (hidden and censored apps left out), the censored apps alone for the
/// censor overlay, and the sound mix. Frames go to the window's layer, sound to the player.
final class StreamCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "io.lighthouse.replay.stream", qos: .userInteractive)
    let censor = Censor()
    private let layer: AVSampleBufferDisplayLayer
    private let player: StreamAudioPlayer
    private var videoStream: SCStream?
    private var overlayStream: SCStream?
    private var audioStream: SCStream?
    private var lastRaw: CVPixelBuffer?
    private var lastShown = 0.0
    private var display: SCDisplay?
    private var overlaySize = (width: 2, height: 2)
    private var fpsCount = 0
    private var fpsStart = CACurrentMediaTime()
    private var measured = 0.0
    private static let frameRate = 30

    var fps: Double { queue.sync { measured } }

    init(layer: AVSampleBufferDisplayLayer, player: StreamAudioPlayer) {
        self.layer = layer
        self.player = player
    }

    /// The sound mix: everything but hidden/censored apps, Lighthouse and its services, and the recording apps.
    static func audioFilter(_ cfg: ReplayConfig, display: SCDisplay, content: SCShareableContent, excluded: Set<String>) -> SCContentFilter {
        let hidden = Set(cfg.rules.map(\.app.bundleID))
        func out(_ id: String) -> Bool {
            id.hasPrefix("io.lighthouse.") || hidden.contains(id) || excluded.contains(id) || excluded.contains { id.hasPrefix($0 + ".") }
        }
        switch cfg.appMode {
        case .all:
            return SCContentFilter(display: display, excludingApplications: content.applications.filter { out($0.bundleIdentifier) }, exceptingWindows: [])
        case .include:
            let inc = Set(cfg.included.map(\.bundleID))
            return SCContentFilter(display: display, including: content.applications.filter { inc.contains($0.bundleIdentifier) && !out($0.bundleIdentifier) },
                                   exceptingWindows: [])
        }
    }

    func start(config cfg: ReplayConfig, display: SCDisplay, content: SCShareableContent, size: (width: Int, height: Int), excluded: Set<String>) async throws {
        self.display = display
        let f = CaptureEngine.filters(cfg, display: display, content: content)
        queue.sync {
            censor.censoredPIDs = f.censored
            censor.invisiblePIDs = f.invisible
            censor.censoredPaths = f.censoredPaths
            censor.hiddenPaths = f.hiddenPaths
            censor.style = cfg.censorStyle
            censor.displayBounds = CGDisplayBounds(display.displayID)
        }
        let k = min(1, 640 / Double(max(size.width, 1)))
        overlaySize = (max(2, Int(Double(size.width) * k / 2) * 2), max(2, Int(Double(size.height) * k / 2) * 2))

        let vc = SCStreamConfiguration()
        vc.width = size.width
        vc.height = size.height
        vc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.frameRate))
        vc.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        vc.colorSpaceName = CGColorSpace.sRGB
        vc.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        vc.showsCursor = true
        vc.queueDepth = 6
        vc.scalesToFit = true
        let vs = SCStream(filter: f.video, configuration: vc, delegate: self)
        try vs.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await vs.startCapture()
        videoStream = vs
        if let o = f.overlay { try await startOverlay(o) }

        let ac = SCStreamConfiguration()
        ac.width = 2
        ac.height = 2
        ac.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        ac.showsCursor = false
        ac.capturesAudio = true
        ac.sampleRate = 48000
        ac.channelCount = 2
        // Never our own playback (the mix would feed itself).
        ac.excludesCurrentProcessAudio = true
        let a = SCStream(filter: Self.audioFilter(cfg, display: display, content: content, excluded: excluded), configuration: ac, delegate: self)
        try a.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try a.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await a.startCapture()
        audioStream = a
    }

    private func startOverlay(_ filter: SCContentFilter) async throws {
        let oc = SCStreamConfiguration()
        oc.width = overlaySize.width
        oc.height = overlaySize.height
        oc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.frameRate))
        oc.pixelFormat = kCVPixelFormatType_32BGRA
        oc.colorSpaceName = CGColorSpace.sRGB
        oc.backgroundColor = CGColor.clear
        oc.showsCursor = false
        oc.scalesToFit = true
        oc.queueDepth = 5
        let s = SCStream(filter: filter, configuration: oc, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        overlayStream = s
    }

    func stop() async {
        let v = videoStream, o = overlayStream, a = audioStream
        videoStream = nil
        overlayStream = nil
        audioStream = nil
        try? await v?.stopCapture()
        try? await o?.stopCapture()
        try? await a?.stopCapture()
        queue.sync {
            lastRaw = nil
            censor.setOverlay(nil)
        }
    }

    func appLaunched() { queue.async { self.censor.appLaunched() } }

    /// Same order as the Replay engine: new folders first, overlay before the picture leaves an app out.
    func refresh(content: SCShareableContent, config cfg: ReplayConfig, excluded: Set<String>) async {
        guard let display else { return }
        let f = CaptureEngine.filters(cfg, display: display, content: content)
        queue.sync {
            censor.censoredPaths = f.censoredPaths
            censor.hiddenPaths = f.hiddenPaths
            censor.censoredPIDs.formIntersection(f.censored)
            censor.invisiblePIDs.formIntersection(f.invisible)
        }
        if let o = f.overlay {
            if let s = overlayStream { try? await s.updateContentFilter(o) } else { try? await startOverlay(o) }
        } else if let s = overlayStream {
            overlayStream = nil
            try? await s.stopCapture()
            queue.sync { censor.setOverlay(nil) }
        }
        try? await videoStream?.updateContentFilter(f.video)
        try? await audioStream?.updateContentFilter(Self.audioFilter(cfg, display: display, content: content, excluded: excluded))
        try? await Task.sleep(nanoseconds: 150_000_000)
        queue.sync {
            censor.censoredPIDs = f.censored
            censor.invisiblePIDs = f.invisible
        }
    }

    // MARK: Samples

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid else { return }
        switch type {
        case .screen:
            guard let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = att.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
            if stream === overlayStream {
                switch status {
                case .complete, .started:
                    guard let pb = sb.imageBuffer else { return }
                    let had = censor.hasOverlayContent
                    censor.setOverlay(pb)
                    // Only a censored window changed: the picture sends nothing, so the last one is covered again.
                    guard had || censor.hasOverlayContent, let base = lastRaw,
                          CACurrentMediaTime() - lastShown >= 1.5 / Double(Self.frameRate) else { return }
                    show(censor.apply(base) ?? base)
                case .blank, .stopped:
                    censor.setOverlay(nil)
                default: break
                }
                return
            }
            guard stream === videoStream, status == .complete, let pb = sb.imageBuffer else { return }
            lastRaw = pb
            show(censor.apply(pb) ?? pb)
        case .audio:
            player.schedule(sb)
        default:
            break
        }
    }

    private func show(_ pb: CVPixelBuffer) {
        lastShown = CACurrentMediaTime()
        var fmt: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &fmt) == noErr, let fmt else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: fmt, sampleTiming: &timing,
                                                       sampleBufferOut: &out) == noErr, let out else { return }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(out, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let r = layer.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        r.enqueue(out)
        fpsCount += 1
        let now = CACurrentMediaTime()
        if now - fpsStart >= 1 {
            measured = Double(fpsCount) / (now - fpsStart)
            fpsCount = 0
            fpsStart = now
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("screen share stream stopped: \(error)")
    }
}

/// Plays the mix in this process. Silent (nothing scheduled) until Lighthouse has muted this process to the speakers;
/// a short queue (≤ ~150 ms) so the sound stays with the picture.
final class StreamAudioPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private let lock = NSLock()
    private var queued = 0
    private var _allowed = false
    private var observer: NSObjectProtocol?

    var allowed: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _allowed }
        set { lock.lock(); _allowed = newValue; lock.unlock() }
    }

    func start() throws {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try engine.start()
        node.play()
        // The output device changed: the engine stops by itself.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.queued = 0; self.lock.unlock()
            try? self.engine.start()
            self.node.play()
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        node.stop()
        engine.stop()
    }

    func schedule(_ sb: CMSampleBuffer) {
        lock.lock()
        let ok = _allowed && queued < 7
        if ok { queued += 1 }
        lock.unlock()
        guard ok else { return }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { done(); return }
        buf.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: buf.mutableAudioBufferList) == noErr else {
            done()
            return
        }
        node.scheduleBuffer(buf) { [weak self] in self?.done() }
    }

    private func done() {
        lock.lock()
        queued = max(0, queued - 1)
        lock.unlock()
    }
}

/// `--stream-test` only: the `.muted` tap Lighthouse puts on the service, made by the service itself.
enum StreamTestMute {
    nonisolated(unsafe) static var tap = AudioObjectID(kAudioObjectUnknown)

    static func muteSelf() -> Bool {
        var p = getpid()
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj) == noErr,
              obj != kAudioObjectUnknown else { return false }
        let d = CATapDescription(stereoMixdownOfProcesses: [obj])
        d.isPrivate = true
        d.muteBehavior = .muted
        return AudioHardwareCreateProcessTap(d, &tap) == noErr && tap != kAudioObjectUnknown
    }
}
