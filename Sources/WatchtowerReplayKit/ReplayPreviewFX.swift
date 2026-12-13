import Foundation
import AVFoundation
import MediaToolbox
import CoreImage
import os

/// The current edit, shared with the player's audio and video callbacks (they run on their own threads).
final class ReplayEditBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<ReplayEdit>(initialState: ReplayEdit(duration: 0))
    func set(_ e: ReplayEdit) { lock.withLock { $0 = e } }
    func get() -> ReplayEdit { lock.withLock { $0 } }
}

/// Live preview of the sound edits: an audio processing tap on each layer's track applies the volume (also above
/// 100 %), mutes and fades sample by sample as it plays, so every change is heard at once.
enum ReplayPreviewTap {
    final class Context {
        let box: ReplayEditBox
        let lane: Int
        var sampleRate = 48_000.0
        var isFloat = true
        var lastTime = 0.0
        init(box: ReplayEditBox, lane: Int) {
            self.box = box
            self.lane = lane
        }
    }

    static func make(box: ReplayEditBox, lane: Int) -> MTAudioProcessingTap? {
        let ctx = Context(box: box, lane: lane)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(ctx).toOpaque()),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let ctx = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                ctx.sampleRate = format.pointee.mSampleRate > 0 ? format.pointee.mSampleRate : 48_000
                ctx.isFloat = format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.pointee.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                var range = CMTimeRange()
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, &range, framesOut) == noErr else { return }
                let ctx = Unmanaged<Context>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard ctx.isFloat else { return }
                let n = Int(framesOut.pointee)
                guard n > 0 else { return }
                var t0 = ctx.lastTime
                if range.start.isValid && range.start.isNumeric { t0 = range.start.seconds }
                let dur = Double(n) / ctx.sampleRate
                ctx.lastTime = t0 + dur
                let edit = ctx.box.get()
                let g0 = edit.audioGain(lane: ctx.lane, at: t0)
                let g1 = edit.audioGain(lane: ctx.lane, at: t0 + dur)
                if g0 == 1 && g1 == 1 { return }
                for buf in UnsafeMutableAudioBufferListPointer(bufferList) {
                    guard let data = buf.mData else { continue }
                    let ch = max(1, Int(buf.mNumberChannels))
                    let count = Int(buf.mDataByteSize) / 4
                    let perFrame = count / ch
                    guard perFrame > 0 else { continue }
                    let p = data.assumingMemoryBound(to: Float.self)
                    let step = (g1 - g0) / Float(perFrame)
                    let loud = g0 > 1 || g1 > 1
                    for f in 0..<perFrame {
                        let g = g0 + step * Float(f)
                        for c in 0..<ch {
                            let v = p[f * ch + c] * g
                            p[f * ch + c] = loud ? PCM.softClip(v) : v
                        }
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr else {
            Unmanaged<Context>.fromOpaque(callbacks.clientInfo!).release()
            return nil
        }
        return tap
    }
}

/// Live preview of the picture effects: a Core Image video composition that asks the current edit for every frame.
enum ReplayPreviewVideo {
    static func make(asset: AVAsset, box: ReplayEditBox) async -> AVVideoComposition? {
        try? await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let edit = box.get()
            let t = request.compositionTime.seconds
            let (look, dim) = edit.look(at: t)
            if look == .none && dim <= 0.001 {
                request.finish(with: request.sourceImage, context: nil)
            } else {
                request.finish(with: ReplayVideoFX.apply(request.sourceImage, look: look, dim: dim), context: nil)
            }
        }
    }
}
