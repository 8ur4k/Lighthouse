import Foundation
import AppKit
import CoreAudio
import AudioToolbox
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

/// Which apps that record sound pause the whole mixer (Sound screen). There is no "off": a mixed copy always goes into
/// whole-screen shares on top of the app's original sound (captures get it before the mute), so the mixer steps aside.
enum MixerPauseMode: String, Codable, Sendable { case any, only, except }

struct MixerPauseApp: Codable, Hashable, Identifiable, Sendable {
    var id: String { key }
    /// App bundle path (the mixer's app key).
    var key: String
    var name: String
}

struct MixerPauseRule: Codable, Equatable, Sendable {
    var mode: MixerPauseMode = .any
    var only: [MixerPauseApp] = []
    var except: [MixerPauseApp] = []

    var activeList: [MixerPauseApp] { mode == .only ? only : mode == .except ? except : [] }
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
    /// One of its processes records sound (microphone, or system audio where Core Audio reports it): a call, a stream.
    var recording = false
}

/// Per-app volume (0–300 %), mute and output device, on top of Core Audio process taps (see `AppAudioRoute`).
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
    var routeErrors: [String: String] = [:]
    /// Keys of apps whose sound currently goes through Lighthouse.
    var routedKeys: Set<String> = []
    /// Names of the apps whose recording pauses the whole mixer right now (empty = not paused); every app plays by
    /// itself until 10 s after the last of them stops.
    var pausedBy: [String] = []
    var pauseRule = MixerPauseRule()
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
    @ObservationIgnored private var pauseFile: URL { WT.userDataDir.appendingPathComponent("mixer-pause.json") }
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
        if let d = try? Data(contentsOf: pauseFile), let r = try? JSONDecoder().decode(MixerPauseRule.self, from: d) {
            pauseRule = r
        }
        engine.setPauseRule(pauseRule)
        engine.start(settings: settings, allowed: permission != .denied)
        // Asks once at start only when the user already set something up (an earlier install had it granted).
        if permission == .unknown && settings.values.contains(where: { !$0.isDefault }) { requestPermission() }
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
        if pausedBy != scan.pausedBy { pausedBy = scan.pausedBy }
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

    // MARK: Pause while an app records

    func setPauseRule(_ r: MixerPauseRule) {
        guard r != pauseRule else { return }
        pauseRule = r
        try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(r) { try? d.write(to: pauseFile, options: .atomic) }
        engine.setPauseRule(r)
    }

    func setPauseMode(_ m: MixerPauseMode) {
        var r = pauseRule
        r.mode = m
        setPauseRule(r)
    }

    /// Adds an app to the list of the current mode (only / except).
    func addPauseApp(_ a: MixerPauseApp) {
        var r = pauseRule
        switch r.mode {
        case .only: if !r.only.contains(where: { $0.key == a.key }) { r.only.append(a) }
        case .except: if !r.except.contains(where: { $0.key == a.key }) { r.except.append(a) }
        case .any: return
        }
        setPauseRule(r)
    }

    func removePauseApp(_ key: String) {
        var r = pauseRule
        switch r.mode {
        case .only: r.only.removeAll { $0.key == key }
        case .except: r.except.removeAll { $0.key == key }
        case .any: return
        }
        setPauseRule(r)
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
        engine.update(settings: settings, allowed: permission != .denied)
    }

    private func update(_ key: String, _ s: MixerAppSetting) {
        if s.isDefault { settings.removeValue(forKey: key) } else { settings[key] = s }
        save()
        if !s.isDefault && permission != .granted && !permissionAsked {
            permissionAsked = true
            permission = AudioCapturePermission.current()
            if permission == .unknown { requestPermission() }
        }
        // A pure volume change goes straight to the running route (no rebuild, no gap).
        engine.update(settings: settings, allowed: permission != .denied)
    }

    func requestPermission() {
        AudioCapturePermission.request { ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let m = AppModel.shared.mixer
                    m.permission = ok ? .granted : AudioCapturePermission.current()
                    if m.permission == .unknown && ok { m.permission = .granted }
                    m.engine.update(settings: m.settings, allowed: m.permission != .denied)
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
        var pausedBy: [String]
    }

    var onScan: (@Sendable (Scan) -> Void)?

    private let queue = DispatchQueue(label: "wt.mixer", qos: .userInitiated)
    private var settings: [String: MixerAppSetting] = [:]
    private var allowed = true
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
    /// Last moment each pausing app was seen recording; the mixer stays paused for `recordingHold` after it (a call
    /// app may stop and restart its input, e.g. on mute, and the sound should not jump back and forth).
    private var recordingSeen: [String: Date] = [:]
    private var recordingNames: [String: String] = [:]
    private let recordingHold: TimeInterval = 10
    private var pausedBy: [String] = []
    private var pauseMode: MixerPauseMode = .any
    private var pauseKeys: Set<String> = []
    private let ownPid = getpid()

    private var scanInterval: Double = 2

    func setPauseRule(_ r: MixerPauseRule) {
        let mode = r.mode, keys = Set(r.activeList.map(\.key))
        queue.async {
            guard mode != self.pauseMode || keys != self.pauseKeys else { return }
            self.pauseMode = mode
            self.pauseKeys = keys
            // Only apps that match the new rule keep the mixer paused.
            self.recordingSeen.removeAll()
            self.schedule(delay: 0.03)
        }
    }

    private func pauses(_ a: MixerApp) -> Bool {
        // macOS's own background processes (Siri listening, the screen-capture daemon…) never count.
        guard a.recording, !a.isSystem else { return false }
        switch pauseMode {
        case .any: return true
        case .only: return pauseKeys.contains(a.key)
        case .except: return !pauseKeys.contains(a.key)
        }
    }

    func setScanInterval(_ s: Double) {
        queue.async {
            guard s != self.scanInterval else { return }
            self.scanInterval = s
            self.timer?.schedule(deadline: .now() + s, repeating: s)
        }
    }

    func start(settings: [String: MixerAppSetting], allowed: Bool) {
        queue.async {
            self.stopped = false
            self.settings = settings
            self.allowed = allowed
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.schedule(delay: 0.03) }
            self.listener = block
            let sys = AudioObjectID(kAudioObjectSystemObject)
            for sel in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                        kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
                var a = CAProp.addr(sel)
                AudioObjectAddPropertyListenerBlock(sys, &a, self.queue, block)
            }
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
    func update(settings: [String: MixerAppSetting], allowed: Bool) {
        queue.async {
            let structural = self.allowed != allowed || self.settings.keys != settings.keys
                || settings.contains { k, v in let o = self.settings[k]; return o?.muted != v.muted || o?.outputUID != v.outputUID }
            self.settings = settings
            self.allowed = allowed
            for (k, r) in self.routes { if let s = settings[k] { r.gain = s.volume } }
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
            listener = nil
            watchedProcesses.removeAll()
            for r in routes.values { r.teardown() }
            routes.removeAll()
        }
    }

    func peaks() -> [String: Float] {
        queue.sync {
            var out: [String: Float] = [:]
            for (k, r) in routes where r.running { out[k] = r.takePeak() }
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
        let recording: Bool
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
        for p in CAProp.objects(sys, kAudioHardwarePropertyProcessObjectList) {
            guard let pid: pid_t = CAProp.get(p, kAudioProcessPropertyPID, pid_t(0)), pid > 0, pid != ownPid else { continue }
            let run: UInt32 = CAProp.get(p, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
            let rec: UInt32 = CAProp.get(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0
            procs.append(Proc(object: p, pid: pid, running: run != 0, recording: rec != 0))
            if !watchedProcesses.contains(p), let listener {
                var a = CAProp.addr(kAudioProcessPropertyIsRunningOutput)
                if AudioObjectAddPropertyListenerBlock(p, &a, queue, listener) == noErr { watchedProcesses.insert(p) }
                var b = CAProp.addr(kAudioProcessPropertyIsRunningInput)
                AudioObjectAddPropertyListenerBlock(p, &b, queue, listener)
            }
        }
        let alive = Set(procs.map(\.object))
        watchedProcesses.formIntersection(alive)

        var grouped: [String: (name: String, path: String?, objs: [AudioObjectID], pids: [Int32], playing: Bool, system: Bool, recording: Bool)] = [:]
        for p in procs {
            let ident = IdentityCache.shared.identity(pid: p.pid)
            // Lighthouse and its own services (Replay) are never mixed.
            if ident.groupPath == Bundle.main.bundlePath || (ident.bundleID ?? "").hasPrefix("io.lighthouse.") { continue }
            var g = grouped[ident.groupKey] ?? (ident.groupName, ident.groupPath, [], [], false, ident.isAppleSystem && ident.appBundlePath == nil, false)
            g.objs.append(p.object)
            g.pids.append(p.pid)
            g.playing = g.playing || p.running
            g.recording = g.recording || p.recording
            grouped[ident.groupKey] = g
        }
        let apps = grouped.map { k, g in
            MixerApp(key: k, name: g.name, path: g.path, processObjects: g.objs.sorted(), pids: g.pids.sorted(), playing: g.playing,
                     isSystem: g.system, recording: g.recording)
        }

        reconcile(apps: apps, outputs: outputs, defaultUID: defOutUID)
        onScan?(Scan(apps: apps, outputs: outputs, inputs: inputs, defaultOutputUID: defOutUID, defaultInputUID: defInUID,
                     errors: errors, routed: Set(routes.filter { $0.value.running || $0.value.muteOnly }.keys),
                     pausedBy: pausedBy))
    }

    private func reconcile(apps: [MixerApp], outputs: [MixerDevice], defaultUID: String) {
        let byKey = Dictionary(uniqueKeysWithValues: apps.map { ($0.key, $0) })
        var wanted: Set<String> = []
        let now = Date()
        for a in apps where pauses(a) {
            recordingSeen[a.key] = now
            recordingNames[a.key] = a.name
        }
        recordingSeen = recordingSeen.filter { now.timeIntervalSince($0.value) < recordingHold }
        // An app records sound (a call, a screen share): every copy we play would go into a whole-screen share on top of
        // the apps' original sound (and a call app could not keep its own voices out), so the whole mixer steps aside.
        let paused = !recordingSeen.isEmpty
        pausedBy = recordingSeen.keys.compactMap { recordingNames[$0] }.sorted()
        if allowed && !paused && !defaultUID.isEmpty {
            for (key, s) in settings where !s.isDefault {
                guard let app = byKey[key], !app.processObjects.isEmpty else { continue }
                let routedUID = s.outputUID.flatMap { u in outputs.contains { $0.uid == u } ? u : nil }
                let device = routedUID ?? defaultUID
                // Full volume on the system output needs nothing.
                if !s.muted && abs(s.volume - 1) < 0.005 && device == defaultUID { continue }
                wanted.insert(key)
                let signature = "\(app.processObjects)|\(device)|\(s.muted)"
                if let r = routes[key], "\(r.processObjects)|\(r.deviceUID)|\(r.muteOnly)" == signature {
                    r.gain = s.volume
                } else {
                    if let old = routes.removeValue(forKey: key) { old.teardown() }
                    guard failedSignatures[key] != signature else { continue }
                    do {
                        routes[key] = try AppAudioRoute(key: key, processObjects: app.processObjects, deviceUID: device,
                                                        gain: s.volume, muteOnly: s.muted)
                        errors.removeValue(forKey: key)
                        failedSignatures.removeValue(forKey: key)
                    } catch {
                        errors[key] = "\(error)"
                        failedSignatures[key] = signature
                        continue
                    }
                }
                // Copy only while the app plays; stop 3 s after it goes quiet (pauses between tracks keep running).
                guard let r = routes[key] else { continue }
                if app.playing {
                    idleSince.removeValue(forKey: key)
                    r.setActive(true)
                } else if r.running {
                    let since = idleSince[key] ?? Date()
                    idleSince[key] = since
                    if Date().timeIntervalSince(since) > 3 { r.setActive(false) }
                }
            }
        }
        for key in routes.keys where !wanted.contains(key) {
            routes.removeValue(forKey: key)?.teardown()
            idleSince.removeValue(forKey: key)
        }
        for key in errors.keys where !wanted.contains(key) { errors.removeValue(forKey: key) }
    }
}
