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
    /// One step of the history: the edit and whether the sound rows were split off ("Split sounds" is undoable too).
    private struct Snapshot: Equatable {
        var edit: ReplayEdit
        var audioSplit: Bool
    }
    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    private var snapshot: Snapshot { Snapshot(edit: edit, audioSplit: audioSplit) }
    public var canUndo = false
    public var canRedo = false

    /// Settings of "Save", remembered across clips (the gear button changes them).
    public var exportSettings = ExportSettings.load() {
        didSet { if exportSettings != oldValue { exportSettings.save() } }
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
        checkpoint()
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
        case ReplayEdit.video: return String(localized: "Picture")
        case ReplayEdit.system: return String(localized: "System sound")
        default: return String(localized: "Microphone")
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
                    loadError = String(localized: "The clip could not be prepared or was deleted.")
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
            guard let v = t.video else { loadError = String(localized: "This file has no picture."); return }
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
            loadError = String(localized: "The clip could not be opened: \(error.localizedDescription)")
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
        if undoStack.last != snapshot { undoStack.append(snapshot) }
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndo = !undoStack.isEmpty
        canRedo = false
    }

    public func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(snapshot)
        restore(s)
        canUndo = !undoStack.isEmpty
        canRedo = true
    }

    public func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(snapshot)
        restore(s)
        canUndo = true
        canRedo = !redoStack.isEmpty
    }

    private func restore(_ s: Snapshot) {
        commit(s.edit)
        audioSplit = s.audioSplit
        selection = []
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
        if removed { keepPlayheadInResult() }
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
        keepPlayheadInResult()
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
        keepPlayheadInResult()
    }

    /// The playhead sits in a part that is not in the result (trimmed, or a closed gap): moves it to the next part.
    private func keepPlayheadInResult() {
        let kept = keptRanges
        guard !kept.contains(where: { currentTime >= $0.lowerBound - 0.0005 && currentTime <= $0.upperBound }) else { return }
        if let next = kept.first(where: { $0.lowerBound >= currentTime }) ?? kept.last { seek(next.lowerBound) }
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
        let out = ReplayLibrary.uniqueURL(in: url.deletingLastPathComponent(), name: String(localized: "\(name) — frame \(ReplayFormat.clock(currentTime).replacingOccurrences(of: ":", with: "."))"), ext: "png")
        do { try data.write(to: out) } catch { return nil }
        return out
    }

    // MARK: Export

    public struct ExportSettings: Equatable, Codable, Sendable {
        public enum Quality: String, CaseIterable, Identifiable, Codable, Sendable {
            case source, high, medium, low
            public var id: String { rawValue }
            public var title: String {
                switch self {
                case .source: return String(localized: "Close to the source")
                case .high: return String(localized: "High")
                case .medium: return String(localized: "Fair")
                case .low: return String(localized: "Low")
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

        static var fileURL: URL { Replay.supportDir.appendingPathComponent("editor-save.json") }

        /// The remembered "Save" settings (defaults when none were saved or the file is unreadable).
        public static func load() -> ExportSettings {
            guard let d = try? Data(contentsOf: fileURL), let s = try? JSONDecoder().decode(ExportSettings.self, from: d) else { return ExportSettings() }
            return s
        }

        func save() {
            try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(self) { try? d.write(to: Self.fileURL, options: .atomic) }
        }
    }

    public func estimatedBytes(_ s: ExportSettings) -> Double {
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

    public var canSave: Bool { loaded && resultDuration > 0.1 }

    /// "Save": hands the result to a background job and returns at once (the window closes; the recordings list
    /// shows the clip as being saved until it is written).
    @discardableResult
    public func save(_ s: ExportSettings) -> Bool {
        guard canSave else { return false }
        if isPlaying { togglePlay() }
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
        ReplayBackgroundSaves.start(source: url, name: name, replaceOriginal: s.replaceOriginal, container: s.container,
                                    pieces: pieces, output: output, gains: ReplayGains(edit: edit))
        return true
    }
}

/// Edited clips being written after their editor window closed. The editor process stays (without a Dock icon) until
/// they are done; the recordings list shows each as "Saving" with its progress.
@MainActor
public enum ReplayBackgroundSaves {
    public private(set) static var running = 0
    private static var reserved: Set<String> = []
    /// The editor process quits once no window is open and nothing is being written.
    public static var quitWhenIdle = false
    /// Distributed: userInfo "file" (the final file name) and "progress" (0…1).
    public static let progressNotification = Notification.Name("io.lighthouse.replay.saveProgress")

    /// Marker in the hidden file a clip is written to before it gets its name (the service uses the same).
    public static let savingMarker = ".saving-"

    final class Throttle: @unchecked Sendable {
        private let lock = NSLock()
        private var last = -1.0
        func pass(_ p: Double) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard p - last >= 0.01 || (p >= 1 && last < 1) else { return false }
            last = p
            return true
        }
    }

    static func start(source: URL, name: String, replaceOriginal: Bool, container: ReplayContainer,
                      pieces: [ReplayPiece], output: ReplayOutput, gains: ReplayGains) {
        let dir = source.deletingLastPathComponent()
        var target: URL
        if replaceOriginal {
            target = source.deletingPathExtension().appendingPathExtension(container.ext)
        } else {
            target = ReplayLibrary.uniqueURL(in: dir, name: String(localized: "\(name) (edited)"), ext: container.ext)
            var n = 2
            while reserved.contains(target.path) {
                target = ReplayLibrary.uniqueURL(in: dir, name: String(localized: "\(name) (edited \(n))"), ext: container.ext)
                n += 1
            }
        }
        let final = target
        let temp = dir.appendingPathComponent(".\(final.deletingPathExtension().lastPathComponent)\(savingMarker)edit-\(UUID().uuidString.prefix(6)).\(container.ext)")
        running += 1
        reserved.insert(final.path)
        let file = final.lastPathComponent
        let throttle = Throttle()
        let note = progressNotification
        let post: @Sendable (Double) -> Void = { p in
            guard throttle.pass(p) else { return }
            DistributedNotificationCenter.default().postNotificationName(note, object: nil,
                                                                         userInfo: ["file": file, "progress": p], deliverImmediately: true)
        }
        Task.detached(priority: .userInitiated) {
            post(0)
            let pipeline = ReplayPipeline(pieces: pieces, output: temp, options: output, gains: gains, progress: { post($0) }, isCancelled: { false })
            var failure: Error?
            do {
                try await pipeline.run()
                let fm = FileManager.default
                if replaceOriginal {
                    if final.path == source.path {
                        _ = try fm.replaceItemAt(source, withItemAt: temp)
                    } else {
                        try? fm.removeItem(at: final)
                        try fm.moveItem(at: temp, to: final)
                        try fm.trashItem(at: source, resultingItemURL: nil)
                    }
                } else {
                    try fm.moveItem(at: temp, to: final)
                }
            } catch {
                try? FileManager.default.removeItem(at: temp)
                failure = error
            }
            let failed = failure.map { "\($0.localizedDescription)" }
            await MainActor.run {
                running -= 1
                reserved.remove(final.path)
                ReplayLibrary.notifyChanged()
                if let failed {
                    let a = NSAlert()
                    a.alertStyle = .warning
                    a.messageText = String(localized: "“\(final.deletingPathExtension().lastPathComponent)” could not be saved")
                    a.informativeText = failed
                    NSApp.activate()
                    a.runModal()
                }
                quitIfIdle()
            }
        }
    }

    /// Quits the editor process when nothing is left to do (only there: `quitWhenIdle`).
    public static func quitIfIdle() {
        guard quitWhenIdle else { return }
        if ReplayEditorWindows.hasOpenWindows { return }
        if running == 0 {
            NSApp.terminate(nil)
        } else {
            // Still writing: no Dock icon, no menu bar of its own.
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
