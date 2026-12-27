import Foundation
import AppKit
import CoreAudio
import AudioToolbox
import LighthouseFlow
import LighthouseKit

/// What the user chose for one app (kept by app key: bundle path, or executable path for a bare tool).
struct MixerAppSetting: Codable, Equatable, Sendable {
    var volume: Float = 1
    var muted = false
    /// nil = follow the system output.
    var outputUID: String?

    var isDefault: Bool { abs(volume - 1) < 0.005 && !muted && outputUID == nil }
}

struct MixerDevice: Identifiable, Hashable, Sendable {
    var id: String { uid }
    let uid: String
    let objectID: AudioObjectID
    let name: String
    let transport: UInt32
    let isInput: Bool

    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn:
            if isInput { return "mic" }
            return n.contains("headphone") || n.contains("kulaklık") ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return isInput ? "mic" : (n.contains("speaker") || n.contains("hoparlör") ? "hifispeaker" : "headphones")
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeUSB: return isInput ? "mic" : "hifispeaker"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return "iphone"
        default: return isInput ? "mic" : "speaker.wave.2"
        }
    }
}

/// One microphone in the user's priority list (kept by Core Audio UID; the name is shown while it is not connected and
/// is the fallback match when a USB device comes back with a different UID on another port).
struct MicPriorityEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String { uid }
    var uid: String
    var name: String
    var symbol: String
}

struct MicPrioritySettings: Codable, Equatable, Sendable {
    var enabled = true
    var list: [MicPriorityEntry] = []
}

/// An app that plays (or recently played) sound; all of its processes (helpers, WebKit/Chromium audio services) fold in.
struct MixerApp: Identifiable, Equatable, Sendable {
    var id: String { key }
    let key: String
    let name: String
    let path: String?
    let processObjects: [AudioObjectID]
    let pids: [Int32]
    let playing: Bool
    let isSystem: Bool
}

