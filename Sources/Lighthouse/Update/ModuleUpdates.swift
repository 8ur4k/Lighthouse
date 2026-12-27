import Foundation
import Observation
import LighthouseKit
import LighthouseReplayKit

/// Updates of the services ("modules") behind sections: the privileged helper (Network, Rules, Install Detective), the DPI
/// service and the Replay service. The sidebar only shows which sections have one; the yellow strip at the bottom left
/// installs all of them at once. The root services share one script, so the Mac password is asked once.
///
/// Safe against overlap: one run at a time, the app update waits while modules install (quitting mid-way could leave a
/// root service unloaded), and modules are not installed while the app update downloads/installs. A module that becomes
/// outdated during a run (e.g. the helper reconnects) simply shows up again afterwards.
@MainActor @Observable
final class ModuleUpdates {
    enum Module: String, CaseIterable, Identifiable {
        case helper, dpi, replay, connect
        var id: String { rawValue }

        var title: String {
            switch self {
            case .helper: return String(localized: "Helper service")
            case .dpi: return String(localized: "DPI Bypass service")
            case .replay: return String(localized: "Replay Buffer service")
            case .connect: return String(localized: "PharOS Connect service")
            }
        }

        /// The sections this module works for.
        var sections: [AppSection] {
            switch self {
            case .helper: return [.network, .rules, .installs]
            case .dpi: return [.dpi]
            case .replay: return [.replay]
            case .connect: return [.connect]
            }
        }

        /// The bundled build of this module; "Not Now" is remembered per build, so a newer one is offered again.
        var bundledBuild: String {
            switch self {
            case .helper: return "helper:\(WT.helperVersion).\(WT.helperBuild)"
            case .dpi: return "dpi:\(DPI.version).\(DPI.serviceBuild)"
            case .replay: return "replay:\(Replay.serviceBuild)"
            case .connect: return "connect:\(Connect.serviceBuild)"
            }
        }

        /// What the newest bundled build brings. Update this text whenever `WT.helperBuild`/`helperVersion`,
        /// `DPI.serviceBuild`, `Replay.serviceBuild` or `Connect.serviceBuild` is raised.
        var notes: String {
            switch self {
            case .helper:
                return String(localized: "The service runs under Lighthouse's own name; the old service of a copy from before is removed while installing.")
            case .dpi:
                return String(localized: "The DPI Bypass service runs under Lighthouse's own name; the old one is removed while installing.")
            case .replay:
                return String(localized: "The default shortcut for saving a clip is now ⌘0.")
            case .connect:
                return String(localized: "Files dragged across keep their picture, are let go when you let go, and can be dragged back; the windows stay where they are.")
            }
        }
    }

    private(set) var running = false
    private(set) var current: Module?
    private(set) var lastError: String?
    private(set) var lastDone: Date?
    /// Modules the strip has just updated: a "what's new" sheet shows what they bring.
    var justUpdated: UpdatedModules?

    private var app: AppModel { AppModel.shared }

    /// "Not Now": module builds the user put off. The yellow strip, the in-section strip and the sidebar marks hide;
    /// a small mark under the version stays. A module with a newer build counts as pending again.
    private(set) var dismissedBuilds = WT.isDemo ? [] : Set(UserDefaults.standard.stringArray(forKey: "moduleUpdatesDismissed") ?? [])
    var visiblePending: [Module] { pending.filter { !dismissedBuilds.contains($0.bundledBuild) } }
    var isDismissed: Bool { !pending.isEmpty && visiblePending.isEmpty }
    /// Show the strips and sidebar marks again for the modules put off (Settings › Updates).
    func undismiss() {
        dismissedBuilds = []
        if !WT.isDemo { UserDefaults.standard.removeObject(forKey: "moduleUpdatesDismissed") }
    }
    func dismiss() {
        dismissedBuilds.formUnion(pending.map(\.bundledBuild))
        if !WT.isDemo { UserDefaults.standard.set(Array(dismissedBuilds), forKey: "moduleUpdatesDismissed") }
    }

