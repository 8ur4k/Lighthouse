import Foundation
import CoreAudio
import AudioToolbox

/// Small typed wrappers around the Core Audio property API (used by the mixer).
enum CAProp {
    static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, _ initial: T) -> T? {
        var a = addr(sel, scope, element)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v = initial
        var size = UInt32(MemoryLayout<T>.size)
        let r = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }
        return r == noErr ? v : nil
    }

    @discardableResult
    static func set<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, _ value: T) -> Bool {
        var a = addr(sel, scope, element)
        guard AudioObjectHasProperty(obj, &a) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(obj, &a, &settable) == noErr, settable.boolValue else { return false }
        var v = value
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectSetPropertyData(obj, &a, 0, nil, size, $0) } == noErr
    }

    static func isSettable(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope,
                           element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var a = addr(sel, scope, element)
        guard AudioObjectHasProperty(obj, &a) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(obj, &a, &settable) == noErr && settable.boolValue
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let r = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &cf)
        guard r == noErr, let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }

    static func objects(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = addr(sel, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func channelCount(_ dev: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(uid: String) -> AudioObjectID? {
        for d in objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices) where string(d, kAudioDevicePropertyDeviceUID) == uid {
            return d
        }
        return nil
    }

    static var defaultOutput: AudioObjectID {
        CAProp.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)) ?? 0
    }
    static var defaultInput: AudioObjectID {
        CAProp.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(0)) ?? 0
    }
}

/// The "audio capture" privacy permission (System Settings › Privacy › Screen & System Audio Recording › System Audio
/// Recording Only) that process taps need. There is no public call to read it, so the private TCC functions are used
/// the same way Apple's own sample code does; without them the state is "unknown" and the first tap asks.
enum AudioCapturePermission {
    enum State: Equatable { case unknown, granted, denied }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static func current() -> State {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        let fn = unsafeBitCast(sym, to: Preflight.self)
        switch fn(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { done(false); return }
        let fn = unsafeBitCast(sym, to: Request.self)
        fn(service, nil) { ok in done(ok) }
    }
}
