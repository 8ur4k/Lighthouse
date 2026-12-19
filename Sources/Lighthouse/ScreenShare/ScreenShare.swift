import Foundation
import CoreAudio
import Observation
import LighthouseReplayKit

/// Screen Share mode (section "Screen Share"): the Replay service shows a "Lighthouse Screen Share" window outside
/// every display with the censored screen and its own sound mix (see `StreamHost` in the service). This side turns it
/// on/off and mutes the service's process to the speakers with a `.muted` process tap; only after that does the
/// service play the mix, so the user never hears it. The mode is never stored: it starts off with every launch, and
/// the service ends it when this app's connection closes (the tap goes with the app).
@MainActor
@Observable
final class ScreenShare {
    /// Replay service build that has Screen Share.
    static let serviceBuild = 15

    var wanted = false
    var error: String?
    var busy = false

    @ObservationIgnored private var muteRoute: AppAudioRoute?
    @ObservationIgnored private var mutedPID: Int32 = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var offSince: Date?

    private var replay: ReplayClient { AppModel.shared.replay }

    var serviceReady: Bool { replay.isRunning && replay.installedBuild >= Self.serviceBuild }
    var isOn: Bool { wanted && replay.isRunning && replay.status.streamOn }
    var soundReady: Bool { isOn && replay.status.streamAudio }

    func setOn(_ on: Bool) {
        guard !WT.isDemo else { wanted = on; return }
        error = nil
        if on {
            guard serviceReady else { return }
            if AppModel.shared.mixer.permission != .granted {
                AppModel.shared.mixer.permission = AudioCapturePermission.current()
                if AppModel.shared.mixer.permission == .unknown { AppModel.shared.mixer.requestPermission() }
            }
        }
        wanted = on
        busy = true
        offSince = nil
        Task {
            do {
                let r = try await replay.request(ReplayCmd.stream, ["on": .bool(on)])
                replay.applyStatus(r)
            } catch {
                self.error = String(localized: "Screen Share could not be switched: \(error.localizedDescription)")
                if on { self.wanted = false }
            }
            self.busy = false
            self.tick()
        }
        if on { startTimer() } else { finish() }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { AppModel.shared.screenShare.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        muteRoute?.teardown()
        muteRoute = nil
        mutedPID = 0
    }

    /// Keeps the mute tap on the service's process and tells the service when its sound may play.
    private func tick() {
        guard wanted, !busy else { return }
        let st = replay.status
        // The service ended the mode (restarted, reconnected, quit): it stays off until turned on again.
        guard replay.isRunning, st.streamOn else {
            let since = offSince ?? Date()
            offSince = since
            if Date().timeIntervalSince(since) > 4 {
                wanted = false
                finish()
            }
            return
        }
        offSince = nil
        if muteRoute != nil, mutedPID == st.pid {
            if !st.streamAudio { allowSound(true) }
            return
        }
        muteRoute?.teardown()
        muteRoute = nil
        guard st.pid > 0, let obj = Self.processObject(st.pid) else { return }   // its audio starts a moment later
        do {
            muteRoute = try AppAudioRoute(key: "screenShare", processObjects: [obj], deviceUID: "", gain: 1, muteOnly: true)
            mutedPID = st.pid
            error = nil
            allowSound(true)
        } catch {
            self.error = String(localized: "The share's sound could not be kept off your speakers, so no sound is sent: \(error.localizedDescription)")
        }
    }

    private func allowSound(_ on: Bool) {
        Task {
            if let r = try? await replay.request(ReplayCmd.streamAudio, ["allowed": .bool(on)], timeout: 5) { replay.applyStatus(r) }
        }
    }

    static func processObject(_ pid: Int32) -> AudioObjectID? {
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return st == noErr && obj != kAudioObjectUnknown ? obj : nil
    }
}
