import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio
import Accelerate
import WatchtowerReplayKit

// MARK: - Device priority

/// Watches microphones coming and going and tells which one of the priority list should be used.
final class MicManager {
    var onChange: (() -> Void)?
    private var tokens: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?

    init() {
        let nc = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.changed() })
        }
        // Core Audio's device list too: some USB / Bluetooth inputs only show up there first.
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in self?.changed() }
        var def = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &def, .main) { [weak self] _, _ in self?.changed() }
    }

    private func changed() {
        // A device appears in steps (Core Audio first, then AVFoundation): decide once it has settled.
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.onChange?() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    static func devices() -> [ReplayMic] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.filter { $0.isConnected && !$0.isSuspended }
            .map { ReplayMic(uid: $0.uniqueID, name: $0.localizedName) }
    }

    /// The highest-priority connected microphone; else (if allowed) the system default input.
    static func pick(_ cfg: ReplayConfig) -> ReplayMic? {
        guard cfg.micEnabled else { return nil }
        let available = devices()
        for want in cfg.micPriority {
            if let m = available.first(where: { $0.uid == want.uid }) { return m }
        }
        guard cfg.micFallbackToDefault || cfg.micPriority.isEmpty else { return nil }
        if let d = AVCaptureDevice.default(for: .audio) { return ReplayMic(uid: d.uniqueID, name: d.localizedName) }
        return available.first
    }
}

// MARK: - Processing

/// Turns the microphone's native buffers into 48 kHz mono and cleans them: Apple's voice isolation (the same machine
/// learning filter as the system's "Voice Isolation" mic mode), a low-cut filter, a noise gate and the gain.
final class MicProcessor: @unchecked Sendable {
    struct Settings: Equatable {
        var mode: ReplayNoise
        var isolationPercent: Double
        var gateDB: Double
        var highPass: Bool
        var gainDB: Double

        init(_ c: ReplayConfig) {
            mode = c.noise
            isolationPercent = c.isolationPercent
            gateDB = c.gateDB
            highPass = c.highPass
            gainDB = c.micGainDB
        }
    }

    private let outFormat = AVAudioFormat(standardFormatWithSampleRate: Replay.sampleRate, channels: 1)!
    private var settings: Settings
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var denoiser: SpectralDenoiser?
    private var nextIndex: Int64?

    // Low-cut (biquad) and gate state
    private var hp = Biquad.highPass(frequency: 85, sampleRate: Replay.sampleRate)
    private var env: Float = 0
    private var gateGain: Float = 1
    private var noiseFloorDB: Float = -60
    private var windowSum: Float = 0
    private var windowCount = 0

    /// Peak of the last buffer after processing (0…1), for the level meter.
    private(set) var level: Float = 0
    var denoiseActive: Bool { denoiser != nil }

    init(settings: Settings) {
        self.settings = settings
        setupDenoiser()
    }

    func update(_ s: Settings) {
        guard s != settings else { return }
        settings = s
        if let d = denoiser, strength > 0 { d.strength = strength } else { setupDenoiser() }
    }

    /// 0…1. Auto: a moderate setting that keeps the voice natural.
    private var strength: Float {
        switch settings.mode {
        case .off: return 0
        case .auto: return 0.7
        case .manual: return Float(min(max(settings.isolationPercent, 0), 100) / 100)
        }
    }

    private func setupDenoiser() {
        denoiser = strength > 0 ? SpectralDenoiser(strength: strength) : nil
    }

    func reset() {
        converter = nil
        converterInput = nil
        nextIndex = nil
        setupDenoiser()
    }

