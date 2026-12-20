import Foundation
import CoreAudio
import AudioToolbox
import CoreMedia
import AppKit
import LighthouseKit

/// Sound without ScreenCaptureKit (setting `directAudio`): a Core Audio process tap for the system sound and an IOProc
/// on the microphone itself. ScreenCaptureKit's sound makes macOS's `replayd` record, and the Sound Mixer reads that
/// as "the screen's sound is being shared" (it pauses then). This way only other apps' screen captures do.
/// Measured 2026-12-20: a tap gets an app's sound before the mixer's mute, like every capture, so Lighthouse's own
/// processes (the mixer's copies) are left out: the clip keeps the apps' original sound, never twice.
enum DirectAudio {
    /// Makes a sample buffer (host-time stamps, like ScreenCaptureKit's) from what an IOProc got.
    static func sampleBuffer(_ abl: UnsafePointer<AudioBufferList>, format: CMAudioFormatDescription,
                             asbd: AudioStreamBasicDescription, host: UInt64, firstBufferOnly: Bool) -> CMSampleBuffer? {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
        guard list.count > 0, asbd.mBytesPerFrame > 0, asbd.mSampleRate > 0 else { return nil }
        let frames = Int(list[0].mDataByteSize / asbd.mBytesPerFrame)
        guard frames > 0 else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
                                        presentationTimeStamp: CMClockMakeHostTimeFromSystemUnits(host),
                                        decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
                                   refcon: nil, formatDescription: format, sampleCount: frames, sampleTimingEntryCount: 1,
                                   sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sb) == noErr, let sb else { return nil }
        let status: OSStatus
        if firstBufferOnly && list.count > 1 {
            var one = AudioBufferList(mNumberBuffers: 1, mBuffers: list[0])
            status = CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: kCFAllocatorDefault,
                                                                    blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: &one)
        } else {
            status = CMSampleBufferSetDataBufferFromAudioBufferList(sb, blockBufferAllocator: kCFAllocatorDefault,
                                                                    blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: abl)
        }
        return status == noErr ? sb : nil
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func objects(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    struct Failure: LocalizedError {
        let what: String
        let status: OSStatus
        var errorDescription: String? { "\(what) (\(status))" }
    }
}

/// The "system audio recording" permission (System Settings › Privacy & Security › Screen & System Audio Recording)
/// that a process tap needs. No public call reads it; the private TCC functions are used as Apple's sample code does.
enum AudioCaptureAccess {
    enum State: String { case unknown, granted, denied }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static func current() -> State {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { done(false); return }
        unsafeBitCast(sym, to: Request.self)(service, nil) { ok in done(ok) }
    }
}

/// The system sound through a process tap: every process but the left-out ones ("all apps" mode), or only the listed
/// apps ("only these apps"). Processes come and go: the tap's list follows the process list without a restart.
final class SystemAudioTap: @unchecked Sendable {
    enum Scope: Equatable {
        /// Every process except those of these bundle folders (trailing slash) and the given pids.
        case allBut(folders: [String], pids: Set<pid_t>)
        /// Only the processes of these bundle folders.
        case only(folders: [String])
    }

