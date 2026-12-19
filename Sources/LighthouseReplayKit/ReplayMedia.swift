import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// MARK: - PCM helpers

public enum PCM {
    nonisolated(unsafe) private static var formats: [Int: CMAudioFormatDescription] = [:]
    private static let lock = NSLock()

    /// 48 kHz interleaved Float32 with `channels` channels.
    public static func format(channels: Int) -> CMAudioFormatDescription? {
        lock.lock(); defer { lock.unlock() }
        if let f = formats[channels] { return f }
        var asbd = AudioStreamBasicDescription(mSampleRate: Replay.sampleRate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1,
                                               mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
                                               mBitsPerChannel: 32, mReserved: 0)
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        formats[channels] = fd
        return fd
    }

    /// Interleaved 48 kHz Float32 samples → a ready sample buffer at `pts`.
    public static func sampleBuffer(_ ptr: UnsafePointer<Float>, frames: Int, channels: Int, pts: CMTime) -> CMSampleBuffer? {
        guard frames > 0, let fd = format(channels: channels) else { return nil }
        let bytes = frames * channels * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              CMBlockBufferReplaceDataBytes(with: ptr, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr
        else { return nil }
        var sb: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: fd,
                                                                   sampleCount: frames, presentationTimeStamp: pts,
                                                                   packetDescriptions: nil, sampleBufferOut: &sb) == noErr else { return nil }
        return sb
    }

    /// The bytes of a reader's interleaved Float32 output.
    public static func floats(_ sb: CMSampleBuffer) -> [Float] {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return [] }
        let len = CMBlockBufferGetDataLength(block)
        var out = [Float](repeating: 0, count: len / 4)
        out.withUnsafeMutableBytes { p in _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: len, destination: p.baseAddress!) }
        return out
    }

    public static func readerSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
         AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
         AVSampleRateKey: Replay.sampleRate, AVNumberOfChannelsKey: channels]
    }

    @inline(__always) public static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.9 else { return x }
        let y = 0.9 + 0.1 * tanh((a - 0.9) / 0.1)
        return x < 0 ? -y : y
    }
}

// MARK: - Edit description

/// How a stretch of the picture is shown.
public enum ReplayLook: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, black, blur, pixelate
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .none: return "Normal"
        case .black: return String(localized: "Darken")
        case .blur: return String(localized: "Blur")
        case .pixelate: return String(localized: "Pixelate")
        }
    }
    public var symbol: String {
        switch self {
        case .none: return "eye"
        case .black: return "moon.fill"
        case .blur: return "drop.halffull"
        case .pixelate: return "square.grid.3x3.fill"
        }
    }
}

/// One piece of a layer (the picture, the system sound or the microphone) between two split points, in source seconds.
public struct ReplaySegment: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    /// Sound: 1 = unchanged, 0 = muted, up to 4 (+12 dB).
    public var gain = 1.0
    /// Seconds of fading in at the start / out at the end (sound: from/to silence, picture: from/to black).
    public var fadeIn = 0.0
    public var fadeOut = 0.0
    /// Picture only.
    public var look: ReplayLook = .none
    /// Picture only: this stretch is cut out of the result (all layers).
    public var removed = false
    /// Picture only, for a removed part: its gap is closed on the editor's time line (the parts after it moved left).
    /// Only the time line looks different: a removed part is never in the result either way.
    public var collapsed = false
    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
    public var length: Double { end - start }
    /// Same settings (ignoring where it is).
    public func sameLook(as o: ReplaySegment) -> Bool {
        gain == o.gain && fadeIn == o.fadeIn && fadeOut == o.fadeOut && look == o.look && removed == o.removed && collapsed == o.collapsed
    }
    /// The envelope at `t` (gain × fades), sound or picture brightness.
    func level(at t: Double, gainOf: Bool) -> Double {
        var g = gainOf ? gain : 1
        if fadeIn > 0 { g *= min(1, max(0, (t - start) / fadeIn)) }
        if fadeOut > 0 { g *= min(1, max(0, (end - t) / fadeOut)) }
        return g
    }
}

/// Everything the editor changes, as layers of segments over the source time line.
public struct ReplayEdit: Codable, Hashable, Sendable {
    public static let video = 0, system = 1, mic = 2
    public var duration: Double
    public var lanes: [[ReplaySegment]]
    /// Whole-layer volume (sound layers) and mute switches.
    public var laneGain: [Double] = [1, 1, 1]
    public var laneMuted: [Bool] = [false, false, false]

    public init(duration: Double) {
        self.duration = max(0, duration)
        lanes = Array(repeating: [ReplaySegment(start: 0, end: max(0, duration))], count: 3)
    }

