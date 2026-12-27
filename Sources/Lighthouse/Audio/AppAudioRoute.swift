import Foundation
import CoreAudio
import AudioToolbox
import LighthouseFlow

/// Sound taken out of the system mix and played again — louder, quieter or on another device.
///
/// A Core Audio process tap (`CATapDescription`, macOS 14.2+) captures every process of an app. While our IOProc reads
/// the tap the app's own output is muted (`mutedWhenTapped`), so the listener only hears our copy. A private aggregate
/// device joins the taps (input side) with the chosen output device (main sub-device, so the taps are resampled to its
/// clock); the IOProc (`blend_io`, Loud.c) mixes taps → output with a gain each, through one limiter that looks ahead. A
/// muted app needs no copy at all: its tap is created with `muted` and nothing runs. The IOProc only runs while something
/// plays, so an idle app never keeps the headphones awake. Everything is destroyed with the process, so a crash leaves
/// sound normal.
///
/// One app has a route of its own; when the system sound is boosted a single route carries everything that plays on the
/// system output, so that all of it goes through the same limiter.
final class AppAudioRoute: @unchecked Sendable {
    struct Source {
        /// The app it belongs to; nil = everything else on the output device.
        var key: String?
        /// The processes of the app, or those that are left out of "everything else".
        var processObjects: [AudioObjectID]
        var gain: Float
        /// Carries our boost of the system output too.
        var onSystem = false
    }

    let deviceUID: String
    let muteOnly: Bool
    /// Two routes with the same signature differ at most in their gains.
    let signature: String

    private(set) var sources: [Source]
    private var tapIDs: [AudioObjectID] = []
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var blend: OpaquePointer?
    private(set) var running = false

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ d: String, _ status: OSStatus = 0) { description = status == 0 ? d : "\(d) (\(status))" }
    }

    static func signature(_ sources: [Source], deviceUID: String, muteOnly: Bool) -> String {
        sources.map { "\($0.key ?? "*")\($0.processObjects)" }.joined() + "|\(deviceUID)|\(muteOnly)"
    }

    init(sources: [Source], deviceUID: String, muteOnly: Bool = false) throws {
        self.sources = sources
        self.deviceUID = deviceUID
        self.muteOnly = muteOnly
        signature = Self.signature(sources, deviceUID: deviceUID, muteOnly: muteOnly)
        do {
            try build()
        } catch {
            teardown()
            throw error
        }
    }

    deinit { teardown() }

    /// The same sources with other gains.
    func setGains(_ from: [Source]) {
        for (i, s) in from.enumerated() where sources.indices.contains(i) && sources[i].gain != s.gain {
            sources[i].gain = s.gain
            if let blend { blend_gain(blend, Int32(i), s.gain) }
        }
    }

    /// Highest level of each app since the last call (0…1+), for the level meters; nil = everything else.
    func takePeaks() -> [String?: Float] {
        guard let blend else { return [:] }
        return Dictionary(sources.enumerated().map { i, s in (s.key, blend_peak(blend, Int32(i))) }, uniquingKeysWith: max)
    }

    private func build() throws {
        var uuids: [String] = [], channels: [Int32] = []
        for s in sources {
            let desc = s.key == nil ? CATapDescription(excludingProcesses: s.processObjects, deviceUID: deviceUID, stream: 0)
                                    : CATapDescription(stereoMixdownOfProcesses: s.processObjects)
            desc.uuid = UUID()
            desc.name = "Lighthouse Mixer"
            desc.isPrivate = true
            desc.muteBehavior = muteOnly ? .muted : .mutedWhenTapped
            var tap = AudioObjectID(kAudioObjectUnknown)
            let st = AudioHardwareCreateProcessTap(desc, &tap)
            guard st == noErr, tap != kAudioObjectUnknown else { throw Failure(String(localized: "Audio could not be captured"), st) }
            tapIDs.append(tap)
            uuids.append(desc.uuid.uuidString)
            channels.append(Int32(CAProp.get(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())?.mChannelsPerFrame ?? 2))
        }
        if muteOnly { return }

        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lighthouse Mixer",
            kAudioAggregateDeviceUIDKey: "io.lighthouse.mixer.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: uuids.map { [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: $0] as [String: Any] },
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        let st2 = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard st2 == noErr, agg != kAudioObjectUnknown else { throw Failure(String(localized: "Audio device could not be prepared"), st2) }
        aggregateID = agg

        let rate: Float64 = CAProp.get(agg, kAudioDevicePropertyNominalSampleRate, Float64(48000)) ?? 48000
        guard let blend = blend_create(Int32(channels.count), channels, rate) else { throw Failure(String(localized: "Audio route could not be opened")) }
        self.blend = blend
        for (i, s) in sources.enumerated() { blend_gain(blend, Int32(i), s.gain) }
        var proc: AudioDeviceIOProcID?
        let st3 = AudioDeviceCreateIOProcID(agg, blend_io, UnsafeMutableRawPointer(blend), &proc)
        guard st3 == noErr, let proc else { throw Failure(String(localized: "Audio route could not be opened"), st3) }
        procID = proc
        listenOnlyToTaps(proc)
    }

    /// A headset's microphone is part of the aggregate device too: it stays off (Bluetooth would fall back to call quality).
    private func listenOnlyToTaps(_ proc: AudioDeviceIOProcID) {
        let streams = CAProp.objects(aggregateID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).count
        guard streams > tapIDs.count else { return }
        let head = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = head + streams * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streams)
        for i in 0..<streams { raw.storeBytes(of: i >= streams - tapIDs.count ? 1 : 0, toByteOffset: head + 4 * i, as: UInt32.self) }
        var a = CAProp.addr(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(aggregateID, &a, 0, nil, UInt32(size), raw)
    }

    /// Starts or stops copying (only while something plays). A muted route has nothing to run.
    func setActive(_ on: Bool) {
        guard let procID, let blend, on != running else { return }
        if on {
            blend_reset(blend)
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
        for tap in tapIDs { AudioHardwareDestroyProcessTap(tap) }
        tapIDs = []
        if let blend { blend_free(blend) }
        blend = nil
    }
}
