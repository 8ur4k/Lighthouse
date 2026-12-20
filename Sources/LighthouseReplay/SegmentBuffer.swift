import Foundation
import AVFoundation
import CoreMedia
import LighthouseReplayKit

/// The rolling buffer: the stream is written into short files (`ReplayVideo.segmentSeconds` each, every one starting
/// with a key frame); the oldest are deleted as new ones arrive. Saving joins the newest files without re-encoding the
/// picture. Every method runs on the capture queue.
final class SegmentBuffer: @unchecked Sendable {
    struct Format: Equatable {
        var codec: ReplayCodec
        var width: Int
        var height: Int
        var bitrate: Int
        var fps: Int
    }
    /// Audio tracks of the next files (may change any time: each file says what it has).
    var systemAudio = true
    var mic = false

    struct Segment {
        var url: URL
        var start: Double       // host seconds
        var duration: Double
        var bytes: Int64
        var hasSystem: Bool
        var hasMic: Bool
    }

    private final class Writer {
        let url: URL
        let writer: AVAssetWriter
        let video: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let system: AVAssetWriterInput?
        let mic: AVAssetWriterInput?
        let start: CMTime
        var end: CMTime?
        var closingSince: Date?
        var sysDone = true
        var micDone = true
        var wroteSystem = false
        var wroteMic = false

        init(url: URL, format: Format, systemAudio: Bool, mic withMic: Bool, start: CMTime) throws {
            self.url = url
            self.start = start
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let settings = ReplayVideo.compression(codec: format.codec, width: format.width, height: format.height,
                                                   bitrate: format.bitrate, fps: format.fps, realtime: true)
            video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            video.expectsMediaDataInRealTime = true
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
            writer.add(video)
            if systemAudio {
                let i = AVAssetWriterInput(mediaType: .audio, outputSettings: ReplayVideo.aac(channels: 2, bitrate: ReplayVideo.systemAudioBitrate))
                i.expectsMediaDataInRealTime = true
                writer.add(i)
                system = i
            } else { system = nil }
            if withMic {
                let i = AVAssetWriterInput(mediaType: .audio, outputSettings: ReplayVideo.aac(channels: 1, bitrate: ReplayVideo.micAudioBitrate))
                i.expectsMediaDataInRealTime = true
                writer.add(i)
                mic = i
            } else { mic = nil }
            guard writer.startWriting() else { throw writer.error ?? ReplayMediaError(String(localized: "The buffer file could not be opened.")) }
            writer.startSession(atSourceTime: start)
        }

        func accepts(_ t: CMTime) -> Bool { t >= start && (end == nil || t < end!) }
    }

    let queue: DispatchQueue
    let dir: URL
    private(set) var format: Format?
    private var current: Writer?
    private var closing: [Writer] = []
    private var segments: [Segment] = []
    private var locked: [URL: Int] = [:]
    private var waiters: [(Writer, () -> Void)] = []
    private var rotateRequested = false
    private var lastVideoPTS: CMTime = .invalid
    var keepSeconds: Double = 300
    /// Raised by `reset()`: writers finishing from before it are dropped.
    private var generation = 0
    var droppedFrames = 0
    private(set) var lastError: String?

    init(queue: DispatchQueue, dir: URL) {
        self.queue = queue
        self.dir = dir
    }

    var bufferedSeconds: Double { segments.reduce(0) { $0 + $1.duration } }
    var bufferedBytes: Int64 { segments.reduce(0) { $0 + $1.bytes } }
    var isWriting: Bool { current != nil }

    /// Starts over with a new format (old segments cannot be joined with new ones).
    func configure(_ f: Format) {
        if f != format {
            reset()
            format = f
        }
    }

