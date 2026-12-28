import Foundation
import AppKit
import LighthouseKit
import LighthouseReplayKit

/// What a tag on a module card shows.
enum CapabilityState { case granted, missing, info }

/// What removing a module does, shown before it happens.
struct ModuleRemovalPlan: Identifiable {
    var id: String { modules.map(\.rawValue).sorted().joined(separator: ",") }
    /// The module asked for plus every installed module that needs it.
    var modules: [LHModule]
    /// Things no remaining module needs any more: given back (services removed, permissions reset).
    var released: [ModuleCapability]
    var removesHelper: Bool { released.contains(.helper) }
    var removesReplay: Bool { released.contains(.replayService) }
}

extension AppModel {
    // MARK: Availability

    /// Overview, Self Control and the Assistant are the app itself; Activity is opened from Overview. Every other
    /// section is a module's.
    func isAvailable(_ s: AppSection) -> Bool {
        guard let m = LHModule(section: s) else { return true }
        return registry.contains(m)
    }

    func isInstalled(_ m: LHModule) -> Bool { registry.contains(m) }

    /// Rules reach the helper only while a module that makes them is installed: a removed module leaves no block behind.
    var effectivePolicy: NetPolicy { isInstalled(.network) ? rules.policy : NetPolicy() }

    // MARK: Capabilities

    func capabilityState(_ c: ModuleCapability) -> CapabilityState {
        if WT.isDemo { return c.kind == .info ? .info : (DemoData.missingCapabilities.contains(c) ? .missing : .granted) }
        let p = permissions
        switch c {
        case .fullDiskAccess: return p.fullDiskAccess == .granted ? .granted : .missing
        case .bluetooth: return p.bluetooth == .granted ? .granted : .missing
        case .systemAudio: return p.systemAudio == .granted ? .granted : .missing
        case .accessibility: return p.accessibility == .granted ? .granted : .missing
        case .helper: return helper.isConnected ? .granted : .missing
        case .helperDiskAccess: return installs.helperFullDiskAccess == true ? .granted : .missing
        case .dpiService:
            // Until the module starts its client, the service's files tell.
            guard isInstalled(.dpi) else { return FileManager.default.fileExists(atPath: DPI.plistPath) ? .granted : .missing }
            switch dpi.state { case .notInstalled, .installing: return .missing; default: return .granted }
        case .replayService:
            guard isInstalled(.replay) else { return FileManager.default.fileExists(atPath: Replay.plistURL.path) ? .granted : .missing }
            switch replay.state { case .notInstalled, .installing: return .missing; default: return .granted }
        case .replayScreen: return replay.isRunning && replay.status.screenPermission && replay.status.state != "noPermission" ? .granted : .missing
        case .replayMic: return replay.status.micPermission == "granted" ? .granted : .missing
        case .connectService:
            guard isInstalled(.connect) else { return FileManager.default.fileExists(atPath: Connect.plistURL.path) ? .granted : .missing }
            switch connect.state { case .notInstalled, .installing: return .missing; default: return .granted }
        case .connectAccess: return connect.isRunning && connect.status.accessibility ? .granted : .missing
        case .virtualization, .largeDisk: return .info
        }
    }

    /// Installed modules that need it.
    func modulesUsing(_ c: ModuleCapability) -> [LHModule] {
        registry.installedOrdered.filter { $0.needs.contains { $0.capability == c } }
    }

    /// Asks for it: the system prompt, the Settings pane or the service install (password).
    func grant(_ c: ModuleCapability) {
        guard !WT.isDemo else { return }
        switch c {
        case .fullDiskAccess: PermissionCenter.openSettings("fda")
        case .bluetooth:
            if permissions.bluetooth == .notDetermined { devices.requestBluetoothAccess() } else { PermissionCenter.openSettings("bluetooth") }
        case .systemAudio:
            if AudioCapturePermission.current() == .denied { mixer.openPrivacySettings() } else { mixer.requestPermission() }
        case .accessibility: wheel.requestPermission()
        case .helper: Task { _ = await helper.install() }
        case .helperDiskAccess: installs.openFullDiskAccessSettings()
        case .dpiService: Task { _ = await dpi.install() }
        case .replayService: Task { _ = await replay.install() }
        case .replayScreen, .replayMic:
            if replay.isRunning { replay.requestPermissions() } else { section = .replay }
        case .connectService: Task { await connect.install() }
        case .connectAccess: connect.send(.permission)
        case .virtualization, .largeDisk: break
        }
    }