    public var isIdentity: Bool { self == ReplayEdit(duration: duration) }

    /// Index of the segment of `lane` that holds `t` (the last one for t ≥ duration).
    public func index(lane: Int, at t: Double) -> Int? {
        let segs = lanes[lane]
        guard !segs.isEmpty else { return nil }
        var lo = 0, hi = segs.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if segs[mid].start <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Removed picture parts that stay in the result as black, silent time: a gap that was not closed, between the
    /// first and the last kept part. A removed part before the first / after the last kept one is trimmed off, and a
    /// closed gap is left out.
    /// Picture part `i` is an open gap (no allocation: the pipeline asks for every sound sample).
    public func isBlankIndex(_ i: Int) -> Bool {
        let segs = lanes[Self.video]
        guard segs.indices.contains(i), segs[i].removed, !segs[i].collapsed,
              let f = segs.firstIndex(where: { !$0.removed }), let l = segs.lastIndex(where: { !$0.removed }) else { return false }
        return i > f && i < l
    }

    /// The parts of the source that end up in the result, in order (open gaps included: they come out black).
    public var keptRanges: [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for (i, s) in lanes[Self.video].enumerated() where (!s.removed || isBlankIndex(i)) && s.length > 0.005 {
            if let last = out.last, abs(last.upperBound - s.start) < 0.0005 {
                out[out.count - 1] = last.lowerBound...s.end
            } else {
                out.append(s.start...s.end)
            }
        }
        return out
    }

    public var resultDuration: Double { keptRanges.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    /// Start of the first kept stretch / end of the last one.
    public var trimStart: Double { lanes[Self.video].first(where: { !$0.removed })?.start ?? 0 }
    public var trimEnd: Double { lanes[Self.video].last(where: { !$0.removed })?.end ?? duration }

    /// Where each part sits on the editor's time line (closed gaps take no room).
    public var timeline: ReplayTimelineMap { ReplayTimelineMap(self) }

    public func isRemoved(at t: Double) -> Bool {
        guard let i = index(lane: Self.video, at: t) else { return false }
        return lanes[Self.video][i].removed
    }

    /// `t` lies in an open gap: black picture and silence in the preview and the saved file.
    public func isBlank(at t: Double) -> Bool {
        guard let i = index(lane: Self.video, at: t) else { return false }
        return isBlankIndex(i)
    }

    /// 0 inside an open gap, 1 elsewhere, with short ramps at its edges (no clicks).
    func blankLevel(at t: Double) -> Double {
        let segs = lanes[Self.video]
        guard let i = index(lane: Self.video, at: t) else { return 1 }
        if isBlankIndex(i) { return 0 }
        var g = 1.0
        if i > 0, isBlankIndex(i - 1) { g *= min(1, max(0, (t - segs[i].start) / Self.ramp)) }
        if i + 1 < segs.count, isBlankIndex(i + 1) { g *= min(1, max(0, (segs[i].end - t) / Self.ramp)) }
        return g
    }

    static let ramp = 0.012

    /// Gain of sound `lane` (1 system, 2 mic) at source time `t`: layer volume × segment volume × fades, with short
    /// ramps where two segments meet (no clicks).
    public func audioGain(lane: Int, at t: Double) -> Float {
        if laneMuted[lane] { return 0 }
        let segs = lanes[lane]
        guard let i = index(lane: lane, at: t) else { return Float(laneGain[lane]) }
        let s = segs[i]
        var g = s.level(at: t, gainOf: true)
        let r = Self.ramp
        if i > 0, t - s.start < r {
            let prev = segs[i - 1].level(at: s.start, gainOf: true)
            let w = 0.5 + max(0, t - s.start) / (2 * r)
            g = prev * (1 - w) + g * w
        }
        if i + 1 < segs.count, s.end - t < r {
            let next = segs[i + 1].level(at: s.end, gainOf: true)
            let w = 0.5 + max(0, s.end - t) / (2 * r)
            g = next * (1 - w) + g * w
        }
        return Float(g * laneGain[lane] * blankLevel(at: t))
    }

    public var hasVideoEffects: Bool {
        lanes[Self.video].contains { !$0.removed && ($0.look != .none || $0.fadeIn > 0 || $0.fadeOut > 0) } || lanes[Self.video].indices.contains { isBlankIndex($0) }
    }

    /// How the picture looks at `t`: the effect and how much of it is faded to black (0…1).
    public func look(at t: Double) -> (look: ReplayLook, dim: Double) {
        guard let i = index(lane: Self.video, at: t) else { return (.none, 0) }
        let s = lanes[Self.video][i]
        if isBlankIndex(i) { return (.black, 0) }
        return (s.look, 1 - s.level(at: t, gainOf: false))
    }
}

/// Source time ⇄ editor time line position. A closed gap (a removed picture part marked `collapsed`) takes no room:
/// everything after it sits that much further left.
public struct ReplayTimelineMap: Equatable, Sendable {
    /// Source ranges that take room, in order, with where each starts on the time line.
    public private(set) var parts: [(start: Double, end: Double, at: Double)] = []
    public private(set) var length: Double = 0

    public init(_ e: ReplayEdit) {
        var at = 0.0
        var cursor = 0.0
        for s in e.lanes[ReplayEdit.video] where s.removed && s.collapsed && s.length > 0 {
            if s.start > cursor { parts.append((cursor, s.start, at)); at += s.start - cursor }
            cursor = max(cursor, s.end)
        }
        if e.duration > cursor { parts.append((cursor, e.duration, at)); at += e.duration - cursor }
        length = at
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.length == b.length && a.parts.count == b.parts.count
            && zip(a.parts, b.parts).allSatisfy { $0.start == $1.start && $0.end == $1.end && $0.at == $1.at }
    }

    /// Position of source time `t` (inside a closed gap: where the gap was closed).
    public func position(_ t: Double) -> Double {
        for p in parts {
            if t < p.start { return p.at }
            if t <= p.end { return p.at + t - p.start }
        }
        return length
    }

    /// Source time at time line position `x` (a closed gap's point belongs to the part after it).
    public func time(_ x: Double) -> Double {
        guard let last = parts.last else { return 0 }
        for p in parts where x < p.at + (p.end - p.start) {
            return p.start + max(0, x - p.at)
        }
        return last.end
    }
}

/// Gains of the two audio lanes (0 system sound, 1 microphone) as a function of source time.
public struct ReplayGains: Sendable, Equatable {
    public var system = 1.0
    public var mic = 1.0
    /// The editor's layers (volume per segment, fades, and the picture effects for the pipeline).
    public var edit: ReplayEdit?
    public init(system: Double = 1, mic: Double = 1, edit: ReplayEdit? = nil) {
        self.system = system
        self.mic = mic
        self.edit = edit
    }
    public var isFlat: Bool { edit == nil }

    public func gain(lane: Int, at t: Double) -> Float {
        let base = Float(lane == 0 ? system : mic)
        guard let edit else { return base }
        return base * edit.audioGain(lane: lane + 1, at: t)
    }
}

/// One stretch of a source file placed after the previous one in the output.
public struct ReplayPiece: Sendable {
    public var url: URL
    /// Source range; nil: the whole file.
    public var range: CMTimeRange?
    /// Which audio tracks are which, when the file itself cannot tell (buffer segments: system stereo, mic mono).
    public var laneHint: LaneHint?
    public struct LaneHint: Sendable {
        public var system: Bool
        public var mic: Bool
        public init(system: Bool, mic: Bool) {
            self.system = system
            self.mic = mic
        }
    }
    public init(url: URL, range: CMTimeRange? = nil, laneHint: LaneHint? = nil) {
        self.url = url
        self.range = range
        self.laneHint = laneHint
    }
}

public struct ReplayOutput: Sendable {
    public enum Video: Sendable {
        /// Compressed frames are copied (pieces must start on key frames: buffer segments do).
        case passthrough
        case encode(codec: ReplayCodec, quality: ReplayQuality?, bitrate: Int?, maxHeight: Int?, maxFPS: Int?)
    }
    public var container: ReplayContainer = .mp4
    public var video: Video = .passthrough
    /// Also write the system sound and the microphone as separate (disabled) tracks, so the file can be edited again
    /// lane by lane. Players use the mixed track.
    public var keepLanes = true
    /// Short fades where two pieces meet (edits); not for buffer segments, which are continuous.
    public var fadeJoins = false
    /// Runs the microphone through Apple's voice isolation (AUSoundIsolation) while writing. Heavy (machine learning),
    /// so it is only done here, on what is kept, never live in the buffer.
    public var cleanMic = false
    public init(container: ReplayContainer = .mp4, video: Video = .passthrough, keepLanes: Bool = true, fadeJoins: Bool = false,
                cleanMic: Bool = false) {
        self.container = container
        self.video = video
        self.keepLanes = keepLanes
        self.fadeJoins = fadeJoins
        self.cleanMic = cleanMic
    }
}

public struct ReplayMediaError: LocalizedError {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// The tracks of a file by role.
public struct ReplayTracks: @unchecked Sendable {
    public var video: AVAssetTrack?
    public var system: AVAssetTrack?
    public var mic: AVAssetTrack?
    public var duration: Double

    public static func load(_ asset: AVAsset, hint: ReplayPiece.LaneHint? = nil) async throws -> ReplayTracks {
        let tracks = try await asset.load(.tracks)
        let duration = try await asset.load(.duration).seconds
        var video: AVAssetTrack?
        var audio: [(AVAssetTrack, Bool, Int)] = []
        for t in tracks {
            if t.mediaType == .video, video == nil { video = t }
            if t.mediaType == .audio {
                let enabled = try await t.load(.isEnabled)
                let fds = try await t.load(.formatDescriptions)
                var ch = 2
                if let fd = fds.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd) { ch = Int(asbd.pointee.mChannelsPerFrame) }
                audio.append((t, enabled, ch))
            }
        }
        var sys: AVAssetTrack?, mic: AVAssetTrack?
        let disabled = audio.filter { !$0.1 }
        if let hint {
            // Buffer segment: system sound (stereo) and microphone (mono) as written by the service.
            if hint.system { sys = audio.first(where: { $0.2 >= 2 })?.0 }
            if hint.mic { mic = audio.first(where: { $0.2 == 1 })?.0 }
        } else if !disabled.isEmpty {
            // Our own saved files: the mixed track plays, the lanes are kept disabled next to it.
            sys = disabled.first(where: { $0.2 >= 2 })?.0
            mic = disabled.first(where: { $0.2 == 1 })?.0
        } else {
            // Any other file: its first audio track is "the sound".
            sys = audio.first?.0
        }
        return ReplayTracks(video: video, system: sys, mic: mic, duration: duration.isFinite ? duration : 0)
    }
}

// MARK: - Pipeline

/// Reads pieces of one or more files one after another and writes a single file: video copied or re-encoded, the audio
/// lanes decoded, gained, mixed (and optionally kept as separate tracks). Runs synchronously on the calling thread.
public final class ReplayPipeline: @unchecked Sendable {
    private let pieces: [ReplayPiece]
    private let output: URL
    private let options: ReplayOutput
    private let gains: ReplayGains
    private let progress: (Double) -> Void
    private let isCancelled: () -> Bool

    private var writer: AVAssetWriter!
    private var videoIn: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var mixedIn: AVAssetWriterInput?
    private var laneIn: [AVAssetWriterInput?] = [nil, nil]
    private var lanes = [Lane(channels: 2), Lane(channels: 1)]
    private var flushed = 0
    private var hasLane = [false, false]
    private var lastVideoOut = -1.0
    private var fx: ReplayVideoFX.Renderer?
    private var totalOut = 0.0
    // Voice isolation of the mic lane (cleanMic): the lane is fed to it ahead of the mix; its output is late by
    // `cleanSkip` samples, which are dropped, and zeros at the very end push the last samples out.
    private var cleaner: VoiceIsolation?
    private var cleanSkip = 0
    private var cleanLatency = 0
    private var cleanFed = 0
    private var cleanDrained = false
    private var cleanReady: [Float] = []
    private var cleanHead = 0

    public init(pieces: [ReplayPiece], output: URL, options: ReplayOutput, gains: ReplayGains = ReplayGains(),
                progress: @escaping (Double) -> Void = { _ in }, isCancelled: @escaping () -> Bool = { false }) {
        self.pieces = pieces
        self.output = output
        self.options = options
        self.gains = gains
        self.progress = progress
        self.isCancelled = isCancelled
    }

    /// Lane sample accumulator (global output sample index → interleaved samples).
    private final class Lane {
        let channels: Int
        var base = 0
        var data: [Float] = []
        init(channels: Int) { self.channels = channels }
        func write(at index: Int, _ src: UnsafePointer<Float>, frames: Int, gain: (Int) -> Float) {
            var skip = 0
            if index < base { skip = base - index }
            guard skip < frames else { return }
            let start = (index + skip - base) * channels
            let need = start + (frames - skip) * channels
            if data.count < need { data.append(contentsOf: repeatElement(0, count: need - data.count)) }
            data.withUnsafeMutableBufferPointer { d in
                for f in skip..<frames {
                    let g = gain(f)
                    let o = start + (f - skip) * channels
                    for c in 0..<channels { d[o + c] += src[f * channels + c] * g }
                }
            }
        }
        /// Takes `frames` frames from the front (zeros where nothing was written).
        func take(_ frames: Int) -> [Float] {
            let n = frames * channels
            var out: [Float]
            if data.count >= n {
                out = Array(data[0..<n])
                data.removeFirst(n)
            } else {
                out = data + [Float](repeating: 0, count: n - data.count)
                data.removeAll(keepingCapacity: true)
            }
            base += frames
            return out
        }
    }

    public func run() async throws {
        // Load every piece first: roles of the tracks, durations, the video format.
        var loaded: [(AVURLAsset, ReplayTracks, Double, Double)] = []   // asset, tracks, source start, duration
        for p in pieces {
            let asset = AVURLAsset(url: p.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let tracks = try await ReplayTracks.load(asset, hint: p.laneHint)
            let start = p.range?.start.seconds ?? 0
            var dur = p.range?.duration.seconds ?? tracks.duration
            if start + dur > tracks.duration + 0.05 { dur = max(0, tracks.duration - start) }
            guard dur > 0.01 else { continue }
            if tracks.system != nil { hasLane[0] = true }
            if tracks.mic != nil { hasLane[1] = true }
            loaded.append((asset, tracks, start, dur))
        }
        guard let first = loaded.first(where: { $0.1.video != nil }), let vtrack = first.1.video else {
            throw ReplayMediaError(String(localized: "No picture found in the clip."))
        }
        totalOut = loaded.reduce(0) { $0 + $1.3 }
        if options.cleanMic, hasLane[1], let fmt = AVAudioFormat(standardFormatWithSampleRate: Replay.sampleRate, channels: 1),
           let iso = VoiceIsolation(format: fmt, wet: 100) {
            cleaner = iso
            cleanLatency = Int((iso.latency * Replay.sampleRate).rounded())
            cleanSkip = cleanLatency
        }
        let fds = try await vtrack.load(.formatDescriptions)
        let natural = try await vtrack.load(.naturalSize)

        try? FileManager.default.removeItem(at: output)
        writer = try AVAssetWriter(outputURL: output, fileType: options.container.fileType)
        writer.shouldOptimizeForNetworkUse = true

        switch options.video {
        case .passthrough:
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: fds.first)
            input.expectsMediaDataInRealTime = false
            videoIn = input
        case .encode(let codec, let quality, let bitrate, let maxHeight, let maxFPS):
            let size = ReplayVideo.fit(width: Int(natural.width), height: Int(natural.height), maxHeight: maxHeight)
            let srcRate = Double(try await vtrack.load(.nominalFrameRate))
            let fps = min(Double(maxFPS ?? 240), srcRate > 1 ? srcRate : 60)
            let br = bitrate ?? ReplayVideo.bitrate(width: size.width, height: size.height, fps: Int(fps.rounded()),
                                                    quality: quality ?? .high, codec: codec)
            let settings = ReplayVideo.compression(codec: codec, width: size.width, height: size.height, bitrate: br,
                                                   fps: Int(fps.rounded()), realtime: false)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            videoIn = input
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        }
        if let v = videoIn {
            guard writer.canAdd(v) else { throw ReplayMediaError(String(localized: "The picture track can't be written.")) }
            writer.add(v)
        }
        if hasLane[0] || hasLane[1] {
            let mixed = AVAssetWriterInput(mediaType: .audio, outputSettings: ReplayVideo.aac(channels: 2, bitrate: 192_000))
            mixed.expectsMediaDataInRealTime = false
            writer.add(mixed)
            mixedIn = mixed
            var group = [mixed]
            if options.keepLanes {
                for lane in 0..<2 where hasLane[lane] {
                    let i = AVAssetWriterInput(mediaType: .audio, outputSettings: ReplayVideo.aac(channels: lane == 0 ? 2 : 1,
                                                                                              bitrate: lane == 0 ? 160_000 : 128_000))
                    i.expectsMediaDataInRealTime = false
                    i.marksOutputTrackAsEnabled = false
                    writer.add(i)
                    laneIn[lane] = i
                    group.append(i)
                }
            }
            if group.count > 1 {
                let g = AVAssetWriterInputGroup(inputs: group, defaultInput: mixed)
                if writer.canAdd(g) { writer.add(g) }
            }
        }
        guard writer.startWriting() else { throw writer.error ?? ReplayMediaError(String(localized: "The file can't be written.")) }
        writer.startSession(atSourceTime: .zero)

        do {
            try pump(loaded)
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        writer.endSession(atSourceTime: CMTime(seconds: totalOut, preferredTimescale: 90_000))
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw writer.error ?? ReplayMediaError(String(localized: "The file could not be completed."))
        }
        progress(1)
    }

    @inline(__always) private func index(_ seconds: Double) -> Int { Int((seconds * Replay.sampleRate).rounded()) }

    private struct Loaded {
        var asset: AVURLAsset
        var tracks: ReplayTracks
        var sourceStart: Double
        var duration: Double
        var outStart: Double
    }

    private static func range(_ p: Loaded) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: p.sourceStart, preferredTimescale: 90_000), duration: CMTime(seconds: p.duration, preferredTimescale: 90_000))
    }

    private static func next(_ o: AVAssetReaderTrackOutput?) -> CMSampleBuffer? {
        guard let o else { return nil }
        while let sb = o.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sb) > 0 { return sb }
        }
        return nil
    }

    /// Video samples of all pieces in order, each piece with its own reader.
    private final class VideoCursor {
        let pieces: [Loaded]
        let decode: Bool
        var index = -1
        var reader: AVAssetReader?
        var output: AVAssetReaderTrackOutput?
        init(_ pieces: [Loaded], decode: Bool) {
            self.pieces = pieces
            self.decode = decode
        }
        /// Next sample and its output time; nil at the very end.
        func next() throws -> (CMSampleBuffer, Double)? {
            while true {
                if let o = output, let sb = ReplayPipeline.next(o) {
                    let p = pieces[index]
                    return (sb, p.outStart + sb.presentationTimeStamp.seconds - p.sourceStart)
                }
                if let r = reader, r.status == .failed { throw r.error ?? ReplayMediaError(String(localized: "The clip could not be read.")) }
                reader?.cancelReading()
                reader = nil
                output = nil
                index += 1
                guard index < pieces.count else { return nil }
                let p = pieces[index]
                guard let v = p.tracks.video else { continue }
                let r = try AVAssetReader(asset: p.asset)
                r.timeRange = ReplayPipeline.range(p)
                let settings: [String: Any]? = decode ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] : nil
                let o = AVAssetReaderTrackOutput(track: v, outputSettings: settings)
                o.alwaysCopiesSampleData = false
                guard r.canAdd(o) else { continue }
                r.add(o)
                guard r.startReading() else { throw r.error ?? ReplayMediaError(String(localized: "The clip could not be read.")) }
                reader = r
                output = o
            }
        }
    }

    /// Reads, gains and mixes the audio lanes of all pieces in order (independent of the picture: the writer wants
    /// the sound a little ahead of it, also across piece boundaries).
    private final class AudioCursor {
        let pieces: [Loaded]
        var index = -1
        var reader: AVAssetReader?
        var outputs: [AVAssetReaderTrackOutput?] = [nil, nil]
        var lookahead: [CMSampleBuffer?] = [nil, nil]
        init(_ pieces: [Loaded]) { self.pieces = pieces }
        var piece: Loaded? { index >= 0 && index < pieces.count ? pieces[index] : nil }

        func open() throws -> Bool {
            reader?.cancelReading()
            reader = nil
            outputs = [nil, nil]
            lookahead = [nil, nil]
            index += 1
            guard index < pieces.count else { return false }
            let p = pieces[index]
            let tracks = [p.tracks.system, p.tracks.mic]
            guard tracks.contains(where: { $0 != nil }) else { return true }
            let r = try AVAssetReader(asset: p.asset)
            r.timeRange = ReplayPipeline.range(p)
            for (lane, t) in tracks.enumerated() {
                guard let t else { continue }
                let o = AVAssetReaderTrackOutput(track: t, outputSettings: PCM.readerSettings(channels: lane == 0 ? 2 : 1))
                o.alwaysCopiesSampleData = false
                if r.canAdd(o) { r.add(o); outputs[lane] = o }
            }
            guard r.startReading() else { throw r.error ?? ReplayMediaError(String(localized: "The clip could not be read.")) }
            reader = r
            for l in 0..<2 { lookahead[l] = ReplayPipeline.next(outputs[l]) }
            return true
        }
    }

    private func pump(_ loaded: [(AVURLAsset, ReplayTracks, Double, Double)]) throws {
        var pieces: [Loaded] = []
        var cursor = 0.0
        for (a, t, s, d) in loaded {
            pieces.append(Loaded(asset: a, tracks: t, sourceStart: s, duration: d, outStart: cursor))
            cursor += d
        }
        let video = VideoCursor(pieces, decode: adaptor != nil)
        let audio = AudioCursor(pieces)
        var videoDone = videoIn == nil
        var audioDone = mixedIn == nil
        var pendingVideo: (CMSampleBuffer, Double)?
        if !videoDone { pendingVideo = try video.next(); if pendingVideo == nil { videoDone = true; videoIn?.markAsFinished() } }
        if !audioDone { _ = try audio.open() }
        var idle = 0
        while !videoDone || !audioDone {
            if isCancelled() { throw CancellationError() }
            var did = false
            // Picture
            if !videoDone, let input = videoIn, input.isReadyForMoreMediaData, let (sb, t) = pendingVideo {
                try appendVideo(sb, outT: t)
                did = true
                pendingVideo = try video.next()
                if pendingVideo == nil {
                    videoDone = true
                    input.markAsFinished()
                }
            }
            // Sound: read lanes up to what the writer takes, then the next piece.
            if !audioDone, let p = audio.piece {
                var lane = -1
                var best = Double.infinity
                for l in 0..<2 { if let a = audio.lookahead[l], a.presentationTimeStamp.seconds < best { best = a.presentationTimeStamp.seconds; lane = l } }
                let endIdx = index(p.outStart + p.duration)
                if lane >= 0, let a = audio.lookahead[lane] {
                    // Keep at most ~2 s decoded ahead of what has been written.
                    if index(p.outStart + best - p.sourceStart) - flushed < Int(Replay.sampleRate * 2) {
                        appendAudio(a, lane: lane, sourceStart: p.sourceStart, duration: p.duration, outStart: p.outStart)
                        audio.lookahead[lane] = Self.next(audio.outputs[lane])
                        did = true
                    }
                }
                var limit = endIdx
                for l in 0..<2 where audio.outputs[l] != nil {
                    if let a = audio.lookahead[l] { limit = min(limit, index(p.outStart + a.presentationTimeStamp.seconds - p.sourceStart)) }
                }
                if try flush(upTo: limit, blocking: false) { did = true }
                if audio.lookahead.allSatisfy({ $0 == nil }) && flushed >= endIdx {
                    if let r = audio.reader, r.status == .failed { throw r.error ?? ReplayMediaError(String(localized: "The clip could not be read.")) }
                    if try !audio.open() {
                        audioDone = true
                        mixedIn?.markAsFinished()
                        laneIn.forEach { $0?.markAsFinished() }
                    }
                    did = true
                }
            }
            if did {
                idle = 0
                let t = min(videoDone ? .infinity : lastVideoOut, audioDone ? .infinity : Double(flushed) / Replay.sampleRate)
                if t.isFinite { progress(min(0.999, t / max(totalOut, 0.001))) }
            } else {
                if writer.status == .failed { throw writer.error ?? ReplayMediaError(String(localized: "The file could not be written.")) }
                usleep(1000)
                idle += 1
                if idle > 30_000 { throw ReplayMediaError(String(localized: "The encoder isn't responding.")) }
            }
        }
    }

    private func waitReady(_ input: AVAssetWriterInput) throws {
        var spins = 0
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? ReplayMediaError(String(localized: "The file could not be written.")) }
            if isCancelled() { throw CancellationError() }
            usleep(1000)
            spins += 1
            if spins > 30_000 { throw ReplayMediaError(String(localized: "The encoder isn't responding.")) }
        }
    }

    private func appendVideo(_ sb: CMSampleBuffer, outT: Double) throws {
        guard let input = videoIn, outT >= -0.001, outT < totalOut + 0.001 else { return }
        let sourceT = sb.presentationTimeStamp.seconds
        if case .encode(_, _, _, _, let maxFPS) = options.video, let maxFPS, lastVideoOut >= 0,
           outT - lastVideoOut < 1 / Double(maxFPS) - 0.002 { return }
        let pts = CMTime(seconds: max(0, outT), preferredTimescale: 90_000)
        guard pts.seconds > lastVideoOut else { return }
        try waitReady(input)
        if let adaptor {
            guard var pb = CMSampleBufferGetImageBuffer(sb) else { return }
            if let edit = gains.edit, edit.hasVideoEffects {
                let (look, dim) = edit.look(at: sourceT)
                if look != .none || dim > 0.001 {
                    if fx == nil { fx = ReplayVideoFX.Renderer() }
                    if let out = fx?.render(pb, look: look, dim: dim) { pb = out }
                }
            }
            if !adaptor.append(pb, withPresentationTime: pts) { throw writer.error ?? ReplayMediaError(String(localized: "The picture could not be encoded.")) }
        } else {
            var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sb), presentationTimeStamp: pts,
                                            decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(sb).isValid ? pts : .invalid)
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: 1,
                                                  sampleTimingArray: &timing, sampleBufferOut: &copy)
            guard let copy else { return }
            if !input.append(copy) { throw writer.error ?? ReplayMediaError(String(localized: "The picture could not be copied.")) }
        }
        lastVideoOut = pts.seconds
    }

    private func appendAudio(_ sb: CMSampleBuffer, lane: Int, sourceStart: Double, duration: Double, outStart: Double) {
        let ch = lane == 0 ? 2 : 1
        let samples = PCM.floats(sb)
        let frames = samples.count / ch
        guard frames > 0 else { return }
        let pts = sb.presentationTimeStamp.seconds
        let sourceEnd = sourceStart + duration
        let rate = Replay.sampleRate
        // Only the part inside the piece.
        let firstFrame = max(0, Int(((sourceStart - pts) * rate).rounded(.up)))
        let lastFrame = min(frames, Int(((sourceEnd - pts) * rate).rounded(.down)))
        guard lastFrame > firstFrame else { return }
        let flat = gains.isFlat
        let constant = gains.gain(lane: lane, at: pts)
        let fade = options.fadeJoins
        let fadeLen = 0.004
        samples.withUnsafeBufferPointer { p in
            let base = p.baseAddress! + firstFrame * ch
            let outIdx = index(outStart + (pts - sourceStart)) + firstFrame
            lanes[lane].write(at: outIdx, base, frames: lastFrame - firstFrame) { f in
                let t = pts + Double(f + firstFrame) / rate
                var g = flat ? constant : self.gains.gain(lane: lane, at: t)
                if fade {
                    let fromStart = t - sourceStart, toEnd = sourceEnd - t
                    if fromStart < fadeLen { g *= Float(max(0, fromStart / fadeLen)) }
                    if toEnd < fadeLen { g *= Float(max(0, toEnd / fadeLen)) }
                }
                return g
            }
        }
    }

    private func addCleaned(_ out: [Float]) {
        var from = 0
        if cleanSkip > 0 {
            from = min(cleanSkip, out.count)
            cleanSkip -= from
        }
        if from < out.count { cleanReady.append(contentsOf: out[from...]) }
    }

    /// Emits all audio before global sample index `end`: the mix and, when kept, each lane. Not blocking: stops when
    /// the writer wants other data first (returns whether anything was written).
    @discardableResult
    private func flush(upTo end: Int, blocking: Bool = true) throws -> Bool {
        guard let mixedIn, end > flushed else { return false }
        if let cleaner {
            if end > cleanFed {
                let raw = lanes[1].take(end - cleanFed)
                cleanFed = end
                addCleaned(cleaner.process(raw))
            }
            if !cleanDrained && end >= index(totalOut) {
                cleanDrained = true
                addCleaned(cleaner.process([Float](repeating: 0, count: cleanLatency)))
            }
        }
        let chunk = 8192
        var wrote = false
        while flushed < end {
            if !blocking && (!mixedIn.isReadyForMoreMediaData || laneIn.contains(where: { $0.map { !$0.isReadyForMoreMediaData } ?? false })) {
                return wrote
            }
            var n = min(chunk, end - flushed)
            if cleaner != nil { n = min(n, cleanReady.count - cleanHead) }
            guard n > 0 else { return wrote }
            let pts = CMTime(value: CMTimeValue(flushed), timescale: CMTimeScale(Replay.sampleRate))
            let sys = lanes[0].take(n)
            let mic: [Float]
            if cleaner != nil {
                mic = Array(cleanReady[cleanHead..<(cleanHead + n)])
                cleanHead += n
                if cleanHead > 1 << 18 {
                    cleanReady.removeFirst(cleanHead)
                    cleanHead = 0
                }
            } else {
                mic = lanes[1].take(n)
            }
            var mixed = [Float](repeating: 0, count: n * 2)
            for i in 0..<n {
                let m = mic[i]
                mixed[2 * i] = PCM.softClip(sys[2 * i] + m)
                mixed[2 * i + 1] = PCM.softClip(sys[2 * i + 1] + m)
            }
            try waitReady(mixedIn)
            try mixed.withUnsafeBufferPointer { p in
                if let sb = PCM.sampleBuffer(p.baseAddress!, frames: n, channels: 2, pts: pts), !mixedIn.append(sb) {
                    throw writer.error ?? ReplayMediaError(String(localized: "The sound could not be encoded."))
                }
            }
            for (lane, data) in [(0, sys), (1, mic)] {
                guard let input = laneIn[lane] else { continue }
                let clipped = data.map(PCM.softClip)
                try waitReady(input)
                try clipped.withUnsafeBufferPointer { p in
                    if let sb = PCM.sampleBuffer(p.baseAddress!, frames: n, channels: lane == 0 ? 2 : 1, pts: pts), !input.append(sb) {
                        throw writer.error ?? ReplayMediaError(String(localized: "The sound track could not be encoded."))
                    }
                }
            }
            flushed += n
            wrote = true
        }
        return wrote
    }
}