/// Per-app volume (0–300 %), mute and output device, on top of Core Audio process taps (see `AppAudioRoute`), the same
/// 0–300 % for the system output, whatever device it is, and the system microphone's own level.
/// Lives in the app: when Lighthouse quits every app's sound goes back to normal.
@MainActor
@Observable
final class AudioMixer {
    var apps: [MixerApp] = []
    var outputs: [MixerDevice] = []
    var inputs: [MixerDevice] = []
    var defaultOutputUID = ""
    var defaultInputUID = ""
    var settings: [String: MixerAppSetting] = [:]
    var permission: AudioCapturePermission.State = .unknown
    var levels: [String: Float] = [:]
    var masterVolume: Float = 0
    var masterMuted = false
    var masterSettable = false
    /// The system microphone's own level (macOS's input volume).
    var micVolume: Float = 0
    var micMuted = false
    var micSettable = false
    /// What Lighthouse does on top of the output's own volume, 0–3. It belongs to "the system output", not to a device, so
    /// it stays when another one is chosen.
    private(set) var outputBoost: Float = WT.isDemo ? 1 : max(0, min(3, UserDefaults.standard.object(forKey: "mixerOutputBoost") as? Float ?? 1))
    /// Level key of everything on the system output.
    static let systemKey = "*"
    var routeErrors: [String: String] = [:]
    /// Keys of apps whose sound currently goes through Lighthouse.
    var routedKeys: Set<String> = []
    /// The screen's sound is being captured (a screen share, a recording) and `pauseWhileShared` is on: every app plays
    /// by itself until a few seconds after it ends.
    var paused = false
    /// Captures get an app's sound before our mute, so a share would carry the original plus our copy: the mixer steps
    /// aside while the screen's sound is captured. Off: it keeps going (a share may then carry some sounds twice).
    var pauseWhileShared: Bool = UserDefaults.standard.object(forKey: "mixerPauseWhileShared") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(pauseWhileShared, forKey: "mixerPauseWhileShared")
            engine.setPauseEnabled(pauseWhileShared)
        }
    }
    var started = false
    /// Automatic system microphone by priority (Sound tab only).
    var micPriority = MicPrioritySettings()
    /// Last automatic switch, shown under the list.
    var lastMicSwitch: (name: String, at: Date)?

    @ObservationIgnored private let engine = MixerEngine()
    @ObservationIgnored private var lastPlayed: [String: Date] = [:]
    @ObservationIgnored private var visibleCount = 0
    @ObservationIgnored private var permissionAsked = false
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var settingsFile: URL { WT.userDataDir.appendingPathComponent("mixer.json") }
    @ObservationIgnored private var micFile: URL { WT.userDataDir.appendingPathComponent("mic-priority.json") }
    /// Connected inputs at the last scan (nil before the first): a change opens the enforcement window.
    @ObservationIgnored private var knownInputUIDs: Set<String>?
    /// The priority is applied only for a short while after a microphone comes or goes (macOS itself switches to a newly
    /// connected Bluetooth mic a moment after it appears, so the window outlasts that); outside it a hand-picked
    /// microphone is left alone until the next connect/disconnect.
    @ObservationIgnored private var micEnforceUntil = Date.distantPast
    var showsMenuBarItem: Bool = UserDefaults.standard.object(forKey: "mixerMenuBar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsMenuBarItem, forKey: "mixerMenuBar") }
    }

    func start() {
        guard !started else { return }
        started = true
        if let d = try? Data(contentsOf: settingsFile), let s = try? JSONDecoder().decode([String: MixerAppSetting].self, from: d) {
            settings = s.filter { !$0.value.isDefault }
        }
        if let d = try? Data(contentsOf: micFile), let s = try? JSONDecoder().decode(MicPrioritySettings.self, from: d) {
            micPriority = s
        }
        permission = AudioCapturePermission.current()
        engine.onScan = { [weak self] scan in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(scan) } }
        }
        engine.setPauseEnabled(pauseWhileShared)
        engine.start(settings: settings, output: outputBoost, allowed: permission != .denied)
        // Asks once at start only when the user already set something up (an earlier install had it granted).
        if permission == .unknown && (settings.values.contains(where: { !$0.isDefault }) || outputBoost != 1) { requestPermission() }
    }

    func stop() {
        guard started else { return }
        started = false
        engine.stopAll()
    }

    var isRunning: Bool { started }

    /// Self Control mode: seconds between safety scans (2 = normal) and level meter updates per second (12 = normal).
    @ObservationIgnored private(set) var meterHz: Double = 12

    func setLoad(scanInterval: Double, meterHz hz: Double) {
        engine.setScanInterval(scanInterval)
        guard hz != meterHz else { return }
        meterHz = hz
        if meterTimer != nil {
            meterTimer?.invalidate()
            meterTimer = nil
            startMeterTimer()
        }
    }

    // MARK: State from the engine

    private func apply(_ scan: MixerEngine.Scan) {
        let now = Date()
        for a in scan.apps where a.playing { lastPlayed[a.key] = now }
        // Shown: playing now, played in the last 30 minutes, or changed by the user.
        let shown = scan.apps.filter { a in
            a.playing || (lastPlayed[a.key].map { now.timeIntervalSince($0) < 1800 } ?? false) || !(settings[a.key]?.isDefault ?? true)
        }.sorted { l, r in
            if l.isSystem != r.isSystem { return !l.isSystem }
            return l.name.localizedCaseInsensitiveCompare(r.name) == .orderedAscending
        }
        if apps != shown { apps = shown }
        if outputs != scan.outputs { outputs = scan.outputs }
        if inputs != scan.inputs { inputs = scan.inputs }
        if defaultOutputUID != scan.defaultOutputUID { defaultOutputUID = scan.defaultOutputUID }
        if defaultInputUID != scan.defaultInputUID { defaultInputUID = scan.defaultInputUID }
        if routeErrors != scan.errors { routeErrors = scan.errors }
        if routedKeys != scan.routed { routedKeys = scan.routed }
        if paused != scan.paused { paused = scan.paused }
        readMaster()
        let uids = Set(scan.inputs.map(\.uid))
        if knownInputUIDs != uids {
            knownInputUIDs = uids
            micEnforceUntil = now.addingTimeInterval(10)
        }
        enforceMicPriority()
    }

    // MARK: Microphone priority

    /// The highest connected microphone of the list (UID first, then the same name), nil = none connected.
    func preferredInput() -> MixerDevice? {
        for e in micPriority.list {
            if let d = inputs.first(where: { $0.uid == e.uid }) ?? inputs.first(where: { $0.name == e.name }) { return d }
        }
        return nil
    }

    func isConnected(_ e: MicPriorityEntry) -> Bool {
        inputs.contains { $0.uid == e.uid || $0.name == e.name }
    }

    private func enforceMicPriority() {
        guard micPriority.enabled, Date() < micEnforceUntil, let want = preferredInput(), want.uid != defaultInputUID else { return }
        // A device that is not ready yet refuses; the next scan (≤ 2 s) tries again within the window.
        guard CAProp.set(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, want.objectID) else { return }
        defaultInputUID = want.uid
        lastMicSwitch = (want.name, Date())
        AppModel.shared.log(.device, String(localized: "System microphone set to \(want.name)"), detail: String(localized: "Microphone priority (Sound Mixer)"))
    }

    private func micChanged() {
        try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(micPriority) { try? d.write(to: micFile, options: .atomic) }
        micEnforceUntil = Date().addingTimeInterval(10)
        enforceMicPriority()
    }

    func setMicPriorityEnabled(_ on: Bool) {
        micPriority.enabled = on
        micChanged()
    }

    func addMicPriority(_ d: MixerDevice) {
        guard !micPriority.list.contains(where: { $0.uid == d.uid }) else { return }
        micPriority.list.append(MicPriorityEntry(uid: d.uid, name: d.name, symbol: d.symbol))
        micChanged()
    }

    func removeMicPriority(at i: Int) {
        guard micPriority.list.indices.contains(i) else { return }
        micPriority.list.remove(at: i)
        micChanged()
    }

    func moveMicPriority(_ i: Int, by delta: Int) {
        let j = i + delta
        guard micPriority.list.indices.contains(i), micPriority.list.indices.contains(j) else { return }
        micPriority.list.swapAt(i, j)
        micChanged()
    }


    // MARK: User actions

    func setting(_ key: String) -> MixerAppSetting { settings[key] ?? MixerAppSetting() }

    func setVolume(_ key: String, _ v: Float) {
        var s = setting(key)
        s.volume = max(0, min(3, v))
        if s.volume > 0.001 && s.muted { s.muted = false }
        update(key, s)
    }

    func toggleMute(_ key: String) {
        var s = setting(key)
        s.muted.toggle()
        update(key, s)
    }

    func setOutput(_ key: String, _ uid: String?) {
        var s = setting(key)
        s.outputUID = uid
        update(key, s)
    }

    func reset(_ key: String) { update(key, MixerAppSetting()) }

    func resetAll() {
        settings.removeAll()
        save()
        pushToEngine()
    }

    private func pushToEngine() { engine.update(settings: settings, output: outputBoost, allowed: permission != .denied) }

    private func askOnce() {
        guard permission != .granted && !permissionAsked else { return }
        permissionAsked = true
        permission = AudioCapturePermission.current()
        if permission == .unknown { requestPermission() }
    }

    private func update(_ key: String, _ s: MixerAppSetting) {
        if s.isDefault { settings.removeValue(forKey: key) } else { settings[key] = s }
        save()
        if !s.isDefault { askOnce() }
        // A pure volume change goes straight to the running route (no rebuild, no gap).
        pushToEngine()
    }

    func requestPermission() {
        AudioCapturePermission.request { ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = AppModel.shared.mixer
                    m.permission = ok ? .granted : AudioCapturePermission.current()
                    if m.permission == .unknown && ok { m.permission = .granted }
                    m.pushToEngine()
                }
            }
        }
    }

    func openPrivacySettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(u)
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(settings) { try? d.write(to: settingsFile, options: .atomic) }
    }

    // MARK: System output / input

    private func readMaster() {
        let dev = CAProp.defaultOutput
        guard dev != 0 else { return }
        let v: Float32? = CAProp.get(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, Float32(0))
            ?? CAProp.get(dev, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 1, Float32(0))
        let m: UInt32 = CAProp.get(dev, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, UInt32(0)) ?? 0
        let settable = CAProp.isSettable(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
            || CAProp.isSettable(dev, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 1)
        if let v, abs(v - masterVolume) > 0.002 { masterVolume = v }
        if (m != 0) != masterMuted { masterMuted = m != 0 }
        if settable != masterSettable { masterSettable = settable }
        readMicrophone()
    }

    private func readMicrophone() {
        let dev = CAProp.defaultInput
        guard dev != 0 else { return }
        let scope = kAudioObjectPropertyScopeInput
        let v: Float32? = CAProp.get(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, Float32(0))
            ?? CAProp.get(dev, kAudioDevicePropertyVolumeScalar, scope: scope, element: 1, Float32(0))
        let m: UInt32 = CAProp.get(dev, kAudioDevicePropertyMute, scope: scope, UInt32(0)) ?? 0
        let settable = CAProp.isSettable(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)
            || CAProp.isSettable(dev, kAudioDevicePropertyVolumeScalar, scope: scope, element: 1)
        if let v, abs(v - micVolume) > 0.002 { micVolume = v }
        if (m != 0) != micMuted { micMuted = m != 0 }
        if settable != micSettable { micSettable = settable }
    }

    // MARK: 0–300 % of the system output, 0–100 % of the system microphone

    /// How loud the output is in all: the device's own volume times ours. The volume keys change the first one.
    var outputLevel: Float { masterSettable ? masterVolume * max(1, outputBoost) : outputBoost }

    /// Up to 100 % the device does it itself, above that Lighthouse adds the rest (a device without a volume: everything).
    func setOutputLevel(_ v: Float) {
        let v = max(0, min(3, v)), boost = masterSettable ? max(1, v) : v
        if masterSettable { setMasterVolume(v) }
        guard boost != outputBoost else { return }
        outputBoost = boost
        guard !WT.isDemo else { return }
        UserDefaults.standard.set(boost, forKey: "mixerOutputBoost")
        if boost != 1 { askOnce() }
        pushToEngine()
    }

    /// The input's own level. macOS lets nobody raise what a microphone gives to other apps beyond that, short of a made-up
    /// microphone in its place, which the owner does not want (2026-12-28).
    func setMicVolume(_ v: Float) {
        let v = Float32(max(0, min(1, v))), scope = kAudioObjectPropertyScopeInput
        micVolume = v
        if v > 0, micMuted { setMicMuted(false) }
        guard !WT.isDemo else { return }
        let dev = CAProp.defaultInput
        if !CAProp.set(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, v) {
            CAProp.set(dev, kAudioDevicePropertyVolumeScalar, scope: scope, element: 1, v)
            CAProp.set(dev, kAudioDevicePropertyVolumeScalar, scope: scope, element: 2, v)
        }
    }

    /// A microphone without a mute switch is turned down to nothing, and back to where it was.
    func toggleMicMute() {
        if micMuted { setMicMuted(false) }
        else if !setMicMuted(true), micSettable {
            if micVolume < 0.001 { setMicVolume(micBeforeMute) } else { micBeforeMute = micVolume; setMicVolume(0) }
        }
    }
    @ObservationIgnored private var micBeforeMute: Float = 1

    @discardableResult
    private func setMicMuted(_ on: Bool) -> Bool {
        guard !WT.isDemo else { micMuted = on; return true }
        guard CAProp.set(CAProp.defaultInput, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput, UInt32(on ? 1 : 0)) else { return false }
        micMuted = on
        return true
    }

    func setMasterVolume(_ v: Float) {
        let dev = CAProp.defaultOutput
        let value = Float32(max(0, min(1, v)))
        masterVolume = value
        if !CAProp.set(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, value) {
            CAProp.set(dev, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 1, value)
            CAProp.set(dev, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 2, value)
        }
        if masterMuted && value > 0 { setMasterMuted(false) }
    }

    func setMasterMuted(_ on: Bool) {
        masterMuted = on
        CAProp.set(CAProp.defaultOutput, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, UInt32(on ? 1 : 0))
    }

    func setDefaultOutput(_ uid: String) {
        guard let d = outputs.first(where: { $0.uid == uid }) else { return }
        defaultOutputUID = uid
        CAProp.set(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, d.objectID)
        CAProp.set(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, d.objectID)
    }

    func setDefaultInput(_ uid: String) {
        guard let d = inputs.first(where: { $0.uid == uid }) else { return }
        // A hand-picked microphone stays until the next connect/disconnect.
        micEnforceUntil = .distantPast
        defaultInputUID = uid
        CAProp.set(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, d.objectID)
    }

    func outputName(_ uid: String?) -> String {
        let u = uid ?? defaultOutputUID
        return outputs.first { $0.uid == u }?.name ?? String(localized: "Default output")
    }

    // MARK: Level meters (only while a mixer view is on screen)

    func viewAppeared() {
        visibleCount += 1
        if WT.isDemo { return }   // made-up levels (DemoData)
        readMaster()
        startMeterTimer()
    }

    private func startMeterTimer() {
        guard meterTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / meterHz, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.mixer.tickMeters() }
        }
        RunLoop.main.add(t, forMode: .common)
        meterTimer = t
    }

    func viewDisappeared() {
        visibleCount = max(0, visibleCount - 1)
        if visibleCount == 0 {
            meterTimer?.invalidate()
            meterTimer = nil
            levels.removeAll()
        }
    }

    private var meterTick = 0
    private func tickMeters() {
        let peaks = engine.peaks()
        var next: [String: Float] = [:]
        for (k, p) in peaks {
            let old = levels[k] ?? 0
            next[k] = max(min(p, 1.2), old * 0.82)
        }
        if next != levels { levels = next }
        meterTick += 1
        if meterTick % 6 == 0 { readMaster() }
    }
}