    /// Permissions and services Lighthouse still holds although no installed module needs them (a reset that macOS
    /// refused, or a copy that had them before modules). Shown in the permission wallet with a way to give them back.
    var unusedCapabilities: [ModuleCapability] {
        guard !WT.isDemo else { return [] }
        let candidates: [ModuleCapability] = [.fullDiskAccess, .bluetooth, .systemAudio, .accessibility, .helper, .dpiService, .replayService, .connectService]
        return candidates.filter { capabilityState($0) == .granted && modulesUsing($0).isEmpty }
    }

    // MARK: Engines

    /// Starts what the module runs in the background. Safe to call twice.
    func startModule(_ m: LHModule) {
        guard !WT.isDemo else { return }
        defer { registry.started.insert(m) }
        switch m {
        case .network:
            if !selfControl.storedOff(.network) { network.start() }
            pushPolicy()
        case .performance: break   // its data (system, processes) also feeds Overview, so it always runs
        case .storage: break
        case .devices: if !selfControl.storedOff(.devices) { devices.start() }
        case .sound: if !selfControl.storedOff(.mixer) { mixer.start() }
        case .wheel: wheel.start()
        case .heat: heat.start()
        case .security:
            if registry.started.contains(.security) {
                if !selfControl.storedOff(.security) { security.resumeWatching() }
            } else {
                security.start()
                if selfControl.storedOff(.security) { security.pauseWatching() }
            }
            scheduleSecurityAudit()
        case .rules: pushPolicy()
        case .installs: installs.start()
        case .lab: break
        case .dpi: dpi.start()
        case .replay: replay.start()
        case .connect: connect.start()
        }
    }

    /// Stops what the module runs. Its settings and data stay, so adding it back continues where it left off.
    func stopModule(_ m: LHModule) {
        guard !WT.isDemo else { return }
        switch m {
        case .network: network.stop(); pushPolicy()
        case .devices: devices.stop()
        case .sound: mixer.stop()
        case .wheel: wheel.stop()
        case .heat: heat.stop()
        case .security: security.pauseWatching(); scheduleSecurityAudit()
        case .rules: pushPolicy()
        case .installs: installs.suspend()
        case .dpi: dpi.stop()
        case .replay: replay.stop()
        case .connect: connect.stop()
        case .performance, .storage, .lab: break
        }
    }

    func pushPolicy() {
        let p = effectivePolicy
        Task { if helper.isConnected { try? await helper.setPolicy(p) } }
    }

    // MARK: Add / remove

    /// Adds a module (and what it requires), starts it and opens it.
    func addModule(_ m: LHModule) {
        let all = ([m] + m.requires).filter { !registry.contains($0) }
        for x in all {
            registry.insert(x)
            startModule(x)
            // Needs no password and is on from the start.
            if x == .connect, !WT.isDemo { Task { await connect.install() } }
            log(.system, String(localized: "Module added: \(x.title)"), detail: String(localized: "Modules"), severity: 0)
        }
        if all.count > 1 {
            flash(String(localized: "\(m.title) was added together with \(m.requires.map(\.title).joined(separator: ", "))"))
        } else {
            flash(String(localized: "\(m.title) was added"))
        }
        permissions.refresh()
    }

    func removalPlan(_ m: LHModule) -> ModuleRemovalPlan { removalPlan([m]) }

    /// The modules asked for, every installed module that needs one of them, and what no remaining module needs.
    func removalPlan(_ ms: [LHModule]) -> ModuleRemovalPlan {
        var set = Set(ms)
        // Installed modules that need one being removed go too.
        var changed = true
        while changed {
            changed = false
            for x in registry.installed where !set.contains(x) && x.requires.contains(where: set.contains) {
                set.insert(x); changed = true
            }
        }
        let modules = LHModule.ordered.filter(set.contains)
        let remaining = registry.installed.subtracting(set)
        let leaving = Set(modules.flatMap { $0.needs.map(\.capability) })
        let still = Set(remaining.flatMap { $0.needs.map(\.capability) })
        let released = ModuleCapability.allCases.filter { leaving.contains($0) && !still.contains($0) && $0.kind != .info }
        return ModuleRemovalPlan(modules: modules, released: released)
    }

