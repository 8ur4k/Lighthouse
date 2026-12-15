import Foundation
import AVFoundation

/// QuickCut: keeps only the last minutes of a saved clip (offered in the "clip saved" notice).
public enum ReplayQuickCut {
    /// Minutes to offer for a clip of `seconds`: 1, 3, 5, then every 5 — only those shorter than the clip.
    public static func choices(forSeconds seconds: Double) -> [Int] {
        var out = [1, 3]
        var m = 5
        while Double(m * 60) < seconds - 1 {
            out.append(m)
            m += 5
        }
        return out.filter { Double($0 * 60) < seconds - 1 }
    }

    /// Cuts `url` down to its last `minutes` minutes, in place: the original goes to the Trash and the cut takes its
    /// name. The picture is copied without re-encoding from the key frame at or before the cut (so it may start up to
    /// a few seconds earlier); when that is not possible it is encoded again.
    public static func run(url: URL, minutes: Int) async throws -> URL {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await ReplayTracks.load(asset)
        guard let video = tracks.video else { throw ReplayMediaError(String(localized: "This file has no picture.")) }
        let duration = tracks.duration
        let want = Double(minutes * 60)
        guard duration > want + 0.5 else { throw ReplayMediaError(String(localized: "The clip is already shorter than \(minutes) minutes.")) }
        let cut = duration - want
        let keyFrame = await keyFrame(atOrBefore: cut, track: video)
        let ext = url.pathExtension.lowercased()
        let container: ReplayContainer = ext == "mov" ? .mov : .mp4
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).quickcut.\(container.ext)")
        func piece(_ start: Double) -> [ReplayPiece] {
            [ReplayPiece(url: url, range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 90_000),
                                                      end: CMTime(seconds: duration, preferredTimescale: 90_000)))]
        }
        do {
            if let k = keyFrame {
                try await ReplayPipeline(pieces: piece(k), output: temp, options: ReplayOutput(container: container, video: .passthrough)).run()
            } else {
                throw ReplayMediaError("no key frame")
            }
        } catch {
            // Encode again from the exact moment.
            try await ReplayPipeline(pieces: piece(cut), output: temp,
                                     options: ReplayOutput(container: container,
                                                           video: .encode(codec: .hevc, quality: .high, bitrate: nil, maxHeight: nil, maxFPS: nil))).run()
        }
        let fm = FileManager.default
        do {
            try fm.trashItem(at: url, resultingItemURL: nil)
            try fm.moveItem(at: temp, to: url)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        ReplayLibrary.notifyChanged()
        return url
    }

    /// Time of the sync sample at or before `t` (nil when the file cannot tell).
    static func keyFrame(atOrBefore t: Double, track: AVAssetTrack) async -> Double? {
        guard (try? await track.load(.canProvideSampleCursors)) == true,
              let c = track.makeSampleCursor(presentationTimeStamp: CMTime(seconds: t, preferredTimescale: 90_000)) else { return nil }
        var guardSteps = 0
        while !c.currentSampleSyncInfo.sampleIsFullSync.boolValue {
            if c.stepInDecodeOrder(byCount: -1) == 0 { return nil }
            guardSteps += 1
            if guardSteps > 20_000 { return nil }
        }
        // The sample at or before t in presentation order may still be later than t (B-frames): step further back.
        var pts = c.presentationTimeStamp.seconds
        while pts > t + 0.0005 {
            if c.stepInDecodeOrder(byCount: -1) == 0 { return nil }
            while !c.currentSampleSyncInfo.sampleIsFullSync.boolValue {
                if c.stepInDecodeOrder(byCount: -1) == 0 { return nil }
            }
            pts = c.presentationTimeStamp.seconds
        }
        return pts.isFinite ? max(0, pts) : nil
    }
}

extension ReplayQuickCut {
    /// For `--selftest`.
    public static func keyFrameForTest(atOrBefore t: Double, track: AVAssetTrack) async -> Double? {
        await keyFrame(atOrBefore: t, track: track)
    }
}