/// Core Audio side of the mixer: everything runs on one serial queue (Core Audio calls can stall; never on main).
final class MixerEngine: @unchecked Sendable {
    struct Scan: Sendable {
        var apps: [MixerApp]
        var outputs: [MixerDevice]
        var inputs: [MixerDevice]
        var defaultOutputUID: String
        var defaultInputUID: String
        var errors: [String: String]
        var routed: Set<String>
        var paused: Bool
    }

    var onScan: (@Sendable (Scan) -> Void)?

    private let queue = DispatchQueue(label: "wt.mixer", qos: .userInitiated)
    private var settings: [String: MixerAppSetting] = [:]
    private var allowed = true
    /// Our part of the system output's volume (`AudioMixer.outputBoost`).
    private var output: Float = 1
    private var routes: [String: AppAudioRoute] = [:]
    private var errors: [String: String] = [:]
    /// Failed route signatures are not retried until something changes (no rebuild loop).
    private var failedSignatures: [String: String] = [:]
    private var watchedProcesses: Set<AudioObjectID> = []
    private var listener: AudioObjectPropertyListenerBlock?
    private var pending = false
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var idleSince: [String: Date] = [:]
    /// Last moment the screen's sound was seen being captured; the mixer stays paused for `shareHold` after it (a
    /// share may restart its capture, and the sound should not jump back and forth).
    private var sharedSeen: Date?
    private let shareHold: TimeInterval = 5
    private var paused = false
    private var pauseEnabled = true
    private let ownPid = getpid()
    private static let captureDaemon = "/usr/libexec/replayd"