    /// Modules with a newer build in this app or too old to work with it. Only installed (or disabled) services count.
    var pending: [Module] {
        var out: [Module] = []
        let h = app.helper
        if h.isInstalled && (h.status == .outdated || h.helperImprovementAvailable) { out.append(.helper) }
        let d = app.dpi
        if d.state == .outdated || d.updateAvailable { out.append(.dpi) }
        let r = app.replay
        if r.state == .outdated || r.updateAvailable { out.append(.replay) }
        if app.connect.updateAvailable { out.append(.connect) }
        return out
    }

    /// Required (the section does not fully work until it is updated) rather than an improvement.
    func isRequired(_ m: Module) -> Bool {
        switch m {
        case .helper: return app.helper.status == .outdated
        case .dpi: return app.dpi.state == .outdated
        case .replay: return app.replay.state == .outdated
        case .connect: return false
        }
    }

    /// The module behind a section that should be shown there (sidebar mark, strip at the top of the section).
    func module(for section: AppSection) -> Module? {
        visiblePending.first { $0.sections.contains(section) } ?? (running && current?.sections.contains(section) == true ? current : nil)
    }

    var appUpdateBusy: Bool {
        switch app.updater.state {
        case .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    /// Some service is being installed, by this strip or from its own screen (Settings, DPI, Replay).
    var anyBusy: Bool {
        running || app.helper.status == .installing || app.dpi.busy || app.replay.busy || app.connect.busy
    }

    var needsPassword: Bool { pending.contains { $0 == .helper || $0 == .dpi } }

    /// Installs every pending module: the root services through one administrator prompt, then the user's own agents.
    func installAll() {
        guard !anyBusy, !appUpdateBusy else { return }
        let list = pending
        guard !list.isEmpty else { return }
        running = true
        lastError = nil
        Task {
            defer { running = false; current = nil; lastDone = Date() }
            var errors: [String] = []

            // Root services: each part runs on its own; a failing one does not stop the others.
            var parts: [(Module, String)] = []
            if list.contains(.helper) {
                current = .helper
                if let s = await app.helper.prepareInstall() { parts.append((.helper, s)) } else { errors.append(String(localized: "The helper service could not be prepared")) }
            }
            if list.contains(.dpi) {
                current = .dpi
                if let s = await app.dpi.prepareInstall() { parts.append((.dpi, s)) }
                else { errors.append(app.dpi.actionError ?? String(localized: "The DPI service could not be prepared")) }
            }
            if !parts.isEmpty {
                current = parts.first?.0
                var script = "#!/bin/sh\n"
                for (m, s) in parts {
                    let b64 = Data(s.utf8).base64EncodedString()
                    script += "if ! /bin/echo \(b64) | /usr/bin/base64 -D | /bin/sh; then echo \"WTFAIL:\(m.rawValue)\" >&2; fi\n"
                }
                script += "exit 0\n"
                let names = parts.map(\.0.title).joined(separator: ", ")
                let result = await app.helper.runPrivilegedResult(
                    script: script, prompt: String(localized: "Lighthouse wants to update its modules: \(names)."))
                let cancelled = result.status != 0
                for (m, _) in parts {
                    current = m
                    let failed = cancelled || result.err.contains("WTFAIL:\(m.rawValue)")
                    switch m {
                    case .helper:
                        _ = await app.helper.finishInstall(status: failed ? (cancelled ? result.status : 1) : 0, err: result.err)
                    case .dpi:
                        _ = await app.dpi.finishInstall(ok: !failed)
                    case .replay, .connect: break
                    }
                    if failed && !cancelled { errors.append(String(localized: "\(m.title) could not be installed")) }
                }
                if cancelled {
                    errors.append(result.err.contains("-128") ? String(localized: "Update cancelled") : String(localized: "Administrator permission could not be obtained"))
                }
            }
            if list.contains(.replay) {
                current = .replay
                if !(await app.replay.install()) { errors.append(app.replay.actionError ?? String(localized: "The Replay service could not be installed")) }
            }
            if list.contains(.connect) {
                current = .connect
                if !(await app.connect.install()) { errors.append(app.connect.actionError ?? String(localized: "The PharOS Connect service could not be installed")) }
            }
            lastError = errors.isEmpty ? nil : errors.joined(separator: " · ")
            if errors.isEmpty {
                app.log(.update, String(localized: "Modules updated"), detail: list.map(\.title).joined(separator: ", "), severity: 0)
                justUpdated = UpdatedModules(modules: list)
            }
        }
    }
}
