import Foundation
import AVFoundation
import AppKit
import Observation

/// A selected stretch of one layer (0 picture, 1 system sound, 2 microphone), in source seconds.
public struct ReplaySelection: Hashable, Sendable {
    public var lane: Int
    public var start: Double
    public var end: Double
    public init(lane: Int, start: Double, end: Double) {
        self.lane = lane
        self.start = min(start, end)
        self.end = max(start, end)
    }
    public var length: Double { end - start }
}

/// Editor state for one clip. All times are source times (seconds). The edit is three layers of segments (picture,
/// system sound, microphone); the result is the picture's kept segments, with each layer's settings applied.
@MainActor
@Observable
public final class ReplayEditorModel {
    public let url: URL
    public var loaded = false
    public var loadError: String?
    public var duration: Double = 0
    public var hasSystem = false
    public var hasMic = false
    public var videoSize = CGSize(width: 1920, height: 1080)
    public var sourceFPS: Double = 60
    public var sourceBitrate: Double = 0

    // Edits
    public private(set) var edit = ReplayEdit(duration: 0)
    public var selection: [ReplaySelection] = []
    /// The sound layers are shown under the picture as their own rows (system sound, microphone). Off (the default):
    /// one row, the video with its sound; what is done to the picture is done to its sound too.
    public var audioSplit = false

    // Playback
    public var currentTime: Double = 0
    public var isPlaying = false
    @ObservationIgnored public let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var asset: AVURLAsset?
    @ObservationIgnored private var tracks: ReplayTracks?
    @ObservationIgnored private let box = ReplayEditBox()
    @ObservationIgnored private var videoComposition: AVVideoComposition?

    // Overview
    public var thumbnails: [CGImage] = []
    public var waveSystem: [Float] = []
    public var waveMic: [Float] = []

    // History
    @ObservationIgnored private var undoStack: [ReplayEdit] = []
    @ObservationIgnored private var redoStack: [ReplayEdit] = []
    public var canUndo = false
    public var canRedo = false

    // Export
    public var exporting = false
    public var exportProgress = 0.0
    public var exportError: String?
    public var exportedURL: URL?
    @ObservationIgnored private var cancelFlag = CancelFlag()
    /// Called after the original was replaced: the window reopens the new file.
    @ObservationIgnored public var onReplacedOriginal: ((URL) -> Void)?

    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    public init(url: URL) {
        self.url = url
    }

    public var name: String { url.deletingPathExtension().lastPathComponent }

    /// Layers present in this file, top to bottom.
    public var lanesPresent: [Int] {
        var l = [ReplayEdit.video]
        if hasSystem { l.append(ReplayEdit.system) }
        if hasMic { l.append(ReplayEdit.mic) }
        return l
    }

    /// Rows on the time line: just the video until the sound is split off.
    public var lanesShown: [Int] { audioSplit ? lanesPresent : [ReplayEdit.video] }

    public var hasAudio: Bool { hasSystem || hasMic }

    /// Shows the sound layers as their own rows, or folds them back into the video row.
    public func toggleAudioSplit() {
        audioSplit.toggle()
        if !audioSplit { selection.removeAll { $0.lane != ReplayEdit.video } }
    }

    /// Sound stretches a change applies to: the selected sound parts, or (sound not split off) the sound under the
    /// selected picture parts.
    public var audioSelections: [ReplaySelection] {
        if audioSplit { return selection.filter { $0.lane != ReplayEdit.video } }
        let lanes = lanesPresent.filter { $0 != ReplayEdit.video }
        return selection.filter { $0.lane == ReplayEdit.video }.flatMap { s in lanes.map { ReplaySelection(lane: $0, start: s.start, end: s.end) } }
    }

    public static func laneName(_ lane: Int) -> String {
        switch lane {
        case ReplayEdit.video: return "Görüntü"
        case ReplayEdit.system: return "Sistem sesi"
        default: return "Mikrofon"
        }
    }

    // MARK: Loading

    /// The clip is still being written (opened from the notice right after the shortcut): waiting for the file.
    public var preparing = false

