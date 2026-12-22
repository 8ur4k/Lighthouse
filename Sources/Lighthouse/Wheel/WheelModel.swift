import AppKit
import LighthouseKit

/// The Mouse Wheel module: settings (`wheel.json`), the Accessibility permission and the event tap's life.
@MainActor
@Observable
final class WheelModel {
    private(set) var config = WheelConfig()
    /// Accessibility permission; macOS allows changing events only with it.
    var permitted = true
    /// The tap is in place and correcting.
    var active = false
    /// The last wheel movement and how many were seen while the screen is open ("Try it").
    var last: WheelNotch?
    var seen = 0

    @ObservationIgnored private let tap = WheelTap()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var asked = false

    static var file: URL { WT.userDataDir.appendingPathComponent("wheel.json") }

    // MARK: Life

    func start() {
        guard !started else { return }
        started = true
        config = (try? JSONDecoder().decode(WheelConfig.self, from: Data(contentsOf: Self.file))) ?? WheelConfig()
        tap.update(config)
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tap.forgetProcesses() }
            })
        }
        check()
        // macOS tells nobody when the permission is given or taken away.
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate(); timer = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers = []
        tap.stop()
        if active { active = false }
    }

    /// Puts the tap in place or takes it down, as the switch and the permission say.
    func check() {
        guard started else { return }
        let ok = AXIsProcessTrusted()
        if permitted != ok {
            permitted = ok
            AppModel.shared.permissions.refresh()
        }
        if config.enabled && ok {
            if !tap.isRunning { _ = tap.start() }
        } else if tap.isRunning {
            tap.stop()
        }
        if active != tap.isRunning { active = tap.isRunning }
    }

    // MARK: Permission

    /// The first time macOS asks (which also puts Lighthouse into the list); after that the Settings pane opens.
    func requestPermission() {
        guard !WT.isDemo else { return }
        if asked {
            PermissionCenter.openSettings("accessibility")
        } else {
            asked = true
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
    }

    // MARK: Settings

    func update(_ change: (inout WheelConfig) -> Void) {
        var c = config
        change(&c)
        guard c != config else { return }
        config = c
        tap.update(c)
        guard !WT.isDemo else { active = c.enabled && permitted; return }
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: Self.file, options: .atomic) }
        check()
    }

    /// The list the current scope uses.
    var list: [WheelApp] { config.scope == .except ? config.except : config.only }

    func add(_ a: WheelApp) {
        guard !list.contains(where: { $0.key == a.key }) else { return }
        update { $0.scope == .except ? $0.except.append(a) : $0.only.append(a) }
    }

    func remove(_ a: WheelApp) {
        update { c in
            if c.scope == .except { c.except.removeAll { $0.key == a.key } } else { c.only.removeAll { $0.key == a.key } }
        }
    }

    /// Open apps that are not on the list yet; a game started by a launcher shows as its launcher.
    func addable() -> [WheelApp] {
        if WT.isDemo { return DemoData.wheelApps.filter { a in !list.contains { $0.key == a.key } } }
        var found: [String: WheelApp] = [:]
        for r in NSWorkspace.shared.runningApplications where r.activationPolicy == .regular {
            let id = IdentityCache.shared.identity(pid: r.processIdentifier)
            found[id.groupKey] = WheelApp(key: id.groupKey, name: id.groupName, bundleID: id.bundleID)
        }
        return found.values.filter { a in !list.contains { $0.key == a.key } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func chooseFromDisk() {
        guard !WT.isDemo else { return }
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        p.prompt = String(localized: "Add")
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            let info = IdentityCache.shared.appInfo(bundlePath: u.path)
            add(WheelApp(key: u.path, name: info.name, bundleID: info.id))
        }
    }

    // MARK: Try it

    func viewAppeared() {
        guard !WT.isDemo else { return }
        last = nil; seen = 0
        tap.observe { n in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.wheel.noticed(n) } }
        }
        check()
    }

    func viewDisappeared() { tap.observe(nil) }

    private func noticed(_ n: WheelNotch) { last = n; seen += 1 }
}