    /// Removes official and script modules and everything they left: stops them, removes the services no remaining
    /// module needs (helper, DPI, Replay), gives back permissions, deletes their settings, caches and logs, and empties
    /// their vault (what they recorded or saved) except the places in `keep`.
    func removeModules(_ plan: ModuleRemovalPlan, scripts: [UserModule] = [], keep: Set<String> = []) async {
        // DPI, Replay and Connect clients stay connected until their service is uninstalled (it is told to stop first).
        for m in plan.modules {
            registry.removing.insert(m)
            if ![.dpi, .replay, .connect].contains(m) { stopModule(m) }
        }
        if let s = LHModule(section: section), plan.modules.contains(s) { section = .overview }
        if section == .custom, let id = userModuleID, scripts.contains(where: { $0.id == id }) { section = .overview }
        defer { for m in plan.modules { registry.removing.remove(m) } }
        // Vault places are read before anything is removed (Replay's clip list goes with its service).
        let places = plan.modules.flatMap { ModuleFootprint.places($0) }
        if WT.isDemo {
            for m in plan.modules { registry.remove(m) }
            for m in scripts { userModules.removeFromList(m) }
            return
        }
        defer { for m in plan.modules where [.dpi, .replay, .connect].contains(m) { stopModule(m) } }
        for m in plan.modules {
            registry.remove(m)
            log(.system, String(localized: "Module removed: \(m.title)"), detail: String(localized: "Modules"), severity: 0)
        }
        for c in plan.released {
            switch c {
            case .dpiService: if dpi.state != .notInstalled { _ = await dpi.uninstall() }
            case .replayService: if replay.state != .notInstalled { await replay.uninstall(deleteRecordings: false) }
            case .connectService: if connect.state != .notInstalled { await connect.uninstall() }
            case .helper: if helper.isInstalled { _ = await helper.uninstall(keepInstallBackups: keep.contains("installs.reports")) }
            // Full Disk Access is kept: no app can ask for it again (the user would have to add Lighthouse by hand, and the
            // list also holds io.lighthouse.helper, easily turned on instead: 2026-12-21 after Remove All).
            // It shows under Permissions as held but unused, where the user can turn it off.
            case .bluetooth, .systemAudio, .accessibility: await releasePermission(c)
            default: break
            }
        }
        for p in places where !keep.contains(p.id) { await ModuleFootprint.delete(p) }
        if plan.modules.contains(.lab), (try? FileManager.default.contentsOfDirectory(atPath: Lab.dir.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: Lab.dir)
        }
        for m in plan.modules { await ModuleFootprint.removeLeftovers(m) }
        for m in scripts {
            userModules.remove(m, deleteData: !keep.contains("module:\(m.id).data"))
            log(.system, String(localized: "Module removed: \(m.name)"), detail: String(localized: "Modules"), severity: 0)
        }
        permissions.refresh()
    }

    /// Gives a macOS permission back (tccutil reset for Lighthouse only). macOS may refuse some (Full Disk Access);
    /// then it stays in the wallet's "not used" row with a button to System Settings.
    func releasePermission(_ c: ModuleCapability) async {
        let service: String
        switch c {
        case .fullDiskAccess: service = "SystemPolicyAllFiles"
        case .bluetooth: service = "BluetoothAlways"
        case .systemAudio: service = "AudioCapture"
        case .accessibility: service = "Accessibility"
        case .helper:
            if helper.isInstalled { _ = await helper.uninstall() }
            return
        case .dpiService: _ = await dpi.uninstall(); return
        case .replayService: await replay.uninstall(deleteRecordings: false); return
        case .connectService: await connect.uninstall(); return
        default: return
        }
        let id = WT.appBundleID
        let r = await Task.detached { Shell.runFull("/usr/bin/tccutil", ["reset", service, id], timeout: 20) }.value
        log(.system, String(localized: "Permission given back: \(c.title)"),
            detail: r.status == 0 ? String(localized: "No module uses it any more.") : String(localized: "macOS did not allow it: \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))"),
            severity: 0)
        try? await Task.sleep(nanoseconds: 800_000_000)
        permissions.refresh()
    }

    /// The Settings pane where the user can turn it off by hand.
    func openPermissionSettings(_ c: ModuleCapability) {
        switch c {
        case .fullDiskAccess: PermissionCenter.openSettings("fda")
        case .bluetooth: PermissionCenter.openSettings("bluetooth")
        case .systemAudio: mixer.openPrivacySettings()
        case .accessibility: PermissionCenter.openSettings("accessibility")
        default: break
        }
    }

    // MARK: Self Control

    /// The module a Self Control feature belongs to (nil: the app's own).
    func module(of f: SelfFeature) -> LHModule? {
        switch f {
        case .network: return .network
        case .security: return .security
        case .devices: return .devices
        case .mixer: return .sound
        case .wheel: return .wheel
        case .installs: return .installs
        case .storage: return .storage
        case .dpi: return .dpi
        case .replay: return .replay
        case .connect: return .connect
        case .lab: return .lab
        default: return nil
        }
    }

    /// A feature is listed when its module is installed, or when it still costs something.
    func featureShown(_ f: SelfFeature) -> Bool {
        if f == .modules { return !userModules.modules.isEmpty }
        if f == .helper { return helper.isConnected || !modulesUsing(.helper).isEmpty }
        guard let m = module(of: f) else { return true }
        if isInstalled(m) { return true }
        return (selfControl.rated[f]?.level ?? .none) > .none
    }
}