    /// Drops everything (files included).
    func reset() {
        // A file whose writer is still finishing must not come back into the list after this (the folder is gone).
        generation += 1
        current?.writer.cancelWriting()
        current = nil
        for w in closing { w.writer.cancelWriting() }
        closing.removeAll()
        for (w, done) in waiters { _ = w; done() }
        waiters.removeAll()
        segments.removeAll()
        locked.removeAll()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Ends the current file (the next frame starts a new one), e.g. before a pause: nothing half-written stays open.
    func closeCurrent() {
        if let w = current {
            current = nil
            startClosing(w, at: endTimeNow())
        }
        // No more samples will come: finish everything now.
        let all = closing
        closing.removeAll()
        all.forEach(finish)
    }

    // MARK: Input

    func appendVideo(_ pb: CVPixelBuffer, pts: CMTime) {
        guard let format else { return }
        // Frames come from the picture stream, the repeater and the censor's overlay: never one out of order (the
        // writer would fail on a time that does not move forward).
        if lastVideoPTS.isValid && pts <= lastVideoPTS { return }
        checkClosing(now: pts)
        if let w = current, rotateRequested || (pts - w.start).seconds >= ReplayVideo.segmentSeconds {
            rotateRequested = false
            current = nil
            startClosing(w, at: pts)
        }
        if current == nil {
            let url = dir.appendingPathComponent(String(format: "seg-%.3f.mp4", pts.seconds))
            do {
                current = try Writer(url: url, format: format, systemAudio: systemAudio, mic: mic, start: pts)
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
        guard let w = current else { return }
        lastVideoPTS = pts
        if w.writer.status == .failed {
            lastError = w.writer.error?.localizedDescription ?? String(localized: "Encoder error")
            current = nil
            return
        }
        if w.video.isReadyForMoreMediaData {
            if !w.adaptor.append(pb, withPresentationTime: pts) { droppedFrames += 1 }
        } else {
            droppedFrames += 1
        }
    }

    func appendSystem(_ sb: CMSampleBuffer) { appendAudio(sb, mic: false) }
    func appendMic(_ sb: CMSampleBuffer) { appendAudio(sb, mic: true) }

    private func appendAudio(_ sb: CMSampleBuffer, mic: Bool) {
        let pts = sb.presentationTimeStamp
        // A closing file takes what still belongs before its end; everything later goes to the current one.
        for w in closing where w.accepts(pts) {
            let input = mic ? w.mic : w.system
            if let input, input.isReadyForMoreMediaData, input.append(sb) {
                if mic { w.wroteMic = true } else { w.wroteSystem = true }
            }
            return
        }
        for w in closing where pts >= (w.end ?? .positiveInfinity) {
            if mic { w.micDone = true } else { w.sysDone = true }
        }
        guard let w = current, pts >= w.start else { return }
        let input = mic ? w.mic : w.system
        if let input, input.isReadyForMoreMediaData, input.append(sb) {
            if mic { w.wroteMic = true } else { w.wroteSystem = true }
        }
        checkClosing(now: pts)
    }

    /// "Now" on the stream's clock: the host clock, unless the samples run on another one (self test).
    private func endTimeNow() -> CMTime {
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        guard lastVideoPTS.isValid else { return host }
        let minimum = lastVideoPTS + CMTime(value: 1, timescale: CMTimeScale(max(format?.fps ?? 30, 1)))
        if abs((host - lastVideoPTS).seconds) > 3 { return minimum }
        return max(host, minimum)
    }

    // MARK: Rotation

    private func startClosing(_ w: Writer, at end: CMTime) {
        w.end = end
        w.closingSince = Date()
        // Wait for the audio that belongs before `end` (it arrives a little after the picture).
        w.sysDone = w.system == nil || !w.wroteSystem
        w.micDone = w.mic == nil || !w.wroteMic
        closing.append(w)
        checkClosing(now: end)
    }

    private func checkClosing(now: CMTime) {
        guard !closing.isEmpty else { return }
        let ready = closing.filter { ($0.sysDone && $0.micDone) || Date().timeIntervalSince($0.closingSince ?? Date()) > 0.6 }
        guard !ready.isEmpty else { return }
        closing.removeAll { w in ready.contains { $0 === w } }
        for w in ready { finish(w) }
    }

    private func finish(_ w: Writer) {
        guard let end = w.end else { return }
        w.video.markAsFinished()
        w.system?.markAsFinished()
        w.mic?.markAsFinished()
        w.writer.endSession(atSourceTime: end)
        let gen = generation
        w.writer.finishWriting { [weak self] in
            guard let self else { return }
            self.queue.async {
                // Found 2026-12-20: with the direct sound the capture stops faster, the buffer was deleted before the
                // last file finished, and that file (deleted with the folder) still went into the list: every save in
                // the next minutes failed on it.
                if w.writer.status == .completed && gen == self.generation && FileManager.default.fileExists(atPath: w.url.path) {
                    let size = (try? w.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
                    self.segments.append(Segment(url: w.url, start: w.start.seconds, duration: (end - w.start).seconds, bytes: size,
                                                 hasSystem: w.wroteSystem, hasMic: w.wroteMic))
                    self.segments.sort { $0.start < $1.start }
                } else {
                    try? FileManager.default.removeItem(at: w.url)
                }
                self.prune()
                let fire = self.waiters.filter { $0.0 === w }
                self.waiters.removeAll { $0.0 === w }
                fire.forEach { $0.1() }
            }
        }
    }

    /// Deletes the oldest files beyond the wanted length (gaps from pauses do not count).
    func prune() {
        var total = 0.0
        var keep: [Segment] = []
        for s in segments.reversed() {
            if total < keepSeconds || locked[s.url] != nil {
                keep.append(s)
                total += s.duration
            } else {
                try? FileManager.default.removeItem(at: s.url)
            }
        }
        segments = keep.reversed()
    }

    // MARK: Saving

    /// Closes the current file and hands over the newest `seconds` of the buffer (files locked until `unlock`).
    func snapshot(seconds: Double, completion: @escaping ([Segment]) -> Void) {
        let deliver = { [weak self] in
            guard let self else { return }
            var picked: [Segment] = []
            var total = 0.0
            // A piece whose file is gone (deleted by hand, or by anything else) would make the whole save fail.
            self.segments.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
            for s in self.segments.reversed() {
                if total >= seconds - 0.05 { break }
                picked.append(s)
                total += s.duration
            }
            picked.reverse()
            for s in picked { self.locked[s.url, default: 0] += 1 }
            completion(picked)
        }
        if let w = current {
            current = nil
            waiters.append((w, deliver))
            startClosing(w, at: endTimeNow())
            // Finish even if no further sample arrives.
            queue.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.checkClosing(now: .invalid) }
        } else if let w = closing.last {
            waiters.append((w, deliver))
        } else {
            deliver()
        }
    }

    func unlock(_ segs: [Segment]) {
        for s in segs {
            if let n = locked[s.url] { locked[s.url] = n > 1 ? n - 1 : nil }
        }
        prune()
    }
}