    private var scanInterval: Double = 2

    func setPauseEnabled(_ on: Bool) {
        queue.async {
            guard on != self.pauseEnabled else { return }
            self.pauseEnabled = on
            if !on { self.sharedSeen = nil }
            self.schedule(delay: 0.03)
        }
    }

    func setScanInterval(_ s: Double) {
        queue.async {
            guard s != self.scanInterval else { return }
            self.scanInterval = s
            self.timer?.schedule(deadline: .now() + s, repeating: s)
        }
    }

    func start(settings: [String: MixerAppSetting], output: Float, allowed: Bool) {
        queue.async {
            self.stopped = false
            self.settings = settings
            self.output = output
            self.allowed = allowed
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.schedule(delay: 0.03) }
            self.listener = block
            let sys = AudioObjectID(kAudioObjectSystemObject)
            for sel in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                        kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
                var a = CAProp.addr(sel)
                AudioObjectAddPropertyListenerBlock(sys, &a, self.queue, block)
            }
            // Core Audio began anew: nothing we made is there any more.
            var again = CAProp.addr(kAudioHardwarePropertyServiceRestarted)
            AudioObjectAddPropertyListenerBlock(sys, &again, self.queue, self.restarted)
            // Safety net for anything the listeners miss (and the idle timers of routes).
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + self.scanInterval, repeating: self.scanInterval)
            t.setEventHandler { [weak self] in SelfMeter.measure("mixer") { self?.scan() } }
            t.resume()
            self.timer = t
            self.scan()
        }
    }

    /// New settings: a running route takes a volume change at once; the rest (new routes, devices) follows in a
    /// coalesced rescan, so dragging a slider does not rescan Core Audio for every step.
    func update(settings: [String: MixerAppSetting], output: Float, allowed: Bool) {
        queue.async {
            let structural = self.allowed != allowed || (self.output == 1) != (output == 1) || self.settings.keys != settings.keys
                || settings.contains { k, v in let o = self.settings[k]; return o?.muted != v.muted || o?.outputUID != v.outputUID }
            self.settings = settings
            self.output = output
            self.allowed = allowed
            for r in self.routes.values { r.setGains(r.sources.map(self.withGain)) }
            if structural { self.failedSignatures.removeAll() }
            self.schedule(delay: structural ? 0.03 : 0.25)
        }
    }

    func stopAll() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            if let listener {
                let sys = AudioObjectID(kAudioObjectSystemObject)
                for sel in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                            kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
                    var a = CAProp.addr(sel)
                    AudioObjectRemovePropertyListenerBlock(sys, &a, queue, listener)
                }
                for p in watchedProcesses {
                    for sel in [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput] {
                        var a = CAProp.addr(sel)
                        AudioObjectRemovePropertyListenerBlock(p, &a, queue, listener)
                    }
                }
            }
            var again = CAProp.addr(kAudioHardwarePropertyServiceRestarted)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &again, queue, restarted)
            listener = nil
            watchedProcesses.removeAll()
            for r in routes.values { r.teardown() }
            routes.removeAll()
        }
    }

    private lazy var restarted: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self else { return }
        for r in self.routes.values { r.teardown() }
        self.routes.removeAll()
        self.failedSignatures.removeAll()
        self.watchedProcesses.removeAll()
        self.schedule(delay: 0.5)
    }

    func peaks() -> [String: Float] {
        queue.sync {
            var out: [String: Float] = [:]
            for r in routes.values where r.running { for (k, p) in r.takePeaks() { out[k ?? AudioMixer.systemKey] = p } }
            // The system's level is that of the loudest thing on it.
            if routes[AudioMixer.systemKey] != nil { out[AudioMixer.systemKey] = out.values.max() }
            return out
        }
    }

    private func schedule(delay: Double = 0.03) {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pending = false
            SelfMeter.measure("mixer") { self?.scan() }
        }
    }

    // MARK: Scan + reconcile (queue)

    private struct Proc {
        let object: AudioObjectID
        let pid: Int32
        let running: Bool
    }

    private func scan() {
        guard !stopped else { return }
        let sys = AudioObjectID(kAudioObjectSystemObject)

        // Devices
        let defOut = CAProp.defaultOutput, defIn = CAProp.defaultInput
        var outputs: [MixerDevice] = [], inputs: [MixerDevice] = []
        var defOutUID = "", defInUID = ""
        for d in CAProp.objects(sys, kAudioHardwarePropertyDevices) {
            guard let uid = CAProp.string(d, kAudioDevicePropertyDeviceUID), !uid.hasPrefix("io.lighthouse.mixer") else { continue }
            let name = CAProp.string(d, kAudioObjectPropertyName) ?? String(localized: "Audio device")
            if name.hasPrefix("CADefaultDevice") { continue }
            let hidden: UInt32 = CAProp.get(d, kAudioDevicePropertyIsHidden, UInt32(0)) ?? 0
            if hidden != 0 { continue }
            let transport: UInt32 = CAProp.get(d, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
            let lower = name.lowercased()
            // Virtual camera/microphone drivers (Camo, PeerCam…) also publish an output side nobody listens to.
            let micOnly = lower.contains("microphone") || lower.contains("mikrofon") || lower.hasSuffix(" mic")
            if CAProp.channelCount(d, scope: kAudioObjectPropertyScopeOutput) > 0 && !micOnly {
                outputs.append(MixerDevice(uid: uid, objectID: d, name: name, transport: transport, isInput: false))
            }
            if CAProp.channelCount(d, scope: kAudioObjectPropertyScopeInput) > 0 {
                inputs.append(MixerDevice(uid: uid, objectID: d, name: name, transport: transport, isInput: true))
            }
            if d == defOut { defOutUID = uid }
            if d == defIn { defInUID = uid }
        }

        // Processes → apps
        var procs: [Proc] = []
        var shared = false
        for p in CAProp.objects(sys, kAudioHardwarePropertyProcessObjectList) {
            guard let pid: pid_t = CAProp.get(p, kAudioProcessPropertyPID, pid_t(0)), pid > 0, pid != ownPid else { continue }
            let run: UInt32 = CAProp.get(p, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
            // A screen capture with sound (ScreenCaptureKit) shows only macOS's replayd as recording, never the app that
            // asked for it; a microphone (a call) shows the app itself and does not count. Measured 2026-12-20 with a
            // Discord voice call and screen share. Lighthouse Replay takes its sound directly, so it is not seen here.
            if CAProp.get(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0 != 0,
               IdentityCache.shared.identity(pid: pid).path == Self.captureDaemon { shared = true }
            procs.append(Proc(object: p, pid: pid, running: run != 0))
            if !watchedProcesses.contains(p), let listener {
                var a = CAProp.addr(kAudioProcessPropertyIsRunningOutput)
                if AudioObjectAddPropertyListenerBlock(p, &a, queue, listener) == noErr { watchedProcesses.insert(p) }
                var b = CAProp.addr(kAudioProcessPropertyIsRunningInput)
                AudioObjectAddPropertyListenerBlock(p, &b, queue, listener)
            }
        }
        let alive = Set(procs.map(\.object))
        watchedProcesses.formIntersection(alive)

        var grouped: [String: (name: String, path: String?, objs: [AudioObjectID], pids: [Int32], playing: Bool, system: Bool)] = [:]
        for p in procs {
            let ident = IdentityCache.shared.identity(pid: p.pid)
            // Lighthouse and its own services (Replay) are never mixed.
            if ident.groupPath == Bundle.main.bundlePath || (ident.bundleID ?? "").hasPrefix("io.lighthouse.") { continue }
            var g = grouped[ident.groupKey] ?? (ident.groupName, ident.groupPath, [], [], false, ident.isAppleSystem && ident.appBundlePath == nil)
            g.objs.append(p.object)
            g.pids.append(p.pid)
            g.playing = g.playing || p.running
            grouped[ident.groupKey] = g
        }
        let apps = grouped.map { k, g in
            MixerApp(key: k, name: g.name, path: g.path, processObjects: g.objs.sorted(), pids: g.pids.sorted(), playing: g.playing,
                     isSystem: g.system)
        }

        reconcile(apps: apps, outputs: outputs, defaultOutput: defOut, defaultUID: defOutUID, anyPlaying: procs.contains(where: \.running), shared: shared)
        onScan?(Scan(apps: apps, outputs: outputs, inputs: inputs, defaultOutputUID: defOutUID, defaultInputUID: defInUID,
                     errors: errors, routed: Set(routes.filter { $0.value.running || $0.value.muteOnly }.keys),
                     paused: paused))
    }

    /// The gain a source has now; on the boosted system output that is the app's own times ours.
    private func withGain(_ s: AppAudioRoute.Source) -> AppAudioRoute.Source {
        var s = s
        let own = s.key.flatMap { settings[$0]?.volume } ?? 1
        s.gain = s.onSystem ? own * systemGain : own
        return s
    }
    /// An output with a volume of its own does everything up to 100 % itself.
    private var systemGain: Float { outputHasVolume ? max(1, output) : output }
    private var outputHasVolume = true

    private func reconcile(apps: [MixerApp], outputs: [MixerDevice], defaultOutput: AudioObjectID, defaultUID: String, anyPlaying: Bool, shared: Bool) {
        let byKey = Dictionary(uniqueKeysWithValues: apps.map { ($0.key, $0) })
        let now = Date()
        if pauseEnabled && shared { sharedSeen = now }
        if let t = sharedSeen, now.timeIntervalSince(t) >= shareHold { sharedSeen = nil }
        // The screen's sound is captured (a share, a recording): it gets the apps' original sound before our mute, so
        // every copy we play would go in on top; the whole mixer steps aside until it ends.
        paused = sharedSeen != nil

        // What each route carries, and whether something of it plays.
        var wanted: [String: (sources: [AppAudioRoute.Source], device: String, mute: Bool, playing: Bool)] = [:]
        if allowed && !paused && !defaultUID.isEmpty {
            outputHasVolume = CAProp.isSettable(defaultOutput, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
                || CAProp.isSettable(defaultOutput, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: 1)
            let own = ownProcess
            let boosted = abs(systemGain - 1) >= 0.005 && own != nil
            var together: [AppAudioRoute.Source] = [], apart: [AudioObjectID] = []
            for (key, s) in settings.sorted(by: { $0.key < $1.key }) where !s.isDefault {
                guard let app = byKey[key], !app.processObjects.isEmpty else { continue }
                let routedUID = s.outputUID.flatMap { u in outputs.contains { $0.uid == u } ? u : nil }
                let device = routedUID ?? defaultUID
                // Full volume on the system output needs nothing.
                if !s.muted && abs(s.volume - 1) < 0.005 && device == defaultUID { continue }
                apart += app.processObjects
                let onSystem = boosted && !s.muted && device == defaultUID && together.count < Int(BlendTaps) - 1
                let source = withGain(.init(key: key, processObjects: app.processObjects, gain: 1, onSystem: onSystem))
                if onSystem { together.append(source) } else { wanted[key] = ([source], device, s.muted, app.playing) }
            }
            if boosted, let own {
                // Never our own copies: they would come back louder each time.
                let rest = withGain(.init(key: nil, processObjects: (apart + [own]).sorted(), gain: 1, onSystem: true))
                wanted[AudioMixer.systemKey] = ([rest] + together, defaultUID, false, anyPlaying)
            }
        }

        // Old routes go first: two of them must not play the same app.
        for (key, r) in routes where wanted[key].map({ AppAudioRoute.signature($0.sources, deviceUID: $0.device, muteOnly: $0.mute) }) != r.signature {
            r.teardown()
            routes.removeValue(forKey: key)
            idleSince.removeValue(forKey: key)
        }
        for key in errors.keys where wanted[key] == nil { errors.removeValue(forKey: key) }
        for (key, w) in wanted {
            if let r = routes[key] {
                r.setGains(w.sources)
            } else {
                let signature = AppAudioRoute.signature(w.sources, deviceUID: w.device, muteOnly: w.mute)
                guard failedSignatures[key] != signature else { continue }
                do {
                    routes[key] = try AppAudioRoute(sources: w.sources, deviceUID: w.device, muteOnly: w.mute)
                    errors.removeValue(forKey: key)
                    failedSignatures.removeValue(forKey: key)
                } catch {
                    errors[key] = "\(error)"
                    failedSignatures[key] = signature
                    continue
                }
            }
            // Copy only while something plays; stop 3 s after it goes quiet (pauses between tracks keep running).
            guard let r = routes[key] else { continue }
            if w.playing {
                idleSince.removeValue(forKey: key)
                r.setActive(true)
            } else if r.running {
                let since = idleSince[key] ?? now
                idleSince[key] = since
                if now.timeIntervalSince(since) > 3 { r.setActive(false) }
            }
        }
    }

    /// Core Audio's object for this program; nil until it has one, and then nothing is boosted.
    private var ownProcess: AudioObjectID? {
        var a = CAProp.addr(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = ownPid, object = AudioObjectID(0), size = UInt32(4)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return r == noErr && object != 0 ? object : nil
    }
}