    private let queue = DispatchQueue(label: "io.lighthouse.replay.tap")
    private let onSample: (CMSampleBuffer) -> Void
    private var scope: Scope
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var description: CATapDescription?
    private var current: [AudioObjectID] = []
    private var listener: AudioObjectPropertyListenerBlock?
    private let samples = Counter()

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        func take() -> Int { lock.lock(); defer { n = 0; lock.unlock() }; return n }
    }

    init(scope: Scope, onSample: @escaping (CMSampleBuffer) -> Void) {
        self.scope = scope
        self.onSample = onSample
    }

    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: RespFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: RespFn.self)
    }()

    private static func path(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, 4096) > 0 ? String(cString: buf) : nil
    }

    /// The process objects the tap should name now. Helpers (e.g. WebKit's audio process) count as the app that is
    /// responsible for them.
    private func matching() -> [AudioObjectID] {
        let all = DirectAudio.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        func belongs(_ obj: AudioObjectID, folders: [String], pids: Set<pid_t>) -> Bool {
            guard let pid = DirectAudio.get(obj, kAudioProcessPropertyPID, pid_t(0)), pid > 0 else { return false }
            var who = [pid]
            if let r = Self.responsibleFn?(pid), r > 0, r != pid { who.append(r) }
            for p in who {
                if pids.contains(p) { return true }
                if let path = Self.path(p), folders.contains(where: { path.hasPrefix($0) }) { return true }
            }
            return false
        }
        switch scope {
        case let .allBut(folders, pids): return all.filter { belongs($0, folders: folders, pids: pids) }.sorted()
        case let .only(folders): return all.filter { belongs($0, folders: folders, pids: []) }.sorted()
        }
    }

    private func makeDescription(_ procs: [AudioObjectID], uuid: UUID) -> CATapDescription {
        let d: CATapDescription
        switch scope {
        case .allBut: d = CATapDescription(stereoGlobalTapButExcludeProcesses: procs)
        case .only: d = CATapDescription(stereoMixdownOfProcesses: procs)
        }
        d.uuid = uuid
        d.isPrivate = true
        d.muteBehavior = .unmuted
        d.name = "Lighthouse Replay"
        return d
    }

    func start() throws {
        try queue.sync {
            current = matching()
            let desc = makeDescription(current, uuid: UUID())
            var tap = AudioObjectID(kAudioObjectUnknown)
            var err = AudioHardwareCreateProcessTap(desc, &tap)
            guard err == noErr else { throw DirectAudio.Failure(what: "process tap", status: err) }
            tapID = tap
            description = desc
            guard var asbd = DirectAudio.get(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()) else {
                cleanUp()
                throw DirectAudio.Failure(what: "tap format", status: -1)
            }
            var fd: CMAudioFormatDescription?
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
            guard let fd else { cleanUp(); throw DirectAudio.Failure(what: "tap format", status: -1) }
            let agg: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Lighthouse Replay",
                kAudioAggregateDeviceUIDKey: "io.lighthouse.replay.tap." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            ]
            var dev = AudioObjectID(kAudioObjectUnknown)
            err = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &dev)
            guard err == noErr else { cleanUp(); throw DirectAudio.Failure(what: "aggregate device", status: err) }
            deviceID = dev
            let onSample = self.onSample, counter = samples
            var pid: AudioDeviceIOProcID?
            err = AudioDeviceCreateIOProcIDWithBlock(&pid, dev, nil) { _, input, inputTime, _, _ in
                guard inputTime.pointee.mFlags.contains(.hostTimeValid),
                      let sb = DirectAudio.sampleBuffer(input, format: fd, asbd: asbd, host: inputTime.pointee.mHostTime,
                                                        firstBufferOnly: false) else { return }
                counter.add()
                onSample(sb)
            }
            guard err == noErr, let pid else { cleanUp(); throw DirectAudio.Failure(what: "IO proc", status: err) }
            procID = pid
            err = AudioDeviceStart(dev, pid)
            guard err == noErr else { cleanUp(); throw DirectAudio.Failure(what: "start", status: err) }
            listen()
        }
    }

    /// The rules changed (another list of apps): the tap is told, no restart.
    func update(scope s: Scope) {
        queue.async {
            self.scope = s
            self.refresh(force: true)
        }
    }

    /// Samples delivered since the last call (a tap without permission delivers silence, not nothing).
    func takeSampleCount() -> Int { samples.take() }

    private func refresh(force: Bool) {
        guard tapID != kAudioObjectUnknown, let old = description else { return }
        let now = matching()
        guard force || now != current else { return }
        current = now
        let desc = makeDescription(now, uuid: old.uuid)
        var a = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var ref: CATapDescription = desc
        let err = withUnsafeMutablePointer(to: &ref) {
            AudioObjectSetPropertyData(tapID, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        if err == noErr { description = desc } else { NSLog("Lighthouse Replay: tap list update failed (\(err))") }
    }

    private func listen() {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh(force: false) }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, block) == noErr { listener = block }
    }

    func stop() {
        queue.sync { cleanUp() }
    }

    private func cleanUp() {
        if let l = listener {
            var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, l)
            listener = nil
        }
        if deviceID != kAudioObjectUnknown, let p = procID {
            AudioDeviceStop(deviceID, p)
            AudioDeviceDestroyIOProcID(deviceID, p)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        description = nil
    }

    deinit { if tapID != kAudioObjectUnknown || deviceID != kAudioObjectUnknown { cleanUp() } }
}

/// The microphone read straight from its Core Audio device (first input stream).
final class MicDeviceInput: @unchecked Sendable {
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    /// `uid`: the AVCaptureDevice unique ID, which is the Core Audio device UID.
    func start(uid: String, onSample: @escaping (CMSampleBuffer) -> Void) throws {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var cfUID = uid as CFString
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let qerr = withUnsafeMutablePointer(to: &cfUID) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<CFString>.size), $0, &size, &dev)
        }
        guard qerr == noErr, dev != kAudioObjectUnknown else { throw DirectAudio.Failure(what: "microphone not found", status: qerr) }
        guard let stream = DirectAudio.objects(dev, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).first,
              var asbd = DirectAudio.get(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()) else {
            throw DirectAudio.Failure(what: "microphone format", status: -1)
        }
        var fd: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
        guard let fd else { throw DirectAudio.Failure(what: "microphone format", status: -1) }
        var pid: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&pid, dev, nil) { _, input, inputTime, _, _ in
            guard inputTime.pointee.mFlags.contains(.hostTimeValid),
                  let sb = DirectAudio.sampleBuffer(input, format: fd, asbd: asbd, host: inputTime.pointee.mHostTime,
                                                    firstBufferOnly: true) else { return }
            onSample(sb)
        }
        guard err == noErr, let pid else { throw DirectAudio.Failure(what: "microphone IO proc", status: err) }
        err = AudioDeviceStart(dev, pid)
        guard err == noErr else {
            AudioDeviceDestroyIOProcID(dev, pid)
            throw DirectAudio.Failure(what: "microphone start", status: err)
        }
        deviceID = dev
        procID = pid
    }

    func stop() {
        if deviceID != kAudioObjectUnknown, let p = procID {
            AudioDeviceStop(deviceID, p)
            AudioDeviceDestroyIOProcID(deviceID, p)
        }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}
