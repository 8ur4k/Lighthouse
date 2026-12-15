import Foundation
import CoreAudio
import AudioToolbox

/// One app's sound taken out of the system mix and played again — louder, quieter or on another device.
///
/// A Core Audio process tap (`CATapDescription`, macOS 14.2+) captures every process of the app. While our IOProc reads
/// the tap the app's own output is muted (`mutedWhenTapped`), so the listener only hears our copy. A private aggregate
/// device joins the tap (input side) with the chosen output device (main sub-device, so the tap is resampled to its
/// clock); the IOProc copies tap → output with the gain (0–3, a soft limiter above 1). A muted app needs no copy at
/// all: its tap is created with `muted` and nothing runs. The IOProc only runs while the app is playing, so an idle
/// app never keeps the headphones awake. Everything is destroyed with the process, so a crash leaves sound normal.
final class AppAudioRoute: @unchecked Sendable {
    let key: String
    let processObjects: [AudioObjectID]
    let deviceUID: String
    let muteOnly: Bool

    private(set) var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var running = false
    private let ioQueue = DispatchQueue(label: "wt.mixer.io", qos: .userInteractive)
    /// [target gain, current gain, peak since last read]. Written from the mixer queue, read by the IO thread.
    private let state = UnsafeMutablePointer<Float>.allocate(capacity: 3)

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ d: String, _ status: OSStatus = 0) { description = status == 0 ? d : "\(d) (\(status))" }
    }

    init(key: String, processObjects: [AudioObjectID], deviceUID: String, gain: Float, muteOnly: Bool) throws {
        self.key = key
        self.processObjects = processObjects
        self.deviceUID = deviceUID
        self.muteOnly = muteOnly
        state[0] = gain
        state[1] = gain
        state[2] = 0
        do {
            try build()
        } catch {
            teardown()
            throw error
        }
    }

    deinit {
        teardown()
        state.deallocate()
    }

    var gain: Float {
        get { state[0] }
        set { state[0] = max(0, min(newValue, 4)) }
    }

    /// Highest sample level since the last call (0…1+), for the level meters.
    func takePeak() -> Float {
        let p = state[2]
        state[2] = 0
        return p
    }

    private func build() throws {
        let desc = CATapDescription(stereoMixdownOfProcesses: processObjects)
        desc.uuid = UUID()
        desc.name = "Watchtower Mixer"
        desc.isPrivate = true
        desc.muteBehavior = muteOnly ? .muted : .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        let st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr, tap != kAudioObjectUnknown else { throw Failure(String(localized: "Audio could not be captured"), st) }
        tapID = tap
        if muteOnly { return }

        let aggUID = "io.watchtower.mixer.\(UUID().uuidString)"
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Watchtower Mixer",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        let st2 = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard st2 == noErr, agg != kAudioObjectUnknown else { throw Failure(String(localized: "Audio device could not be prepared"), st2) }
        aggregateID = agg

        let tapChannels = Int(CAProp.get(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())?.mChannelsPerFrame ?? 2)
        let state = self.state
        var proc: AudioDeviceIOProcID?
        let st3 = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, ioQueue) { _, inInput, _, outOutput, _ in
            AppAudioRoute.render(input: inInput, output: outOutput, tapChannels: max(1, tapChannels), state: state)
        }
        guard st3 == noErr, let proc else { throw Failure(String(localized: "Audio route could not be opened"), st3) }
        procID = proc
    }

    /// Starts or stops copying (only while the app plays). A muted route has nothing to run.
    func setActive(_ on: Bool) {
        guard !muteOnly, let procID, on != running else { return }
        if on {
            state[1] = state[0]
            running = AudioDeviceStart(aggregateID, procID) == noErr
        } else {
            AudioDeviceStop(aggregateID, procID)
            running = false
        }
    }

    func teardown() {
        if let procID, aggregateID != kAudioObjectUnknown {
            if running { AudioDeviceStop(aggregateID, procID) }
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        running = false
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: IO thread

    /// Every buffer holds `mNumberChannels` interleaved Float32 channels (1 for non-interleaved streams), so both layouts
    /// read the same way. The tap's channels are the last ones of the input side (a sub-device with inputs, e.g. a USB
    /// headset, comes first); its left/right go to the first two channels of the first output stream.
    private static func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>,
                               tapChannels: Int, state: UnsafeMutablePointer<Float>) {
        let outList = UnsafeMutableAudioBufferListPointer(output)
        for b in outList { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard outList.count > 0, inList.count > 0 else { return }

        // Locate the tap's left and right channels (buffer index, channel offset, stride): the last two input channels
        // (no allocation on the IO thread).
        let want = min(2, tapChannels)
        var last: (Int, Int, Int)?
        var beforeLast: (Int, Int, Int)?
        var found = 0
        var bi = inList.count - 1
        while bi >= 0 && found < want {
            let n = Int(inList[bi].mNumberChannels)
            var c = n - 1
            while c >= 0 && found < want {
                if found == 0 { last = (bi, c, n) } else { beforeLast = (bi, c, n) }
                found += 1
                c -= 1
            }
            bi -= 1
        }
        guard let last else { return }
        let left = beforeLast ?? last
        let right = last

        let out0 = outList[0]
        guard let outData = out0.mData?.assumingMemoryBound(to: Float.self) else { return }
        let outCh = max(1, Int(out0.mNumberChannels))
        // A non-interleaved output: the right channel is the next buffer.
        let outRight: UnsafeMutablePointer<Float>? = outCh == 1 && outList.count > 1 ? outList[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let outFrames = Int(out0.mDataByteSize) / (4 * outCh)
        guard let lData = inList[left.0].mData?.assumingMemoryBound(to: Float.self),
              let rData = inList[right.0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let lFrames = Int(inList[left.0].mDataByteSize) / (4 * left.2)
        let frames = min(outFrames, lFrames)
        guard frames > 0 else { return }

        let target = state[0]
        var g = state[1]
        let step = (target - g) / Float(frames)
        var peak = state[2]
        let boosting = target > 1 || g > 1
        for f in 0..<frames {
            g += step
            var l = lData[f * left.2 + left.1] * g
            var r = rData[f * right.2 + right.1] * g
            if boosting {
                l = softLimit(l)
                r = softLimit(r)
            }
            let a = max(abs(l), abs(r))
            if a > peak { peak = a }
            if outCh >= 2 {
                outData[f * outCh] = l
                outData[f * outCh + 1] = r
            } else if let outRight {
                outData[f] = l
                outRight[f] = r
            } else {
                outData[f] = (l + r) * 0.5
            }
        }
        state[1] = target
        state[2] = peak
    }

    /// Transparent below 0.8, then a smooth knee towards 1 so a boost never clips harshly.
    @inline(__always)
    private static func softLimit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.8 else { return x }
        let y = 0.8 + 0.2 * tanhf((a - 0.8) / 0.2)
        return x < 0 ? -y : y
    }
}
