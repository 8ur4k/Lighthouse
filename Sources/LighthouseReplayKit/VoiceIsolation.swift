import Foundation
import AVFoundation
import AudioToolbox

/// Apple's AUSoundIsolation run offline (AVAudioEngine manual rendering) on our own buffers.
public final class VoiceIsolation {
    public static let description = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                                       componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    /// Looked up once (the component query is not free).
    public static let isAvailable: Bool = !AVAudioUnitComponentManager.shared().components(matching: description).isEmpty

    private let engine = AVAudioEngine()
    private let effect: AVAudioUnitEffect
    private let format: AVAudioFormat
    private var fifo: [Float] = []
    private let inBuf: AVAudioPCMBuffer
    private let outBuf: AVAudioPCMBuffer
    public private(set) var latency = 0.0
    private let maxFrames: AVAudioFrameCount = 4096

    public var wet: Double {
        didSet { setWet() }
    }

    public init?(format: AVAudioFormat, wet: Double) {
        guard Self.isAvailable,
              let i = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return nil }
        self.format = format
        self.wet = wet
        inBuf = i
        outBuf = o
        effect = AVAudioUnitEffect(audioComponentDescription: Self.description)
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)
            engine.attach(effect)
            engine.connect(engine.inputNode, to: effect, format: format)
            engine.connect(effect, to: engine.mainMixerNode, format: format)
            let ok = engine.inputNode.setManualRenderingInputPCMFormat(format) { [unowned self] frames in self.provide(frames) }
            guard ok else { return nil }
            try engine.start()
        } catch {
            return nil
        }
        setWet()
        latency = effect.auAudioUnit.latency
    }

    private func setWet() {
        AudioUnitSetParameter(effect.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0,
                              AudioUnitParameterValue(min(max(wet, 0), 100)), 0)
    }

    private func provide(_ frames: AVAudioFrameCount) -> UnsafePointer<AudioBufferList>? {
        let n = Int(min(frames, maxFrames))
        let dst = inBuf.floatChannelData![0]
        let have = min(n, fifo.count)
        fifo.withUnsafeBufferPointer { src in
            if have > 0 { dst.update(from: src.baseAddress!, count: have) }
        }
        if have < n { (dst + have).update(repeating: 0, count: n - have) }
        if have > 0 { fifo.removeFirst(have) }
        inBuf.frameLength = AVAudioFrameCount(n)
        return UnsafePointer(inBuf.audioBufferList)
    }

    public func process(_ samples: [Float]) -> [Float] {
        fifo.append(contentsOf: samples)
        var out: [Float] = []
        out.reserveCapacity(samples.count)
        var remaining = samples.count
        while remaining > 0 {
            let n = AVAudioFrameCount(min(remaining, Int(maxFrames)))
            do {
                let status = try engine.renderOffline(n, to: outBuf)
                guard status == .success else { break }
            } catch {
                break
            }
            out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
            remaining -= Int(n)
        }
        // On failure pass the rest through untouched (never drop sound).
        if out.count < samples.count { out.append(contentsOf: samples[out.count...]) }
        fifo.removeAll(keepingCapacity: true)
        return out
    }
}