    public func load() async {
        // Saving writes a hidden file and renames it when complete, so the clip's name appears only when it is whole.
        if !FileManager.default.fileExists(atPath: url.path) {
            preparing = true
            let start = Date()
            while !FileManager.default.fileExists(atPath: url.path) {
                if Date().timeIntervalSince(start) > 1800 {
                    preparing = false
                    loadError = "Kayıt hazırlanamadı ya da silindi."
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            preparing = false
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        self.asset = asset
        do {
            let t = try await ReplayTracks.load(asset)
            tracks = t
            guard let v = t.video else { loadError = "Bu dosyada görüntü yok."; return }
            duration = t.duration
            edit = ReplayEdit(duration: duration)
            box.set(edit)
            hasSystem = t.system != nil
            hasMic = t.mic != nil
            let size = try await v.load(.naturalSize)
            videoSize = size
            let fps = Double(try await v.load(.nominalFrameRate))
            sourceFPS = fps > 1 ? fps : 60
            sourceBitrate = Double(try await v.load(.estimatedDataRate))
            try await buildPreview(asset: asset, tracks: t)
            loaded = true
        } catch {
            loadError = "Kayıt açılamadı: \(error.localizedDescription)"
            return
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        Task { await loadThumbnails() }
        Task { await loadWaveforms() }
    }

    /// Plays the whole source with the layers as separate tracks; taps and a Core Image composition apply the current
    /// edit live (volume, mutes, fades, picture effects), so every change is seen and heard at once.
    private func buildPreview(asset: AVURLAsset, tracks: ReplayTracks) async throws {
        let comp = AVMutableComposition()
        let full = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
        if let v = tracks.video, let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let r = try await v.load(.timeRange)
            try ct.insertTimeRange(CMTimeRangeGetIntersection(full, otherRange: r), of: v, at: r.start)
            ct.preferredTransform = try await v.load(.preferredTransform)
        }
        var params: [AVMutableAudioMixInputParameters] = []
        for (i, track) in [tracks.system, tracks.mic].enumerated() {
            guard let track, let ct = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let r = try await track.load(.timeRange)
            try ct.insertTimeRange(CMTimeRangeGetIntersection(full, otherRange: r), of: track, at: r.start)
            ct.isEnabled = true
            let p = AVMutableAudioMixInputParameters(track: ct)
            p.audioTapProcessor = ReplayPreviewTap.make(box: box, lane: i + 1)
            params.append(p)
        }
        let item = AVPlayerItem(asset: comp)
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        item.audioMix = mix
        videoComposition = await ReplayPreviewVideo.make(asset: comp, box: box)
        item.videoComposition = videoComposition
        player.replaceCurrentItem(with: item)
    }

    private func loadThumbnails() async {
        guard let asset, duration > 0 else { return }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 135)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let count = min(60, max(12, Int(duration / 2)))
        var images: [CGImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
            if let img = try? await gen.image(at: t).image { images.append(img) }
            // Show the first ones early (the window is already open).
            if i == 7 || i == count - 1 { thumbnails = images }
        }
        thumbnails = images
    }

    private func loadWaveforms() async {
        guard let asset, let tracks else { return }
        let dur = duration
        let laneTracks = [tracks.system, tracks.mic]
        for lane in 0..<2 {
            guard let track = laneTracks[lane] else { continue }
            let peaks = await Task.detached(priority: .utility) { Self.peaks(asset: asset, track: track, duration: dur, buckets: 2400) }.value
            if lane == 0 { waveSystem = peaks } else { waveMic = peaks }
        }
    }

    /// Loudest sample per bucket (0…1). The reader resamples to 8 kHz: AVAssetReader refuses anything below 8 kHz
    /// with an exception (4 kHz crashed the editor in 1.1.0).
    nonisolated public static func peaks(asset: AVAsset, track: AVAssetTrack, duration: Double, buckets: Int) -> [Float] {
        guard duration > 0, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 8000.0
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        ])
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { return [] }
        var result = [Float](repeating: 0, count: buckets)
        let perBucket = max(1.0, duration * rate / Double(buckets))
        while let sb = out.copyNextSampleBuffer() {
            let start = sb.presentationTimeStamp.seconds * rate
            let s = PCM.floats(sb)
            for (i, v) in s.enumerated() {
                let b = Int((start + Double(i)) / perBucket)
                if b >= 0 && b < buckets { result[b] = max(result[b], abs(v)) }
            }
        }
        let top = max(result.max() ?? 1, 0.05)
        return result.map { min(1, $0 / top) }
    }