    func process(_ sb: CMSampleBuffer) -> CMSampleBuffer? {
        guard let fd = sb.formatDescription else { return nil }
        let inFormat = AVAudioFormat(cmAudioFormatDescription: fd)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sb))
        guard frames > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { return nil }
        inBuf.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: Int32(frames), into: inBuf.mutableAudioBufferList) == noErr else { return nil }

        if converterInput != inFormat {
            converter = AVAudioConverter(from: inFormat, to: outFormat)
            converter?.downmix = true
            converterInput = inFormat
        }
        guard let converter else { return nil }
        let cap = AVAudioFrameCount(Double(frames) * outFormat.sampleRate / inFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return nil }
        var given = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return inBuf
        }
        let n = Int(out.frameLength)
        guard err == nil, n > 0, let ch = out.floatChannelData?[0] else { return nil }
        var samples = Array(UnsafeBufferPointer(start: ch, count: n))

        var latency = 0.0
        if let d = denoiser {
            samples = d.process(samples)
            latency = d.latency
        }
        guard !samples.isEmpty else { return nil }
        let count = samples.count
        dsp(&samples)

        // Contiguous timestamps (the encoder wants them); resync only on a real gap.
        let srcIndex = Int64(((sb.presentationTimeStamp.seconds - latency) * Replay.sampleRate).rounded())
        var index = nextIndex ?? srcIndex
        if abs(index - srcIndex) > Int64(Replay.sampleRate * 0.05) { index = srcIndex }
        nextIndex = index + Int64(count)
        let pts = CMTime(value: index, timescale: CMTimeScale(Replay.sampleRate))
        return samples.withUnsafeBufferPointer { PCM.sampleBuffer($0.baseAddress!, frames: count, channels: 1, pts: pts) }
    }

    private func dsp(_ x: inout [Float]) {
        let rate = Float(Replay.sampleRate)
        let useHP = settings.mode != .off && (settings.mode == .auto || settings.highPass)
        let gate = settings.mode != .off
        let gain = Float(pow(10, settings.gainDB / 20))
        let attack = exp(-1 / (0.004 * rate)), release = exp(-1 / (0.12 * rate))
        let gateOpen = exp(-1 / (0.003 * rate)), gateClose = exp(-1 / (0.15 * rate))
        var peak: Float = 0
        for i in 0..<x.count {
            var v = x[i]
            if useHP { v = hp.process(v) }
            if gate {
                let a = abs(v)
                env = a > env ? attack * env + (1 - attack) * a : release * env + (1 - release) * a
                // Short RMS windows track the noise floor (auto): it follows quiet stretches down at once, up slowly.
                windowSum += v * v
                windowCount += 1
                if windowCount >= 960 {
                    let db = 10 * log10(max(windowSum / Float(windowCount), 1e-12))
                    noiseFloorDB = db < noiseFloorDB ? db : min(noiseFloorDB + 0.1, -20)
                    windowSum = 0
                    windowCount = 0
                }
                let thresholdDB: Float = settings.mode == .manual ? Float(settings.gateDB) : min(max(noiseFloorDB + 9, -70), -30)
                let envDB = 20 * log10(max(env, 1e-9))
                // Soft expander below the threshold (no chatter), floor −40 dB.
                let target: Float = envDB >= thresholdDB ? 1 : max(0.01, pow(10, (envDB - thresholdDB) * 1.5 / 20))
                gateGain = target > gateGain ? gateOpen * gateGain + (1 - gateOpen) * target : gateClose * gateGain + (1 - gateClose) * target
                v *= gateGain
            }
            v = PCM.softClip(v * gain)
            x[i] = v
            peak = max(peak, abs(v))
        }
        level = peak
    }
}

/// RBJ biquad.
struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    static func highPass(frequency: Double, sampleRate: Double, q: Double = 0.707) -> Biquad {
        let w = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w) / (2 * q)
        let c = cos(w)
        let a0 = 1 + alpha
        return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}


/// Light noise suppression for the live microphone: short-time spectra (1024-point FFT, 50 % overlap, √Hann windows),
/// a per-band noise floor that follows quiet moments down at once and creeps up slowly, and a smoothed gain per band
/// that lowers what sits near the floor (keyboard hiss, fans, room tone) while speech passes. About 0.5 % of one core;
/// Apple's machine-learning isolation (~35 % of a core live) is offered when exporting from the editor instead.
final class SpectralDenoiser {
    private let n = 1024
    private let hop = 512
    private let log2n: vDSP_Length = 10
    private let setup: FFTSetup
    private let window: [Float]
    private var input: [Float]          // last n samples (the frame)
    private var filled: Int             // new samples since the last frame
    private var accum: [Float]          // overlap-add
    private var noise: [Float]
    private var smooth: [Float]
    private var gains: [Float]
    private var frames = 0
    private var re: [Float]
    private var im: [Float]
    private var buf: [Float]
    /// The output is this late (seconds).
    let latency: Double
    var strength: Float

