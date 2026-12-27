import Foundation
import LighthouseKit
import LighthouseReplayKit

/// Self Control's switches: turning features off/on and putting them into a mode. Every choice is remembered
/// (UserDefaults for the app's own features; DPI, Replay, MCP, update checks and Install Detective keep their own
/// setting where they always did), so it survives a restart of the app or the Mac.
extension AppModel {
    /// On, off, or nil when it cannot be switched right now (a service that is not installed or not running).
    func featureOn(_ f: SelfFeature) -> Bool? {
        if WT.isDemo { return f.canToggle ? !DemoData.selfOff.contains(f) : true }
        switch f {
        case .system: return system.isRunning
        case .processes: return processes.isRunning
        case .network: return network.isRunning
        case .security: return security.isWatching
        case .devices: return devices.isRunning
        case .mixer: return mixer.isRunning
        case .wheel: return wheel.config.enabled
        case .installs: return installs.autoDetect
        case .dpi: return dpi.state == .running && dpi.configLoaded ? dpi.config.enabled : nil
        case .replay: return replay.state == .running && replay.configLoaded ? replay.config.enabled : nil
        case .connect: return connect.isRunning ? connect.status.enabled : nil
        case .ai: return prefs.mcpEnabled
        case .updates: return prefs.autoCheckUpdates
        default: return true
        }
    }

    /// Why a switch is not available.
    func featureUnavailableReason(_ f: SelfFeature) -> String? {
        switch f {
        case .dpi where featureOn(.dpi) == nil:
            return dpi.state == .notInstalled ? String(localized: "Not installed.") : String(localized: "The service is not running: open its screen.")
        case .replay where featureOn(.replay) == nil:
            return replay.state == .notInstalled ? String(localized: "Not installed.") : String(localized: "The service is not running: open its screen.")
        case .connect where featureOn(.connect) == nil:
            return connect.state == .notInstalled ? String(localized: "Not installed.") : String(localized: "The service is not running: open its screen.")
        default: return nil
        }
    }

    func setFeature(_ f: SelfFeature, on: Bool) {
        if WT.isDemo { DemoData.setSelfFeature(f, on: on); return }
        switch f {
        case .system:
            selfControl.setStoredOff(f, !on)
            on ? system.start() : system.stop()
        case .processes:
            selfControl.setStoredOff(f, !on)
            on ? processes.start() : processes.stop()
        case .network:
            selfControl.setStoredOff(f, !on)
            on ? network.start() : network.stop()
        case .security:
            selfControl.setStoredOff(f, !on)
            on ? security.resumeWatching() : security.pauseWatching()
            scheduleSecurityAudit()
        case .devices:
            selfControl.setStoredOff(f, !on)
            on ? devices.start() : devices.stop()
        case .mixer:
            selfControl.setStoredOff(f, !on)
            on ? mixer.start() : mixer.stop()
        case .wheel:
            wheel.update { $0.enabled = on }
        case .installs:
            installs.autoDetect = on
        case .dpi:
            dpi.setEnabled(on)
        case .replay:
            replay.update { $0.enabled = on }
        case .connect:
            connect.send(.enable, on: on)
        case .ai:
            prefs.mcpEnabled = on
            on ? startAgentServer() : stopAgentServer()
        case .updates:
            prefs.autoCheckUpdates = on
            updater.setAutoCheck(on)
        default:
            return
        }
        log(.system, on ? String(localized: "\(f.title) turned on") : String(localized: "\(f.title) turned off"),
            detail: String(localized: "Self Control"), severity: 0)
    }

    func setFeatureMode(_ f: SelfFeature, _ m: LoadMode) {
        guard f.modes.contains(m) else { return }
        if WT.isDemo { DemoData.setSelfMode(f, m); return }
        let old = selfControl.mode(f)
        selfControl.setStoredMode(f, m)
        applyMode(f)
        if old != m { log(.system, String(localized: "\(f.title) → \(m.title)"), detail: String(localized: "Self Control"), severity: 0) }
    }

    /// One mode for every feature that has it (a feature without that mode keeps its own).
    func setAllModes(_ m: LoadMode) {
        for f in SelfFeature.allCases where f.modes.contains(m) { setFeatureMode(f, m) }
    }

    /// Puts the feature's current mode into effect.
    func applyMode(_ f: SelfFeature) {
        let i = selfControl.mode(f).rank
        switch f {
        case .interface: UIBeat.shared.setInterval([3, 2, 1, 0.5, 0.25][i])
        case .system: system.setInterval([5, 2, 1, 0.5, 0.25][i])
        case .processes: processes.setInterval([8, 4, 2, 1, 0.5][i])
        case .network: network.setNettopInterval([5, 2, 1, 1, 1][i])
        case .security: scheduleSecurityAudit()
        case .devices: devices.setScale([4, 2, 1, 0.5, 0.25][i])
        case .mixer: mixer.setLoad(scanInterval: [8, 4, 2, 1, 0.5][i], meterHz: [4, 8, 12, 24, 30][i])
        case .replay: applyReplayMode(selfControl.mode(.replay))
        case .selfControl: selfControl.reschedule()
        default: break
        }
    }

    /// The process audit runs on its own timer, as often as the security mode says (45 s = normal).
    func scheduleSecurityAudit() {
        selfControl.securityTimer?.invalidate()
        selfControl.securityTimer = nil
        guard featureOn(.security) == true else { return }
        let iv: TimeInterval = [300, 120, 45, 20, 10][selfControl.mode(.security).rank]
        let t = Timer(timeInterval: iv, repeats: true) { _ in
            MainActor.assumeIsolated {
                let app = AppModel.shared
                SelfMeter.measure("security") { app.security.auditProcesses(app.processes.processes) }
            }
        }
        t.tolerance = iv * 0.1
        RunLoop.main.add(t, forMode: .common)
        selfControl.securityTimer = t
    }

    /// Replay Buffer's modes are presets of its picture settings; NORMAL brings back the user's own ones (kept aside
    /// while another mode is on).
    private func applyReplayMode(_ m: LoadMode) {
        guard replay.configLoaded else { return }
        let c = replay.config
        if m == .normal {
            if let b = selfControl.settings.replayBaseline {
                replay.update { $0.resolution = b.resolution; $0.fps = b.fps; $0.quality = b.quality }
                selfControl.setReplayBaseline(nil)
            }
            return
        }
        if selfControl.settings.replayBaseline == nil {
            selfControl.setReplayBaseline(.init(resolution: c.resolution, fps: c.fps, quality: c.quality))
        }
        let (res, fps, q): (ReplayResolution, Int, ReplayQuality)
        switch m {
        case .lite: (res, fps, q) = (.p720, 30, .low)
        case .eco: (res, fps, q) = (.p1080, 30, .medium)
        case .ultra: (res, fps, q) = (.p1440, 60, .high)
        default: (res, fps, q) = (.native, 60, .ultra)
        }
        replay.update { $0.resolution = res; $0.fps = fps; $0.quality = q }
    }
}