    public func teardown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.replaceCurrentItem(with: nil)
        cancelFlag.set()
    }

    // MARK: Playback

    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        if isPlaying {
            let kept = edit.keptRanges
            if let last = kept.last, t >= last.upperBound - 0.01 {
                player.pause()
                isPlaying = false
                seek(last.upperBound)
                return
            }
            // Inside a part cut out of the result: jump to the next kept part.
            if !kept.contains(where: { t >= $0.lowerBound - 0.02 && t < $0.upperBound }) {
                if let next = kept.first(where: { $0.lowerBound > t }) {
                    seek(next.lowerBound)
                    return
                }
            }
        }
        if abs(currentTime - t) > 0.0001 { currentTime = t }
        if isPlaying && player.rate == 0 && player.timeControlStatus == .paused { isPlaying = false }
    }

    public func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            let kept = edit.keptRanges
            if let first = kept.first, let last = kept.last {
                if currentTime >= last.upperBound - 0.05 || currentTime < first.lowerBound { seek(first.lowerBound) }
            }
            player.play()
            isPlaying = true
        }
    }

    public func seek(_ t: Double) {
        let c = min(max(0, t), duration)
        currentTime = c
        player.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    public func step(frames: Int) {
        if isPlaying { togglePlay() }
        seek(currentTime + Double(frames) / max(sourceFPS, 1))
    }

    public func skip(_ seconds: Double) {
        seek(currentTime + seconds)
    }

    // MARK: Result

    public var keptRanges: [ClosedRange<Double>] { edit.keptRanges }
    public var resultDuration: Double { edit.resultDuration }
    public var isEdited: Bool { !edit.isIdentity }

    // MARK: History

    /// Puts the edit in place, hands it to the live preview and redraws a paused picture.
    private func commit(_ e: ReplayEdit) {
        let lookChanged = e.lanes[ReplayEdit.video] != edit.lanes[ReplayEdit.video]
        edit = e
        box.set(e)
        if lookChanged && !isPlaying, let item = player.currentItem, let vc = videoComposition {
            // A paused player keeps the old frame: give it the composition again so it draws the frame anew.
            item.videoComposition = (vc.mutableCopy() as? AVVideoComposition) ?? vc
            item.seek(to: CMTime(seconds: currentTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }
    }

    /// Records the state before a change (for undo).
    public func checkpoint() {
        if undoStack.last != edit { undoStack.append(edit) }
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndo = !undoStack.isEmpty
        canRedo = false
    }

    public func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(edit)
        commit(s)
        selection = []
        canUndo = !undoStack.isEmpty
        canRedo = true
    }

    public func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(edit)
        commit(s)
        selection = []
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    // MARK: Selection

    /// Selects the segment of `lane` under `t` (shift: adds it, or takes it out again).
    public func selectSegment(lane: Int, at t: Double, additive: Bool) {
        guard let i = edit.index(lane: lane, at: t) else { return }
        let s = edit.lanes[lane][i]
        let sel = ReplaySelection(lane: lane, start: s.start, end: s.end)
        if additive {
            if let k = selection.firstIndex(of: sel) { selection.remove(at: k) } else { selection.append(sel) }
        } else {
            selection = [sel]
        }
    }

    /// A dragged range on a layer (shift: added to the selection, e.g. the same span on another layer).
    public func selectRange(lane: Int, from a: Double, to b: Double, additive: Bool) {
        let sel = ReplaySelection(lane: lane, start: max(0, min(a, b)), end: min(duration, max(a, b)))
        if additive {
            selection.removeAll { $0.lane == lane && $0.start < sel.end && $0.end > sel.start }
            selection.append(sel)
        } else {
            selection = [sel]
        }
    }

    public func selectAll(lane: Int? = nil) {
        selection = (lane.map { [$0] } ?? lanesShown).map { ReplaySelection(lane: $0, start: 0, end: duration) }
    }

    public func clearSelection() { selection = [] }

    public var selectedLanes: Set<Int> { Set(selection.map(\.lane)) }
    public var hasAudioSelection: Bool { !audioSelections.isEmpty }
    public var hasVideoSelection: Bool { selection.contains { $0.lane == ReplayEdit.video } }

    /// Segments touched by the selection (the first one stands for all in the settings panel).
    public func selectedSegments(video: Bool) -> [ReplaySegment] {
        var out: [ReplaySegment] = []
        for sel in (video ? selection.filter { $0.lane == ReplayEdit.video } : audioSelections) {
            for s in edit.lanes[sel.lane] where s.end > sel.start + 0.0005 && s.start < sel.end - 0.0005 { out.append(s) }
        }
        return out
    }

    // MARK: Editing

    private static let minPiece = 0.04

    /// Splits `lane` at `t` (no-op on an existing boundary or too close to one).
    private static func split(_ e: inout ReplayEdit, lane: Int, at t: Double) {
        guard let i = e.index(lane: lane, at: t) else { return }
        let s = e.lanes[lane][i]
        guard t - s.start > 0.005, s.end - t > 0.005 else { return }
        var a = s, b = s
        a.end = t
        b.start = t
        // Fades stay at the outer ends.
        a.fadeOut = 0
        b.fadeIn = 0
        a.fadeIn = min(a.fadeIn, a.length)
        b.fadeOut = min(b.fadeOut, b.length)
        e.lanes[lane].replaceSubrange(i...i, with: [a, b])
    }

    /// Splits at the playhead: the selected layers that have a segment there, or every layer when none is selected.
    public func splitAtPlayhead() {
        let t = currentTime
        var lanes = selectedLanes.filter { lane in selection.contains { $0.lane == lane && t > $0.start && t < $0.end } }
        if lanes.isEmpty { lanes = Set(lanesPresent) }
        // One row (sound not split off): the sound is cut together with the picture.
        if !audioSplit && lanes.contains(ReplayEdit.video) { lanes.formUnion(lanesPresent) }
        var e = edit
        for lane in lanes { Self.split(&e, lane: lane, at: t) }
        guard e != edit else { return }
        checkpoint()
        commit(e)
        selection = []
    }

    /// Applies `change` to every segment inside the selection, splitting at the selection's edges first.
    public func apply(audio: Bool, record: Bool = true, _ change: (inout ReplaySegment) -> Void) {
        var e = edit
        for sel in (audio ? audioSelections : selection.filter { $0.lane == ReplayEdit.video }) {
            Self.split(&e, lane: sel.lane, at: sel.start)
            Self.split(&e, lane: sel.lane, at: sel.end)
            for i in e.lanes[sel.lane].indices {
                let s = e.lanes[sel.lane][i]
                if s.start >= sel.start - 0.006 && s.end <= sel.end + 0.006 { change(&e.lanes[sel.lane][i]) }
            }
        }
        guard e != edit else { return }
        if record { checkpoint() }
        commit(e)
    }

    public func setGain(_ g: Double, record: Bool = true) {
        let v = min(max(g, 0), 4)
        apply(audio: true, record: record) { $0.gain = v }
    }

    public func setFade(audio: Bool, fadeIn: Double? = nil, fadeOut: Double? = nil, record: Bool = true) {
        apply(audio: audio, record: record) { s in
            if let fadeIn { s.fadeIn = min(max(0, fadeIn), s.length) }
            if let fadeOut { s.fadeOut = min(max(0, fadeOut), s.length) }
        }
    }

    public func setLook(_ look: ReplayLook) {
        apply(audio: false) { $0.look = look }
    }

    public func setRemoved(_ removed: Bool) {
        apply(audio: false) { s in
            s.removed = removed
            if !removed { s.collapsed = false }
        }
        if removed, edit.isRemoved(at: currentTime), let next = keptRanges.first(where: { $0.lowerBound >= currentTime }) ?? keptRanges.last {
            seek(next.lowerBound)
        }
    }

    /// "Delete": a picture part is cut out of the video (with its sound) and leaves an empty gap; a sound part (sound
    /// split off) is muted.
    public func deleteSelection() {
        guard !selection.isEmpty else { return }
        checkpoint()
        let before = edit
        if audioSplit { apply(audio: true, record: false) { $0.gain = 0 } }
        apply(audio: false, record: false) { $0.removed = true }
        if edit == before { undoStack.removeLast(); canUndo = !undoStack.isEmpty }
        if selection.contains(where: { $0.lane == ReplayEdit.video }) { selection = [] }
        if edit.isRemoved(at: currentTime), let next = keptRanges.first(where: { $0.lowerBound >= currentTime }) ?? keptRanges.last {
            seek(next.lowerBound)
        }
    }

    /// Mutes the selected sound parts, or turns them back on when all are already muted.
    public func toggleMuteSelection() {
        let segs = selectedSegments(video: false)
        guard !segs.isEmpty else { return }
        let allMuted = segs.allSatisfy { $0.gain == 0 }
        setGain(allMuted ? 1 : 0)
    }

    /// Closes the gap left by removed picture part `index`: everything after it moves left on the time line (a gap
    /// at the very start brings the video to the start).
    public func closeGap(index: Int) {
        var e = edit
        let segs = e.lanes[ReplayEdit.video]
        guard segs.indices.contains(index), segs[index].removed, !segs[index].collapsed else { return }
        e.lanes[ReplayEdit.video][index].collapsed = true
        checkpoint()
        commit(e)
        selection.removeAll { $0.lane == ReplayEdit.video && $0.start >= segs[index].start - 0.0005 && $0.end <= segs[index].end + 0.0005 }
        if edit.isRemoved(at: currentTime), let next = keptRanges.first(where: { $0.lowerBound >= currentTime }) ?? keptRanges.last {
            seek(next.lowerBound)
        }
    }

    /// Removed picture parts that still leave a gap (not the one after the end: nothing follows it).
    public var openGaps: [Int] {
        let segs = edit.lanes[ReplayEdit.video]
        guard let lastKept = segs.lastIndex(where: { !$0.removed }) else { return [] }
        return segs.indices.filter { $0 < lastKept && segs[$0].removed && !segs[$0].collapsed }
    }

    /// Moves the split point between segment `index - 1` and `index` of `lane`.
    public func moveBoundary(lane: Int, index: Int, to t: Double) {
        var e = edit
        guard index > 0, index < e.lanes[lane].count else { return }
        let lo = e.lanes[lane][index - 1].start + Self.minPiece, hi = e.lanes[lane][index].end - Self.minPiece
        guard hi > lo else { return }
        let old = e.lanes[lane][index].start
        let nt = min(max(t, lo), hi)
        e.lanes[lane][index - 1].end = nt
        e.lanes[lane][index].start = nt
        for k in [index - 1, index] {
            e.lanes[lane][k].fadeIn = min(e.lanes[lane][k].fadeIn, e.lanes[lane][k].length)
            e.lanes[lane][k].fadeOut = min(e.lanes[lane][k].fadeOut, e.lanes[lane][k].length)
        }
        for k in selection.indices where selection[k].lane == lane {
            if abs(selection[k].start - old) < 0.0005 { selection[k].start = nt }
            if abs(selection[k].end - old) < 0.0005 { selection[k].end = nt }
        }
        commit(e)
    }

    /// Drags the start of the video: everything before `t` is cut out.
    public func setTrimStart(_ t: Double) {
        var e = edit
        let end = e.trimEnd
        let nt = min(max(0, t), end - 0.2)
        // A closed gap at the start stays closed (the video keeps starting at the left edge).
        let leadingClosed = e.lanes[ReplayEdit.video].first.map { $0.removed && $0.collapsed } ?? false
        var segs = e.lanes[ReplayEdit.video].filter { $0.end > nt + 0.0005 }
        if var first = segs.first, first.start < nt {
            first.start = nt
            first.fadeIn = min(first.fadeIn, first.length)
            segs[0] = first
        }
        // Parts already cut out right after the new start stay cut out; everything before is one cut.
        if nt > 0.0005 {
            var cut = ReplaySegment(start: 0, end: nt)
            cut.removed = true
            cut.collapsed = leadingClosed
            segs.insert(cut, at: 0)
        }
        e.lanes[ReplayEdit.video] = Self.mergeRemoved(segs)
        commit(e)
        seek(e.trimStart)
    }

    /// Drags the end of the video: everything after `t` is cut out.
    public func setTrimEnd(_ t: Double) {
        var e = edit
        let start = e.trimStart
        let nt = max(min(duration, t), start + 0.2)
        var segs = e.lanes[ReplayEdit.video].filter { $0.start < nt - 0.0005 }
        if var last = segs.last, last.end > nt {
            last.end = nt
            last.fadeOut = min(last.fadeOut, last.length)
            segs[segs.count - 1] = last
        }
        if nt < duration - 0.0005 {
            var cut = ReplaySegment(start: nt, end: duration)
            cut.removed = true
            segs.append(cut)
        }
        e.lanes[ReplayEdit.video] = Self.mergeRemoved(segs)
        commit(e)
        seek(max(e.trimStart, e.trimEnd - 0.05))
    }

    /// Neighbouring cut-out parts become one.
    private static func mergeRemoved(_ segs: [ReplaySegment]) -> [ReplaySegment] {
        var out: [ReplaySegment] = []
        for s in segs {
            if let last = out.last, last.removed && s.removed {
                out[out.count - 1].end = s.end
                out[out.count - 1].collapsed = last.collapsed && s.collapsed
            } else {
                out.append(s)
            }
        }
        return out
    }

    public func setLaneGain(_ lane: Int, _ g: Double) {
        var e = edit
        e.laneGain[lane] = min(max(g, 0), 4)
        if g > 0 { e.laneMuted[lane] = false }
        commit(e)
    }

    public func toggleLaneMute(_ lane: Int) {
        checkpoint()
        var e = edit
        e.laneMuted[lane].toggle()
        commit(e)
    }

    /// Undoes everything (back to the clip as it was recorded).
    public func resetAll() {
        guard isEdited else { return }
        checkpoint()
        commit(ReplayEdit(duration: duration))
        selection = []
    }

    // MARK: Snapshot

    public func saveFrame() async -> URL? {
        guard let asset else { return nil }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        guard let cg = try? await gen.image(at: CMTime(seconds: currentTime, preferredTimescale: 600)).image else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let out = ReplayLibrary.uniqueURL(in: url.deletingLastPathComponent(), name: "\(name) — kare \(ReplayFormat.clock(currentTime).replacingOccurrences(of: ":", with: "."))", ext: "png")
        do { try data.write(to: out) } catch { return nil }
        return out
    }

    // MARK: Export

    public struct ExportSettings: Equatable {
        public enum Quality: String, CaseIterable, Identifiable {
            case source, high, medium, low
            public var id: String { rawValue }
            public var title: String {
                switch self {
                case .source: return "Kaynağa yakın"
                case .high: return "Yüksek"
                case .medium: return "Orta"
                case .low: return "Düşük"
                }
            }
        }
        public var replaceOriginal = false
        public var container: ReplayContainer = .mp4
        public var codec: ReplayCodec = .hevc
        public var quality: Quality = .source
        public var resolution: ReplayResolution = .native
        public var maxFPS: Int? = nil
        public var keepLanes = true
        /// Apple's machine-learning voice isolation on the microphone (only while exporting: heavy).
        public var cleanMic = false
        public init() {}
    }

    public var exportSettings = ExportSettings()

    public func estimatedBytes() -> Double {
        let s = exportSettings
        let size = s.resolution.size(forSource: Int(videoSize.width), Int(videoSize.height))
        let fps = Int(min(Double(s.maxFPS ?? 240), sourceFPS).rounded())
        let bps: Double
        switch s.quality {
        case .source: bps = sourceBitrate > 0 ? sourceBitrate * Double(size.width * size.height) / Double(max(1, videoSize.width * videoSize.height)) : 8_000_000
        case .high: bps = Double(ReplayVideo.bitrate(width: size.width, height: size.height, fps: fps, quality: .high, codec: s.codec))
        case .medium: bps = Double(ReplayVideo.bitrate(width: size.width, height: size.height, fps: fps, quality: .medium, codec: s.codec))
        case .low: bps = Double(ReplayVideo.bitrate(width: size.width, height: size.height, fps: fps, quality: .low, codec: s.codec))
        }
        let audio = (hasSystem || hasMic ? 192_000.0 : 0) + (s.keepLanes ? (hasSystem ? 160_000 : 0) + (hasMic ? 128_000 : 0) : 0)
        return (bps + audio) / 8 * resultDuration
    }

    public func export() {
        guard !exporting, resultDuration > 0.1 else { return }
        if isPlaying { togglePlay() }
        let s = exportSettings
        let dir = url.deletingLastPathComponent()
        let target: URL
        let temp: URL
        if s.replaceOriginal {
            target = url.deletingPathExtension().appendingPathExtension(s.container.ext)
            temp = dir.appendingPathComponent(".\(name).editing.\(s.container.ext)")
        } else {
            target = ReplayLibrary.uniqueURL(in: dir, name: "\(name) (düzenlendi)", ext: s.container.ext)
            temp = target
        }
        let size = s.resolution.size(forSource: Int(videoSize.width), Int(videoSize.height))
        let bitrate: Int? = s.quality == .source && sourceBitrate > 0
            ? Int(sourceBitrate * Double(size.width * size.height) / Double(max(1, videoSize.width * videoSize.height)) * (s.codec == .h264 ? 1.3 : 1))
            : nil
        let quality: ReplayQuality = s.quality == .low ? .low : s.quality == .medium ? .medium : .high
        let output = ReplayOutput(container: s.container,
                                  video: .encode(codec: s.codec, quality: quality, bitrate: bitrate, maxHeight: s.resolution.maxHeight, maxFPS: s.maxFPS),
                                  keepLanes: s.keepLanes, fadeJoins: true, cleanMic: s.cleanMic && hasMic)
        let pieces = edit.keptRanges.map {
            ReplayPiece(url: url, range: CMTimeRange(start: CMTime(seconds: $0.lowerBound, preferredTimescale: 90_000),
                                                     end: CMTime(seconds: $0.upperBound, preferredTimescale: 90_000)))
        }
        let gains = ReplayGains(edit: edit)
        let flag = CancelFlag()
        cancelFlag = flag
        exporting = true
        exportProgress = 0
        exportError = nil
        exportedURL = nil
        let source = url
        Task.detached(priority: .userInitiated) { [weak self] in
            let pipeline = ReplayPipeline(pieces: pieces, output: temp, options: output, gains: gains, progress: { p in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self, p - self.exportProgress > 0.004 || p >= 1 { self.exportProgress = p } } }
            }, isCancelled: { flag.isSet })
            var result: Result<URL, Error>
            do {
                try await pipeline.run()
                if s.replaceOriginal {
                    let fm = FileManager.default
                    if target.path == source.path {
                        _ = try fm.replaceItemAt(source, withItemAt: temp)
                    } else {
                        try? fm.removeItem(at: target)
                        try fm.moveItem(at: temp, to: target)
                        try fm.trashItem(at: source, resultingItemURL: nil)
                    }
                }
                result = .success(target)
            } catch {
                try? FileManager.default.removeItem(at: temp)
                result = .failure(error)
            }
            let finalResult = result
            await MainActor.run {
                guard let self else { return }
                self.exporting = false
                switch finalResult {
                case .success(let u):
                    self.exportedURL = u
                    ReplayLibrary.notifyChanged()
                    if s.replaceOriginal { self.onReplacedOriginal?(u) }
                case .failure(let e):
                    if !(e is CancellationError) { self.exportError = "Kaydedilemedi: \(e.localizedDescription)" }
                }
            }
        }
    }

    public func cancelExport() {
        cancelFlag.set()
    }
}