    init?(strength: Float) {
        guard let s = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else { return nil }
        setup = s
        self.strength = strength
        window = (0..<1024).map { i in sqrt(0.5 - 0.5 * cos(2 * Float.pi * Float(i) / 1024)) }
        input = [Float](repeating: 0, count: 1024)
        filled = 0
        accum = [Float](repeating: 0, count: 1024)
        noise = [Float](repeating: 0, count: 513)
        smooth = [Float](repeating: 0, count: 513)
        gains = [Float](repeating: 1, count: 513)
        re = [Float](repeating: 0, count: 512)
        im = [Float](repeating: 0, count: 512)
        buf = [Float](repeating: 0, count: 1024)
        latency = Double(1024 - 512) / Replay.sampleRate
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func process(_ x: [Float]) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(x.count + hop)
        var i = 0
        while i < x.count {
            let take = min(hop - filled, x.count - i)
            // The newest `hop` samples sit at the end of the frame.
            for k in 0..<take { input[n - hop + filled + k] = x[i + k] }
            filled += take
            i += take
            if filled == hop {
                frame()
                out.append(contentsOf: accum[0..<hop])
                // Shift: the frame and the overlap-add buffer move on by one hop.
                for k in 0..<(n - hop) { accum[k] = accum[k + hop]; input[k] = input[k + hop] }
                for k in (n - hop)..<n { accum[k] = 0 }
                filled = 0
            }
        }
        return out
    }

    private func frame() {
        let half = n / 2
        vDSP_vmul(input, 1, window, 1, &buf, 1, vDSP_Length(n))
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                buf.withUnsafeBufferPointer { b in
                    b.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                frames += 1
                let st = max(0, min(strength, 1))
                let over: Float = 1 + 1.5 * st                       // how far above the floor still counts as noise
                let floorGain: Float = pow(10, -(6 + 24 * st) / 20)  // −6 … −30 dB at most
                let up: Float = 1.0046                               // floor may rise ~2 dB/s
                var prev: Float = 1
                for k in 0...half {
                    let r: Float, m: Float
                    if k == 0 { r = rp[0]; m = 0 } else if k == half { r = ip[0]; m = 0 } else { r = rp[k]; m = ip[k] }
                    let p = r * r + m * m
                    smooth[k] = frames == 1 ? p : 0.9 * smooth[k] + 0.1 * p
                    if frames == 1 || smooth[k] < noise[k] { noise[k] = smooth[k] } else { noise[k] *= up }
                    // A tracked minimum sits below the average noise power: ×2 brings it back up.
                    let snr = p / max(noise[k] * 2 * over, 1e-12)
                    // Wiener-like: 0 at the floor, 1 well above it.
                    var g = snr <= 1 ? floorGain : max(floorGain, 1 - 1 / snr)
                    // Falls slowly (no "musical" flutter), rises at once (no clipped word starts).
                    g = g > gains[k] ? g : 0.6 * gains[k] + 0.4 * g
                    gains[k] = g
                    // Light smoothing across neighbouring bands.
                    let applied = k == 0 ? g : 0.25 * prev + 0.75 * g
                    prev = g
                    if k == 0 { rp[0] *= applied } else if k == half { ip[0] *= applied } else { rp[k] *= applied; ip[k] *= applied }
                }

                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                buf.withUnsafeMutableBufferPointer { b in
                    b.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half)) }
                }
            }
        }
        // zrip forward + inverse scale by 2n; the synthesis window completes √Hann² = Hann (sums to 1 at 50 %).
        var scale = 1 / Float(2 * n)
        let len = vDSP_Length(n)
        buf.withUnsafeMutableBufferPointer { b in
            let p = b.baseAddress!
            vDSP_vsmul(p, 1, &scale, p, 1, len)
            vDSP_vmul(p, 1, window, 1, p, 1, len)
            accum.withUnsafeMutableBufferPointer { a in vDSP_vadd(a.baseAddress!, 1, p, 1, a.baseAddress!, 1, len) }
        }
    }
}
