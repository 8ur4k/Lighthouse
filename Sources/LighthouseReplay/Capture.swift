import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia
import AppKit
import LighthouseKit
import LighthouseReplayKit

/// ScreenCaptureKit streams: the picture (hidden and censored apps left out), the censored apps alone on a clear
/// background (small: `Censor` lays them over the picture blurred or pixelated) and the sound (system audio without
/// the hidden and censored apps, plus the chosen microphone). In "only these apps" mode the picture and the sound
/// include just those apps. Everything they deliver goes to the `SegmentBuffer` on one serial queue.
final class CaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue: DispatchQueue
    let buffer: SegmentBuffer
    let censor = Censor()
    var onStop: ((Error?) -> Void)?

    private var videoStream: SCStream?
    private var audioStream: SCStream?
    private var overlayStream: SCStream?
    private var overlaySize = (width: 2, height: 2)
    /// The last picture as ScreenCaptureKit sent it (before the censor): laid under a newer overlay when only a
    /// censored window changed (the main picture, which leaves it out, then sends nothing).
    private var lastRaw: CVPixelBuffer?
    private var micProcessor: MicProcessor?
    /// Sound taken directly (`directAudio`): system sound tap and microphone device (nil: ScreenCaptureKit's sound).
    private var tap: SystemAudioTap?
    private var micInput: MicDeviceInput?
    /// The direct sound is running (false: ScreenCaptureKit's sound, or no sound).
    private(set) var directActive = false
    /// Why the direct sound could not start (ScreenCaptureKit's sound took over).
    private(set) var directError: String?
    private var lastFrame: CVPixelBuffer?
    private var lastFrameHost = 0.0
    private var repeater: DispatchSourceTimer?
    private var frameCount = 0
    private var fpsWindowStart = CACurrentMediaTime()
    private(set) var measuredFPS = 0.0
    private(set) var micLevel: Float = 0
    private(set) var running = false
    private var config = ReplayConfig()
    private var display: SCDisplay?
    private(set) var micUID: String?

    init(bufferDir: URL) {
        queue = DispatchQueue(label: "io.lighthouse.replay.capture", qos: .userInitiated)
        buffer = SegmentBuffer(queue: queue, dir: bufferDir)
    }

    // MARK: Filters

    /// Apps of the lists as ScreenCaptureKit knows them right now (an app not running is simply not matched).
    private static func apps(_ ids: Set<String>, in content: SCShareableContent) -> [SCRunningApplication] {
        content.applications.filter { ids.contains($0.bundleIdentifier) }
    }

    private static let ownBundleID = Bundle.main.bundleIdentifier ?? Replay.label

    struct Filters {
        var video: SCContentFilter
        var audio: SCContentFilter
        /// Only the censored apps (nil: no censor rules).
        var overlay: SCContentFilter?
        var censored: Set<pid_t>
        var invisible: Set<pid_t>
        var censoredPaths: [String] = []
        var hiddenPaths: [String] = []
    }

    /// Bundle folders of the apps (with a trailing slash), every installed copy.
    static func bundleFolders(_ apps: [ReplayApp]) -> [String] {
        var out = Set<String>()
        for a in apps {
            if !a.path.isEmpty { out.insert(URL(fileURLWithPath: a.path).resolvingSymlinksInPath().path + "/") }
            for u in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: a.bundleID) {
                out.insert(u.resolvingSymlinksInPath().path + "/")
            }
        }
        return Array(out)
    }

    static func filters(_ cfg: ReplayConfig, display: SCDisplay, content: SCShareableContent) -> Filters {
        let me = apps([ownBundleID], in: content)
        let mePIDs = Set(me.map(\.processID))
        switch cfg.appMode {
        case .all:
            let hidden = apps(Set(cfg.rules.filter { $0.action == .hide }.map(\.app.bundleID)), in: content)
            let censored = apps(Set(cfg.rules.filter { $0.action == .censor }.map(\.app.bundleID)), in: content)
            // Censored apps are left out of the picture like hidden ones (nothing of them can slip into a frame, not
            // even while a window appears or animates); their covered look comes from the overlay stream.
            let video = SCContentFilter(display: display, excludingApplications: hidden + censored + me, exceptingWindows: [])
            let audio = SCContentFilter(display: display, excludingApplications: hidden + censored + me, exceptingWindows: [])
            let hasCensorRules = cfg.rules.contains { $0.action == .censor }
            let overlay = hasCensorRules ? SCContentFilter(display: display, including: censored, exceptingWindows: []) : nil
            return Filters(video: video, audio: audio, overlay: overlay, censored: Set(censored.map(\.processID)),
                           invisible: Set(hidden.map(\.processID)).union(mePIDs),
                           censoredPaths: bundleFolders(cfg.rules.filter { $0.action == .censor }.map(\.app)),
                           hiddenPaths: bundleFolders(cfg.rules.filter { $0.action == .hide }.map(\.app)))
        case .include:
            let inc = apps(Set(cfg.included.map(\.bundleID)), in: content).filter { $0.bundleIdentifier != ownBundleID }
            // Nothing of the list running yet: an empty picture with no sound until one of them starts.
            let video = SCContentFilter(display: display, including: inc, exceptingWindows: [])
            return Filters(video: video, audio: video, overlay: nil, censored: [], invisible: [])
        }
    }

    // MARK: Start / stop

    func start(config cfg: ReplayConfig, display: SCDisplay, content: SCShareableContent, size: (width: Int, height: Int), mic: ReplayMic?) async throws {
        await stop()
        self.config = cfg
        self.display = display
        let f = Self.filters(cfg, display: display, content: content)
        queue.sync {
            censor.censoredPIDs = f.censored
            censor.invisiblePIDs = f.invisible
            censor.censoredPaths = f.censoredPaths
            censor.hiddenPaths = f.hiddenPaths
            censor.style = cfg.censorStyle
            censor.displayBounds = CGDisplayBounds(display.displayID)
            micProcessor = mic != nil ? MicProcessor(settings: MicProcessor.Settings(cfg)) : nil
            lastFrame = nil
            lastRaw = nil
            censor.setOverlay(nil)
        }
        // About 640 pixels wide is plenty for a blurred or pixelated look (and cheap to capture).
        let k = min(1, 640 / Double(max(size.width, 1)))
        overlaySize = (max(2, Int(Double(size.width) * k / 2) * 2), max(2, Int(Double(size.height) * k / 2) * 2))

        let vc = SCStreamConfiguration()
        vc.width = size.width
        vc.height = size.height
        vc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(cfg.fps))
        vc.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        vc.colorSpaceName = CGColorSpace.sRGB
        vc.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        vc.showsCursor = cfg.showCursor
        vc.queueDepth = 8
        vc.capturesAudio = false
        vc.scalesToFit = true
        let vs = SCStream(filter: f.video, configuration: vc, delegate: self)
        try vs.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await vs.startCapture()
        videoStream = vs
        if let o = f.overlay { try await startOverlay(filter: o) }

        if cfg.systemAudio || mic != nil {
            try await startSound(config: cfg, filter: f.audio, mic: mic)
        }
        micUID = mic?.uid
        running = true
        startRepeater()
    }

    /// Direct sound when the setting asks for it and it starts, else ScreenCaptureKit's.
    private func startSound(config cfg: ReplayConfig, filter: SCContentFilter, mic: ReplayMic?) async throws {
        directError = nil
        if cfg.directAudio {
            do {
                try startDirect(config: cfg, mic: mic)
                return
            } catch {
                stopDirect()
                directError = error.localizedDescription
                NSLog("Lighthouse Replay: direct sound failed, using ScreenCaptureKit: \(error)")
            }
        }
        try await startAudio(filter: filter, mic: mic)
    }

    /// Bundle folders and running processes of Lighthouse itself: the Sound Mixer plays its copies of apps' sound from
    /// there, and the tap already gets the originals.
    private static func lighthouseExclusions() -> (folders: [String], pids: Set<pid_t>) {
        var folders = Set(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: WT.appBundleID).map { $0.resolvingSymlinksInPath().path + "/" })
        var pids: Set<pid_t> = [getpid()]
        for a in NSRunningApplication.runningApplications(withBundleIdentifier: WT.appBundleID) {
            pids.insert(a.processIdentifier)
            if let u = a.bundleURL { folders.insert(u.resolvingSymlinksInPath().path + "/") }
        }
        return (Array(folders), pids)
    }

    static func tapScope(_ cfg: ReplayConfig) -> SystemAudioTap.Scope {
        switch cfg.appMode {
        case .all:
            let l = lighthouseExclusions()
            let left = bundleFolders(cfg.rules.filter { $0.action == .hide || $0.action == .censor }.map(\.app))
            return .allBut(folders: left + l.folders + [Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"], pids: l.pids)
        case .include:
            return .only(folders: bundleFolders(cfg.included))
        }
    }

    private func startDirect(config cfg: ReplayConfig, mic: ReplayMic?) throws {
        if cfg.systemAudio {
            let t = SystemAudioTap(scope: Self.tapScope(cfg)) { [weak self] sb in
                guard let self else { return }
                self.queue.async { self.buffer.appendSystem(sb) }
            }
            try t.start()
            tap = t
        }
        if let mic { try startMicDevice(mic) }
        directActive = true
    }

    private func startMicDevice(_ mic: ReplayMic) throws {
        let m = MicDeviceInput()
        try m.start(uid: mic.uid) { [weak self] sb in
            guard let self else { return }
            self.queue.async { self.micSample(sb) }
        }
        micInput = m
    }

    private func stopDirect() {
        tap?.stop()
        tap = nil
        micInput?.stop()
        micInput = nil
        directActive = false
    }

    private func micSample(_ sb: CMSampleBuffer) {
        if let p = micProcessor, let out = p.process(sb) {
            buffer.appendMic(out)
            micLevel = max(p.level, micLevel * 0.85)
        }
    }

    private func startAudio(filter: SCContentFilter, mic: ReplayMic?) async throws {
        let ac = SCStreamConfiguration()
        ac.width = 2
        ac.height = 2
        ac.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        ac.showsCursor = false
        ac.capturesAudio = config.systemAudio
        ac.sampleRate = Int(Replay.sampleRate)
        ac.channelCount = 2
        ac.excludesCurrentProcessAudio = true
        if let mic {
            ac.captureMicrophone = true
            ac.microphoneCaptureDeviceID = mic.uid
        }
        let s = SCStream(filter: filter, configuration: ac, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if config.systemAudio { try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
        if mic != nil { try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        try await s.startCapture()
        audioStream = s
    }

    /// The censored apps alone, small, on a clear background (BGRA keeps the alpha: it says where they are).
    private func startOverlay(filter: SCContentFilter) async throws {
        let oc = SCStreamConfiguration()
        oc.width = overlaySize.width
        oc.height = overlaySize.height
        oc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(config.fps))
        oc.pixelFormat = kCVPixelFormatType_32BGRA
        oc.colorSpaceName = CGColorSpace.sRGB
        oc.backgroundColor = CGColor.clear
        oc.showsCursor = false
        oc.capturesAudio = false
        oc.scalesToFit = true
        oc.queueDepth = 5
        let s = SCStream(filter: filter, configuration: oc, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        overlayStream = s
    }

    func stop() async {
        running = false
        repeater?.cancel()
        repeater = nil
        let v = videoStream, a = audioStream, o = overlayStream
        videoStream = nil
        audioStream = nil
        overlayStream = nil
        try? await v?.stopCapture()
        try? await a?.stopCapture()
        try? await o?.stopCapture()
        stopDirect()
        queue.sync {
            buffer.closeCurrent()
            lastFrame = nil
            lastRaw = nil
            censor.setOverlay(nil)
            micLevel = 0
        }
    }

    /// Apps started or quit, or the lists changed: matched again (no restart, nothing lost).
    func refreshFilters(content: SCShareableContent, config cfg: ReplayConfig? = nil) async {
        guard running, let display else { return }
        if let cfg { config = cfg }
        let f = Self.filters(config, display: display, content: content)
        // New folders first (a window of a newly listed app is covered from the frame at once), the overlay before the
        // picture leaves an app out, and the censor counts an app as left out only once the picture's filter is in
        // effect: no frame in between shows it uncovered.
        queue.sync {
            censor.censoredPaths = f.censoredPaths
            censor.hiddenPaths = f.hiddenPaths
            censor.censoredPIDs.formIntersection(f.censored)
            censor.invisiblePIDs.formIntersection(f.invisible)
        }
        if let o = f.overlay {
            if let s = overlayStream {
                try? await s.updateContentFilter(o)
            } else {
                try? await startOverlay(filter: o)
            }
        } else if let s = overlayStream {
            overlayStream = nil
            try? await s.stopCapture()
            queue.sync { censor.setOverlay(nil) }
        }
        try? await videoStream?.updateContentFilter(f.video)
        try? await audioStream?.updateContentFilter(f.audio)
        tap?.update(scope: Self.tapScope(config))
        // The filter change reaches the frames a moment later.
        try? await Task.sleep(nanoseconds: 150_000_000)
        queue.sync {
            censor.censoredPIDs = f.censored
            censor.invisiblePIDs = f.invisible
        }
    }

    /// An app was just started: the censor looks at every frame for a while.
    func appLaunched() {
        queue.async { self.censor.appLaunched() }
    }

    /// Switches the microphone (priority list) without touching the picture.
    func switchMic(_ mic: ReplayMic?, settings: MicProcessor.Settings) async throws {
        guard running, let display else { return }
        if mic?.uid == micUID { return }
        if directActive {
            micInput?.stop()
            micInput = nil
            queue.sync { micProcessor = mic != nil ? MicProcessor(settings: settings) : nil }
            micUID = mic?.uid
            if let mic { try startMicDevice(mic) }
            return
        }
        if let a = audioStream {
            audioStream = nil
            try? await a.stopCapture()
        }
        queue.sync { micProcessor = mic != nil ? MicProcessor(settings: settings) : nil }
        micUID = mic?.uid
        if config.systemAudio || mic != nil {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
            try await startAudio(filter: Self.filters(config, display: display, content: content).audio, mic: mic)
        }
    }

    func updateMicSettings(_ s: MicProcessor.Settings) {
        queue.async { self.micProcessor?.update(s) }
    }

    var denoiseActive: Bool { queue.sync { micProcessor?.denoiseActive ?? false } }

    // MARK: Samples

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid else { return }
        switch type {
        case .screen:
            if stream === overlayStream {
                overlayFrame(sb)
                return
            }
            guard stream === videoStream else { return }
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let pb = sb.imageBuffer else { return }
            let frame = censor.apply(pb) ?? pb
            lastRaw = pb
            lastFrame = frame
            lastFrameHost = sb.presentationTimeStamp.seconds
            buffer.appendVideo(frame, pts: sb.presentationTimeStamp)
            countFrame()
        case .audio:
            buffer.appendSystem(sb)
        case .microphone:
            micSample(sb)
        @unknown default:
            break
        }
    }

    private func overlayFrame(_ sb: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        switch status {
        case .complete, .started:
            guard let pb = sb.imageBuffer else { return }
            let had = censor.hasOverlayContent
            censor.setOverlay(pb)
            // Only a censored window changed (scrolling, a new message…): the picture sends nothing then, so the last
            // one is covered again with the new look.
            guard had || censor.hasOverlayContent, let base = lastRaw else { return }
            let pts = sb.presentationTimeStamp
            guard pts.seconds - lastFrameHost >= 1.5 / Double(max(config.fps, 1)) else { return }
            let frame = censor.apply(base) ?? base
            lastFrame = frame
            lastFrameHost = pts.seconds
            buffer.appendVideo(frame, pts: pts)
        case .blank, .stopped:
            censor.setOverlay(nil)
        default:
            break
        }
    }

    private func countFrame() {
        frameCount += 1
        let now = CACurrentMediaTime()
        if now - fpsWindowStart >= 1 {
            measuredFPS = Double(frameCount) / (now - fpsWindowStart)
            frameCount = 0
            fpsWindowStart = now
        }
    }

    /// ScreenCaptureKit sends no frame while nothing changes on screen: repeat the last one twice a second so the
    /// buffer files keep turning and the timeline stays continuous.
    private func startRepeater() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.25)
        t.setEventHandler { [weak self] in
            guard let self, self.running, let f = self.lastFrame else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if now.seconds - self.lastFrameHost >= 0.5 {
                // Censored windows may have moved even though ScreenCaptureKit saw no change of the rest.
                self.lastFrameHost = now.seconds
                self.buffer.appendVideo(f, pts: now)
            }
            self.micLevel *= 0.7
        }
        t.resume()
        repeater = t
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard stream === videoStream || stream === audioStream || stream === overlayStream else { return }
        running = false
        onStop?(error)
    }

    func snapshotStats() -> (fps: Double, micLevel: Float, buffered: Double, bytes: Int64, dropped: Int, error: String?) {
        queue.sync { (measuredFPS, micLevel, buffer.bufferedSeconds, buffer.bufferedBytes, buffer.droppedFrames, buffer.lastError) }
    }
}
