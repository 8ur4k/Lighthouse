import Foundation
import SwiftUI
import AppKit

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case overview, network, performance, storage, devices, sound, wheel, heat, security, rules, activity, installs, lab, dpi, replay, connect, selfControl, assistant
    /// A script module (`AppModel.userModuleID` says which).
    case custom
    /// The Modules screen: add, remove and make modules (takes over the sidebar like the Assistant).
    case modules
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return String(localized: "Overview")
        case .network: return String(localized: "Network")
        case .performance: return String(localized: "Performance")
        case .storage: return String(localized: "Storage")
        case .devices: return String(localized: "Devices")
        case .sound: return String(localized: "Sound Mixer")
        case .wheel: return String(localized: "Mouse Wheel")
        case .heat: return String(localized: "Temperatures & Fans")
        case .installs: return String(localized: "Install Detective")
        case .lab: return String(localized: "Analysis Lab")
        case .security: return String(localized: "Security")
        case .rules: return String(localized: "Rules")
        case .activity: return String(localized: "Activity")
        case .dpi: return "DPI Bypass"
        case .replay: return "Replay Buffer"
        case .connect: return "PharOS Connect"
        case .selfControl: return String(localized: "Self Control")
        case .assistant: return String(localized: "Assistant")
        case .custom: return MainActor.assumeIsolated { AppModel.shared.userModules.module(AppModel.shared.userModuleID)?.name } ?? String(localized: "Module")
        case .modules: return String(localized: "Modules")
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "binoculars.fill"
        case .network: return "network"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .storage: return "internaldrive.fill"
        case .devices: return "cable.connector"
        case .sound: return "slider.vertical.3"
        case .wheel: return "computermouse.fill"
        case .heat: return "fan.fill"
        case .installs: return "shippingbox.and.arrow.backward.fill"
        case .lab: return "testtube.2"
        case .security: return "lock.shield.fill"
        case .rules: return "slider.horizontal.3"
        case .activity: return "clock.arrow.circlepath"
        case .dpi: return "globe.europe.africa.fill"
        case .replay: return "record.circle"
        case .connect: return "desktopcomputer.and.macbook"
        case .selfControl: return "waveform.path.ecg"
        case .assistant: return "sparkles"
        case .custom: return MainActor.assumeIsolated { AppModel.shared.userModules.module(AppModel.shared.userModuleID)?.symbol } ?? "puzzlepiece.fill"
        case .modules: return "puzzlepiece.extension.fill"
        }
    }
    var tint: Color {
        switch self {
        case .overview: return .teal
        case .network: return .blue
        case .performance: return .orange
        case .storage: return .purple
        case .devices: return .cyan
        case .sound: return .pink
        case .wheel: return .green
        case .heat: return .orange
        case .installs: return .brown
        case .lab: return .teal
        case .security: return .red
        case .rules: return .indigo
        case .activity: return .gray
        case .dpi: return .mint
        case .replay: return .red
        case .connect: return .pharos
        case .selfControl: return .cyan
        case .assistant: return .pink
        case .custom: return MainActor.assumeIsolated { AppModel.shared.userModules.module(AppModel.shared.userModuleID)?.manifest?.tint } ?? .wtAccent
        case .modules: return .wtAccent
        }
    }
}

enum NetworkTab: String, CaseIterable, Identifiable {
    case apps, connections, domains, history, listening, wifi, diagnostics, packets
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return String(localized: "Apps")
        case .connections: return String(localized: "Connections")
        case .domains: return String(localized: "Domains")
        case .history: return String(localized: "History")
        case .listening: return String(localized: "Listening Ports")
        case .wifi: return String(localized: "Wi‑Fi & VPN")
        case .diagnostics: return String(localized: "Diagnostics")
        case .packets: return String(localized: "Packets & DNS")
        }
    }
}

enum PerformanceTab: String, CaseIterable, Identifiable {
    case apps, processes, cpu, memory, gpu, energy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return String(localized: "Apps")
        case .processes: return String(localized: "All Processes")
        case .cpu: return String(localized: "CPU")
        case .memory: return String(localized: "Memory")
        case .gpu: return String(localized: "GPU")
        case .energy: return String(localized: "Energy & Battery")
        }
    }
}

enum SecurityTab: String, CaseIterable, Identifiable {
    case overview, startup, extensions, privacy, network, processes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return String(localized: "Status")
        case .startup: return String(localized: "Startup Items")
        case .extensions: return String(localized: "Extensions")
        case .privacy: return String(localized: "Privacy Permissions")
        case .network: return String(localized: "Network Security")
        case .processes: return String(localized: "Process Audit")
        }
    }
}

enum DevicesTab: String, CaseIterable, Identifiable {
    case bluetooth, radar, usb, audio, displays
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .radar: return String(localized: "Nearby Devices")
        case .usb: return String(localized: "USB & Disks")
        case .audio: return String(localized: "Sound, Microphone, Camera")
        case .displays: return String(localized: "Displays")
        }
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var symbol: String = "checkmark.circle.fill"
    var color: Color = .green
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let prefs = Preferences()
    let system = SystemMonitor()
    let processes = ProcessMonitor()
    let network = NetworkMonitor()
    let helper = HelperClient()
    let storage = StorageModel()
    let security = SecurityModel()
    let devices = DevicesModel()
    let rules = RulesStore()
    let activity = ActivityLog()
    let permissions = PermissionCenter()
    let ai = AIService()
    let agent = AgentCenter()
    let updater = UpdateManager()
    let modules = ModuleUpdates()
    let assistant = AssistantModel()
    let dpi = DPIClient()
    let replay = ReplayClient()
    let connect = ConnectClient()
    let mixer = AudioMixer()
    let wheel = WheelModel()
    let heat = HeatModel()
    let installs = InstallDetective()
    let lab = LabModel()
    let selfControl = SelfMonitor()
    /// Installed modules (Lighthouse 2.0): every section but Overview, Self Control and the Assistant.
    let registry = ModuleRegistry()
    /// Script modules (written by the user or someone else) and the one shown when `section == .custom`.
    let userModules = UserModuleStore()
    var userModuleID: String?
    /// The sidebar's module categories and the Modules screen's state.
    let moduleSidebar = ModuleSidebarLayout()
    let modulesUI = ModulesUI()

    var section: AppSection = .overview
    var networkTab: NetworkTab = .apps
    var performanceTab: PerformanceTab = .apps
    var securityTab: SecurityTab = .overview
    var devicesTab: DevicesTab = .bluetooth
    var selfControlTab: SelfControlTab = .features
    var selfControlOpen: Set<SelfFeature> = []
    var selectedNetApp: String?
    var selectedGroup: String?
    var selectedPID: Int32?
    var insights: [Insight] = []
    var dismissedInsights: Set<String> = []
    var health = HealthScore()
    private let launchedAt = Date()
    var toast: Toast?
    var showOnboarding = false
    /// A video/sound file played over the whole window (Storage details panel).
    var playingFile: PlayingFile?
    var started = false

    @ObservationIgnored var attentionNotified: Set<String> = []
    @ObservationIgnored private var cpuTracker = LoadTracker()
    @ObservationIgnored private var powerTracker = LoadTracker()
    @ObservationIgnored private var upTracker = LoadTracker()
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var notified: [String: Date] = [:]
    @ObservationIgnored var agentServer: AgentServer?
    @ObservationIgnored private var bypassLogged = Date.distantPast

    // MARK: Startup

    func start() {
        guard !started else { return }
        started = true
        UIBeat.shared.start()
        let fm = FileManager.default
        try? fm.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: AppPaths.quarantineDir, withIntermediateDirectories: true)

        registry.load(existingUser: prefs.onboardingDone)
        if WT.isDemo {
            DemoData.start(self); userModules.start()
            if CommandLine.arguments.contains("--demo-mcp") { startAgentServer() }   // MCP checks against the demo copy (its own socket)
            return
        }

        Notifier.shared.setUp()
        Notifier.shared.onOpen = { [weak self] key in self?.openFromNotification(key) }
        OwnThreads.rememberMainThread()
        // Self Control: modes first, then only the features left on.
        for f in SelfFeature.allCases where !f.modes.isEmpty && f != .replay { applyMode(f) }

        if !selfControl.storedOff(.system) { system.start() }
        processes.helper = helper
        if !selfControl.storedOff(.processes) { processes.start() }

        network.onNewApp = { [weak self] key, name in self?.newNetworkApp(key: key, name: name) }
        network.onSnapshot = { [weak self] snap in self?.networkSample(snap) }

        helper.onConnected = { [weak self] in
            guard let self else { return }
            Task {
                try? await self.helper.setPolicy(self.effectivePolicy)
                if self.helper.fsWatching || self.installs.isRecording { await self.helper.syncFS() }
            }
            self.heat.connected()
            self.log(.system, String(localized: "Helper service connected"), detail: String(localized: "Advanced monitoring and control features are on."), dedupe: "helper-up")
        }
        helper.start()
        dpi.onEvent = { [weak self] title, detail in self?.log(.network, title, detail: detail, severity: 1) }
        replay.onEvent = { [weak self] title, detail in self?.log(.system, title, detail: detail, severity: 0) }
        connect.onEvent = { [weak self] title, detail in self?.log(.system, title, detail: detail, severity: 0) }
        rules.onPolicyChange = { [weak self] _ in
            guard let self else { return }
            let p = self.effectivePolicy
            Task {
                do { try await self.helper.setPolicy(p) }
                catch { if self.helper.isConnected { self.flash(String(localized: "The rule could not be applied: \(error.localizedDescription)"), ok: false) } }
            }
        }

        storage.onEvent = { [weak self] k, t, d, s in self?.log(k, t, detail: d, severity: s) }
        storage.excluded = Set(prefs.excludedScanPaths)
        storage.refreshVolumes()

        security.onNewLaunchItem = { [weak self] item in
            guard let self else { return }
            self.log(.security, String(localized: "New startup item added: \(item.displayName)"), detail: item.executable, severity: item.riskLevel >= 1 ? 2 : 1)
            Notifier.shared.send(id: "launch-\(item.id)", title: String(localized: "New startup item"), body: String(localized: "\(item.displayName) added itself to run at startup. (\(item.riskTitle))"), cooldown: 0)
        }
        devices.onEvent = { [weak self] k, t, d, s in self?.log(k, t, detail: d, severity: s) }
        // Only installed modules run.
        for m in registry.installedOrdered { startModule(m) }

        permissions.refresh()
        ai.start()
        agent.aiBusy = { [weak self] in (self?.ai.busy ?? 0) > 0 }
        agent.onLog = { [weak self] actor, title, detail in self?.log(.ai, title, detail: detail, severity: 1, actor: actor) }
        agent.start()
        assistant.app = self
        assistant.load()
        if prefs.mcpEnabled { startAgentServer() }
        updater.onEvent = { [weak self] t, d in self?.log(.update, t, detail: d, severity: 1) }
        updater.start(auto: prefs.autoCheckUpdates)

        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.evaluate(); self?.notifyNewAttention() } })
        timers.append(Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.storage.refreshVolumes()
                self.permissions.refresh()
            }
        })
        selfControl.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isInstalled(.security) { self.security.auditProcesses(self.processes.processes) }
                self.evaluate()
            }
        }
        userModules.start()
        if !prefs.onboardingDone { showOnboarding = true }
        log(.system, String(localized: "Lighthouse started"), detail: String(localized: "Version \(UpdateManager.currentVersion) (\(UpdateManager.currentBuild))"), dedupe: "launch", seconds: 30)
    }

    func startAgentServer() {
        guard agentServer == nil else { return }
        let s = AgentServer(app: self)
        if s.start() { agentServer = s }
    }

    /// Writes pending usage data and closes the sockets. Safe to call more than once.
    func prepareForExit() {
        guard !exitPrepared else { return }
        exitPrepared = true
        network.stop()
        mixer.stop()
        wheel.stop()
        installs.prepareForExit()
        userModules.stopAll()
        agentServer?.stop()
    }
    @ObservationIgnored private var exitPrepared = false

    /// Quits even when AppKit refuses to (an open sheet makes `terminate` a no-op, just like ⌘Q): used for SIGTERM,
    /// the install script and in-app updates, which must not leave the old version running.
    func quitNow() {
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated { AppModel.shared.prepareForExit() }
            exit(0)
        }
    }

    func stopAgentServer() {
        agentServer?.stop()
        agentServer = nil
    }

    // MARK: Logging & toasts

    func log(_ kind: ActivityEvent.Kind, _ title: String, detail: String? = nil, severity: Int = 0, actor: String? = nil, dedupe: String? = nil, seconds: TimeInterval = 300) {
        activity.log(kind, title, detail: detail, severity: severity, actor: actor, dedupeKey: dedupe, dedupeSeconds: seconds)
    }

    func flash(_ text: String, ok: Bool = true) {
        withAnimation(.spring(duration: 0.35)) { toast = Toast(text: text, symbol: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", color: ok ? .green : .orange) }
        let id = toast?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            MainActor.assumeIsolated {
                if self?.toast?.id == id { withAnimation { self?.toast = nil } }
            }
        }
    }

    // MARK: Network callbacks

    private func newNetworkApp(key: String, name: String) {
        log(.network, String(localized: "\(name) connected to the internet for the first time"), detail: key, severity: 1)
        if prefs.notifyNewApps, rules.alertRules.contains(where: { $0.kind == .newNetworkApp && $0.enabled }) {
            Notifier.shared.send(id: "newapp-\(key)", title: String(localized: "New app connected to the internet"), body: String(localized: "\(name) made its first internet connection."), cooldown: 0)
        }
    }

    private func networkSample(_ snap: NetworkSnapshot) {
        var rates: [Int32: (Double, Double)] = [:]
        for f in snap.flows {
            let r = rates[f.pid] ?? (0, 0)
            rates[f.pid] = (r.0 + f.inRate, r.1 + f.outRate)
        }
        processes.netRates = rates
    }

    // MARK: Actions shared by UI and agents

    func runningApp(for group: AppGroup) -> NSRunningApplication? {
        if let p = group.path { return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == p } }
        if let b = group.bundleID { return NSRunningApplication.runningApplications(withBundleIdentifier: b).first }
        return nil
    }

    @discardableResult
    func quit(group: AppGroup, force: Bool, actor: String = "You") async -> String? {
        if group.pids.contains(where: { KnownProcesses.protectedNames.contains(IdentityCache.shared.identity(pid: $0).execName) }) {
            return String(localized: "\(group.name) is critical for macOS; quitting it could make the system unstable.")
        }
        if let app = runningApp(for: group) {
            let ok = force ? app.forceTerminate() : app.terminate()
            if ok {
                log(.process, (force ? String(localized: "\(group.name) was force quit") : String(localized: "\(group.name) was quit")), severity: 1, actor: actor)
                return nil
            }
        }
        var errors = 0
        for pid in group.pids {
            if let e = await signal(pid: pid, force ? SIGKILL : SIGTERM, actor: nil) { errors += 1; _ = e }
        }
        if errors == group.pids.count && errors > 0 { return String(localized: "\(group.name) could not be quit (permission may be needed).") }
        log(.process, (force ? String(localized: "\(group.name) was force quit") : String(localized: "\(group.name) was quit")), severity: 1, actor: actor)
        return nil
    }

    @discardableResult
    func signal(pid: Int32, _ sig: Int32, actor: String? = "You") async -> String? {
        let ident = IdentityCache.shared.identity(pid: pid)
        if pid <= 1 || KnownProcesses.protectedNames.contains(ident.execName) { return String(localized: "\(ident.displayName) is a protected system process.") }
        if kill(pid, sig) == 0 {
            if let actor { log(.process, "\(ident.displayName) (\(pid)) → \(signalName(sig))", severity: 1, actor: actor) }
            return nil
        }
        if errno == EPERM, helper.isConnected {
            do {
                try await helper.signal(pid: pid, signal: sig)
                if let actor { log(.process, "\(ident.displayName) (\(pid)) → \(signalName(sig))", detail: String(localized: "with administrator rights"), severity: 1, actor: actor) }
                return nil
            } catch { return error.localizedDescription }
        }
        return errno == EPERM ? String(localized: "This process belongs to another user (root); the helper service is needed.") : String(cString: strerror(errno))
    }

    func signalName(_ s: Int32) -> String {
        switch s {
        case SIGTERM: return String(localized: "quit")
        case SIGKILL: return String(localized: "force quit")
        case SIGSTOP: return String(localized: "pause")
        case SIGCONT: return String(localized: "resume")
        case SIGHUP: return String(localized: "reload")
        default: return String(localized: "signal \(s)")
        }
    }

    func setPriority(pid: Int32, nice: Int32, actor: String = "You") async -> String? {
        if setpriority(PRIO_PROCESS, id_t(pid), nice) == 0 {
            log(.process, String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) priority → \(nice)"), actor: actor)
            return nil
        }
        guard helper.isConnected else { return String(localized: "The helper service is needed to raise priority or change another user's process.") }
        do {
            _ = try await helper.request(HelperCmd.setPriority, ["pid": .number(Double(pid)), "nice": .number(Double(nice))])
            log(.process, String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) priority → \(nice)"), actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func setBackground(pid: Int32, on: Bool, actor: String = "You") async -> String? {
        let r = Shell.runFull("/usr/sbin/taskpolicy", [on ? "-b" : "-B", "-p", String(pid)], timeout: 5)
        if r.status == 0 {
            log(.process, (on ? String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) moved to background mode (efficiency cores only)") : String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) is back in normal mode")), actor: actor)
            return nil
        }
        guard helper.isConnected else { return String(localized: "The helper service is needed.") }
        do {
            _ = try await helper.request(HelperCmd.setBackground, ["pid": .number(Double(pid)), "on": .bool(on)])
            log(.process, (on ? String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) moved to background mode") : String(localized: "\(IdentityCache.shared.identity(pid: pid).displayName) is back in normal mode")), actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func blockApp(key: String, name: String, paths: [String], actor: String = "You") {
        let match = paths.isEmpty ? [key] : paths
        if var existing = rules.netRules.first(where: { $0.matchPaths == match && $0.isAppWide }) {
            existing.action = .block
            existing.enabled = true
            rules.upsert(existing)
        } else {
            rules.upsert(NetPolicyRule(appName: name, matchPaths: match, action: .block))
        }
        log(.rule, String(localized: "Internet access blocked for \(name)"), severity: 1, actor: actor)
    }

    func limitApp(key: String, name: String, paths: [String], downKbps: Int?, upKbps: Int?, actor: String = "You") {
        let match = paths.isEmpty ? [key] : paths
        if var existing = rules.netRules.first(where: { $0.matchPaths == match && $0.isAppWide }) {
            existing.action = .limit
            existing.downKbps = downKbps
            existing.upKbps = upKbps
            existing.enabled = true
            rules.upsert(existing)
        } else {
            rules.upsert(NetPolicyRule(appName: name, matchPaths: match, action: .limit, downKbps: downKbps, upKbps: upKbps))
        }
        log(.rule, String(localized: "Speed of \(name) limited"), detail: String(localized: "Download \(LimitText.kbps(downKbps)) · Upload \(LimitText.kbps(upKbps))"), severity: 1, actor: actor)
    }

    /// The rule for one app's traffic to one target (a host name and/or an IP address), if any.
    func targetRule(paths: [String], host: String?, ip: String?) -> NetPolicyRule? {
        let hs = host.map { [$0.lowercased()] } ?? [], ips = ip.map { [$0.lowercased()] } ?? []
        return rules.netRules.first { r in
            r.matchPaths == paths && (r.hostSuffixes ?? []) == hs && (r.remoteAddrs ?? []) == ips
        }
    }

    /// Blocks, limits (action non-nil) or frees (nil) one app's traffic to one target. Other targets and the app's
    /// own app-wide rule are untouched.
    func setTargetRule(name: String, paths: [String], host: String?, ip: String?, action: NetPolicyRule.Action?,
                       downKbps: Int? = nil, upKbps: Int? = nil, actor: String = "You") {
        let target = host ?? ip ?? "?"
        let existing = targetRule(paths: paths, host: host, ip: ip)
        guard let action else {
            if let existing { rules.remove(ruleID: existing.id) }
            log(.rule, String(localized: "Rule \(name) → \(target) removed"), actor: actor)
            return
        }
        var r = existing ?? NetPolicyRule(appName: name, matchPaths: paths, action: action,
                                          hostSuffixes: host.map { [$0.lowercased()] }, remoteAddrs: ip.map { [$0.lowercased()] },
                                          scopeLabel: String(localized: "Target: \(target)"))
        r.action = action
        r.downKbps = action == .limit ? downKbps : nil
        r.upKbps = action == .limit ? upKbps : nil
        r.enabled = true
        rules.upsert(r)
        if action == .block {
            log(.rule, String(localized: "Connection \(name) → \(target) blocked"), severity: 1, actor: actor)
        } else {
            log(.rule, String(localized: "Speed of \(name) → \(target) limited"), detail: String(localized: "Download \(LimitText.kbps(downKbps)) · Upload \(LimitText.kbps(upKbps))"), severity: 1, actor: actor)
        }
    }

    func removeRules(paths: [String], name: String, actor: String = "You") {
        for r in rules.rules(forPaths: paths) { rules.remove(ruleID: r.id) }
        log(.rule, String(localized: "Network rule for \(name) removed"), actor: actor)
    }

    func purgeMemory(actor: String = "You") async -> String? {
        guard helper.isConnected else { return String(localized: "The helper service is needed to free memory.") }
        do {
            _ = try await helper.request(HelperCmd.purge, [:], timeout: 60)
            log(.process, String(localized: "Disk cache purged from memory"), actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func flushDNS(actor: String = "You") async -> String? {
        guard helper.isConnected else { return String(localized: "The helper service is needed to flush the DNS cache.") }
        do {
            _ = try await helper.request(HelperCmd.flushDNS, [:])
            log(.network, String(localized: "DNS cache flushed"), actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    // MARK: Navigation

    func perform(_ action: InsightAction) {
        switch action {
        case .networkApp(let k): section = .network; networkTab = .apps; selectedNetApp = k
        case .processGroup(let g): section = .performance; performanceTab = .apps; selectedGroup = g
        case .storage: section = .storage
        case .cleanup: section = .storage; storage.tab = .cleanup
        case .security(let t): section = .security; if let t, let tab = SecurityTab(rawValue: t) { securityTab = tab }
        case .devices: section = .devices
        case .installHelper: Task { _ = await helper.install() }
        case .permissions: showOnboarding = true
        case .diagnostics: section = .network; networkTab = .diagnostics
        case .rules: section = .rules
        case .dpi: section = .dpi
        }
    }

    private func openFromNotification(_ key: String) {
        if key.hasPrefix("attention-"), let name = key.dropFirst(10).split(separator: "-").first, let s = AppSection(rawValue: String(name)) {
            section = s
            return
        }
        if key.hasPrefix("newapp-") { perform(.networkApp(String(key.dropFirst(7)))) }
        else if key.hasPrefix("launch-") { perform(.security("startup")) }
        else if key.hasPrefix("insight-") {
            let id = String(key.dropFirst(8))
            if let i = insights.first(where: { $0.id == id }), let a = i.action { perform(a) }
        }
    }

    // MARK: The brain: insights + health score + alert rules

    func evaluate() {
        var list: [Insight] = []
        let snap = system.snapshot
        var perf = 100, net = 100, stor = 100

        // Sustained CPU per app group.
        let groups = processes.groups
        for g in groups {
            cpuTracker.add(g.id, g.cpu, keep: 12)
            powerTracker.add(g.id, g.power, keep: 12)
            upTracker.add(g.id, g.netOutRate, keep: 6)
        }
        cpuTracker.retain(Set(groups.map(\.id)))
        powerTracker.retain(Set(groups.map(\.id)))
        upTracker.retain(Set(groups.map(\.id)))
        let me = getpid()
        let hogs = groups.filter { !$0.pids.contains(me) && cpuTracker.count($0.id) >= 6 && cpuTracker.average($0.id) > 80 }.sorted { cpuTracker.average($0.id) > cpuTracker.average($1.id) }
        for g in hogs.prefix(3) {
            let avg = cpuTracker.average(g.id)
            let k = g.pids.first.flatMap { KnownProcesses.lookup(IdentityCache.shared.identity(pid: $0).execName) }
            let why = k?.busyReason.map { String(localized: " Possible cause: \($0)") } ?? ""
            list.append(Insight(id: "cpu-\(g.id)", area: .performance, severity: avg > 200 ? .warning : .notice,
                                title: String(localized: "\(g.name) keeps using a lot of CPU"),
                                detail: String(localized: "Averaged \(TR.cpu(avg)) of this Mac's CPU over the last minute (about \(String(format: "%.1f", avg / 100)) cores busy).") + why,
                                symbol: "cpu", action: .processGroup(g.id), actionTitle: String(localized: "Inspect")))
            perf -= avg > 200 ? 15 : 8
        }
        if snap.cpuTotal > 90 { perf -= 10 }
        let mem = snap.memory
        if mem.pressureLevel >= 4 {
            let top = groups.max { $0.memory < $1.memory }
            list.append(Insight(id: "mem-critical", area: .performance, severity: .critical, title: String(localized: "Memory pressure is critical"),
                                detail: String(localized: "Your Mac is out of memory and swapping to disk; everything slows down.") + (top.map { String(localized: " Using the most memory: \($0.name) (\(Fmt.memory($0.memory))).") } ?? ""),
                                symbol: "memorychip", action: top.map { .processGroup($0.id) }, actionTitle: String(localized: "Show")))
            perf -= 35
        } else if mem.pressureLevel >= 2 {
            let top = groups.max { $0.memory < $1.memory }
            list.append(Insight(id: "mem-warn", area: .performance, severity: .warning, title: String(localized: "Memory pressure rose"),
                                detail: String(localized: "Apps are straining memory.") + (top.map { String(localized: " Biggest consumer: \($0.name) (\(Fmt.memory($0.memory))).") } ?? ""),
                                symbol: "memorychip", action: top.map { .processGroup($0.id) }, actionTitle: String(localized: "Show")))
            perf -= 15
        }
        if mem.swapUsed > 4_000_000_000 {
            list.append(Insight(id: "swap", area: .performance, severity: .notice, title: String(localized: "Large swap: \(Fmt.memory(mem.swapUsed))"),
                                detail: String(localized: "Data written to disk when memory runs out. Quitting heavy apps that have been open a long time speeds things up."), symbol: "arrow.left.arrow.right"))
            perf -= 5
        }
        if snap.thermal == .serious || snap.thermal == .critical {
            list.append(Insight(id: "thermal", area: .performance, severity: .warning, title: String(localized: "Your Mac is hot, the CPU is being slowed down"),
                                detail: String(localized: "Performance is being reduced because of heat. Check the busy apps."), symbol: "thermometer.high"))
            perf -= 20
        }
        for g in groups where powerTracker.count(g.id) >= 6 && powerTracker.average(g.id) > 4000 {
            list.append(Insight(id: "power-\(g.id)", area: .performance, severity: .notice, title: String(localized: "\(g.name) uses a lot of energy"),
                                detail: String(localized: "About \(String(format: "%.1f", powerTracker.average(g.id) / 1000)) W on average. It shortens battery life and may spin up the fan."),
                                symbol: "bolt.fill", action: .processGroup(g.id), actionTitle: String(localized: "Inspect")))
        }

        // Network.
        // Internet only: an iPhone camera or AirDrop transfer on the local network does not use the connection.
        let total = network.snapshot.appsInRate + network.snapshot.appsOutRate
        if total > 1_500_000, let top = network.apps.filter({ !$0.isVPNCarrier }).max(by: { $0.internetRate < $1.internetRate }), top.internetRate / total > 0.7 {
            list.append(Insight(id: "nethog-\(top.id)", area: .network, severity: .notice, title: String(localized: "\(top.name) uses \(Int(min(100, top.internetRate / total * 100)))% of your connection"),
                                detail: String(localized: "Downloading \(Fmt.rate(top.internetInRate)), uploading \(Fmt.rate(top.internetOutRate)) right now.") + (top.categories.first(where: { $0.category != .local }).map { String(localized: " Mostly: \($0.category.title).") } ?? ""),
                                symbol: "speedometer", action: .networkApp(top.id), actionTitle: String(localized: "Details")))
        }
        let uploaders = network.apps.filter { $0.internetOutRate > 1_000_000 && !$0.isVPNCarrier }
        for a in uploaders.prefix(2) {
            list.append(Insight(id: "upload-\(a.id)", area: .network, severity: .notice, title: String(localized: "\(a.name) is uploading a lot of data"),
                                detail: String(localized: "Uploading \(Fmt.rate(a.internetOutRate)). Could be a backup/sync; inspect it if you don't recognize it."),
                                symbol: "arrow.up.circle", action: .networkApp(a.id), actionTitle: String(localized: "Where?")))
        }
        if network.vpn.active {
            let bypassAll = network.apps.filter { $0.bypassFlows > 0 && !$0.isVPNCarrier }
            let bypass = bypassAll.filter { !$0.isApple }
            if bypass.isEmpty, let first = bypassAll.first {
                list.append(Insight(id: "vpn-bypass-system", area: .network, severity: .info, title: String(localized: "macOS services connected outside the VPN"),
                                    detail: bypassAll.prefix(3).map(\.name).joined(separator: ", ") + String(localized: " connected directly for a moment. macOS does this now and then for its own services (e.g. the Wi‑Fi's DNS server); your apps' traffic is going through the VPN right now."),
                                    symbol: "lock.open", action: .networkApp(first.id), actionTitle: String(localized: "Show")))
            }
            if !bypass.isEmpty {
                list.append(Insight(id: "vpn-bypass", area: .network, severity: .warning, title: String(localized: "Some connections go outside the VPN"),
                                    detail: bypass.prefix(4).map(\.name).joined(separator: ", ") + String(localized: " connects directly to the internet instead of through the VPN tunnel. Your real IP address may be visible."),
                                    symbol: "lock.open.trianglebadge.exclamationmark", action: .networkApp(bypass[0].id), actionTitle: String(localized: "Show")))
                net -= 15
                if Date().timeIntervalSince(bypassLogged) > 600, rules.alertRules.contains(where: { $0.kind == .vpnBypass && $0.enabled }) {
                    bypassLogged = Date()
                    log(.network, String(localized: "Connections bypassing the VPN detected"), detail: bypass.map(\.name).joined(separator: ", "), severity: 2)
                    notify("vpn-bypass", String(localized: "Traffic going outside the VPN"), String(localized: "\(bypass.map(\.name).joined(separator: ", ")) bypasses the VPN."))
                }
            }
        }
        if let w = network.wifi, w.connected, w.rssi < -75 {
            list.append(Insight(id: "wifi-weak", area: .network, severity: .notice, title: String(localized: "Weak Wi‑Fi signal (\(w.rssi) dBm)"),
                                detail: String(localized: "Moving closer to the router or switching to a 5 GHz network improves speed and latency."), symbol: "wifi.exclamationmark", action: .diagnostics, actionTitle: String(localized: "Diagnose")))
            net -= 10
        }
        if !network.proxies.isEmpty {
            list.append(Insight(id: "proxy", area: .network, severity: .notice, title: String(localized: "System proxy is on"),
                                detail: String(localized: "Your traffic goes through an intermediary server: ") + network.proxies.map { "\($0.key) → \($0.value)" }.joined(separator: ", ") + String(localized: ". Inspect it if you didn't set it up."),
                                symbol: "arrow.triangle.branch", action: .security("network"), actionTitle: String(localized: "Inspect")))
            net -= 10
        }

        // Storage.
        if let root = storage.rootVolume, root.total > 0 {
            let freeRatio = Double(root.available) / Double(root.total)
            if freeRatio < 0.05 {
                list.append(Insight(id: "disk-critical", area: .storage, severity: .critical, title: String(localized: "Disk almost full: \(Fmt.bytes(root.available)) free"),
                                    detail: String(localized: "macOS needs at least 10% free space to run well. Smart Cleanup shows what can safely be deleted."),
                                    symbol: "internaldrive.fill", action: .cleanup, actionTitle: String(localized: "Clean Up")))
                stor -= 50
            } else if freeRatio < 0.12 {
                list.append(Insight(id: "disk-low", area: .storage, severity: .warning, title: String(localized: "Free disk space is running low: \(Fmt.bytes(root.available))"),
                                    detail: String(localized: "\(Int(freeRatio * 100))% of the total space is free."), symbol: "internaldrive", action: .cleanup, actionTitle: String(localized: "Clean Up")))
                stor -= 25
            }
            for r in rules.alertRules where r.kind == .diskFree && r.enabled && Double(root.available) < r.threshold * 1e9 {
                notify("rule-\(r.id)", String(localized: "Free disk space is low"), String(localized: "\(Fmt.bytes(root.available)) of free space left on the startup disk."))
            }
        }
        if storage.safeCleanupTotal > 3_000_000_000 {
            list.append(Insight(id: "cleanup", area: .storage, severity: .notice, title: String(localized: "\(Fmt.bytes(storage.safeCleanupTotal)) can be cleaned up safely"),
                                detail: String(localized: "Caches, logs and developer leftovers recreate themselves."), symbol: "sparkles", action: .cleanup, actionTitle: String(localized: "Show")))
            stor -= 5
        }

        // Security.
        for c in security.posture where c.status == .bad {
            list.append(Insight(id: "posture-\(c.id)", area: .security, severity: .critical, title: String(localized: "\(c.title) is off"), detail: c.detail, symbol: "xmark.shield.fill", action: .security("overview"), actionTitle: String(localized: "Fix")))
        }
        let risky = security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }
        if !risky.isEmpty {
            list.append(Insight(id: "launch-risky", area: .security, severity: .warning, title: String(localized: "\(risky.count) suspicious startup items"),
                                detail: risky.prefix(3).map(\.displayName).joined(separator: ", ") + String(localized: " runs at startup and carries risk signs."),
                                symbol: "exclamationmark.shield.fill", action: .security("startup"), actionTitle: String(localized: "Inspect")))
        }
        let badProcs = security.suspiciousProcesses.filter { $0.level >= 2 }
        if !badProcs.isEmpty {
            list.append(Insight(id: "procs-bad", area: .security, severity: .warning, title: String(localized: "\(badProcs.count) suspicious processes running"),
                                detail: badProcs.prefix(3).map(\.name).joined(separator: ", "), symbol: "ladybug.fill", action: .security("processes"), actionTitle: String(localized: "Inspect")))
        }

        // Devices.
        for d in devices.bluetooth where d.connected {
            if let low = d.lowestBattery, low <= 15 {
                list.append(Insight(id: "bt-\(d.address)", area: .devices, severity: .notice, title: String(localized: "\(d.name) battery is low (\(low)%)"), detail: String(localized: "Remember to charge it."), symbol: "battery.25", action: .devices, actionTitle: String(localized: "Devices")))
            }
        }
        if devices.cameraInUse {
            list.append(Insight(id: "camera", area: .devices, severity: .info, title: String(localized: "The camera is on"), detail: String(localized: "An app is using the camera."), symbol: "video.fill", action: .devices, actionTitle: String(localized: "Show")))
        }
        if !devices.micClients.isEmpty {
            list.append(Insight(id: "mic", area: .devices, severity: .info, title: String(localized: "Microphone in use"), detail: devices.micClients.map(\.name).joined(separator: ", ") + String(localized: " is listening to the microphone."), symbol: "mic.fill", action: .devices, actionTitle: String(localized: "Show")))
        }
        for n in devices.nearby where n.isTrackerLike && Date().timeIntervalSince(n.firstSeen) > 900 {
            list.append(Insight(id: "tracker-\(n.id)", area: .devices, severity: .warning, title: String(localized: "A tracker has been near you for a long time"),
                                detail: String(localized: "\(n.appleType ?? n.company ?? String(localized: "Unknown")) detected for \(Int(Date().timeIntervalSince(n.firstSeen) / 60)) minutes. If it isn't yours, check your belongings."),
                                symbol: "location.viewfinder", action: .devices, actionTitle: "Radar"))
        }

        // Setup.
        if helper.status == .notInstalled {
            list.append(Insight(id: "helper", area: .system, severity: .notice, title: String(localized: "Install the helper service for full control"),
                                detail: String(localized: "Needed for internet blocking/speed limits, root processes, packet watching and system items. Your Mac password is asked once during installation."),
                                symbol: "key.fill", action: .installHelper, actionTitle: String(localized: "Install")))
        } else if helper.status == .outdated {
            list.append(Insight(id: "helper-old", area: .system, severity: .notice, title: String(localized: "The helper service needs an update"), detail: String(localized: "Update the helper service for new features and security fixes; your Mac password is asked once."), symbol: "arrow.triangle.2.circlepath", action: .installHelper, actionTitle: String(localized: "Update")))
        }
        switch dpi.state {
        case .running where dpi.status.safeMode:
            list.append(Insight(id: "dpi-safe", area: .network, severity: .warning, title: String(localized: "DPI Bypass stopped in safe mode"),
                                detail: dpi.status.safeReason ?? String(localized: "A problem was detected, so traffic goes directly."), symbol: "exclamationmark.shield.fill",
                                action: .dpi, actionTitle: String(localized: "Show")))
        case .failed:
            list.append(Insight(id: "dpi-down", area: .network, severity: .warning, title: String(localized: "The DPI Bypass service is not responding"),
                                detail: String(localized: "The service is installed but can't be reached. Your internet works normally; reinstalling fixes it."), symbol: "globe.europe.africa",
                                action: .dpi, actionTitle: String(localized: "Show")))
        case .outdated:
            list.append(Insight(id: "dpi-old", area: .system, severity: .notice, title: String(localized: "The DPI Bypass service needs an update"),
                                detail: String(localized: "The installed service is not fully compatible with this Lighthouse version; your Mac password is asked once."), symbol: "arrow.triangle.2.circlepath",
                                action: .dpi, actionTitle: String(localized: "Show")))
        default:
            break
        }
        // While a module waits for it, Full Disk Access is read every 5 s (one open()), so a grant shows at once.
        if permissions.fullDiskAccess == .denied && !modulesUsing(.fullDiskAccess).isEmpty && !WT.isDemo
            && PermissionCenter.hasFullDiskAccess() {
            permissions.fullDiskAccess = .granted
            log(.system, String(localized: "Full Disk Access granted"), detail: String(localized: "Modules"), severity: 0)
        }
        if permissions.fullDiskAccess == .denied && !modulesUsing(.fullDiskAccess).isEmpty {
            list.append(Insight(id: "fda", area: .system, severity: .notice, title: String(localized: "Full Disk Access not granted"),
                                detail: String(localized: "Storage analysis, privacy permissions and some security checks stay incomplete."), symbol: "lock.open", action: .permissions, actionTitle: String(localized: "Grant Access")))
        }

        // User-defined alert rules.
        evaluateAlertRules()

        list.removeAll { dismissedInsights.contains($0.id) }
        // Findings of a module that is not installed are not shown (disk and performance are the app's own).
        list.removeAll { i in
            switch i.area {
            case .network: return !isInstalled(.network)
            case .security: return !isInstalled(.security)
            case .devices: return !isInstalled(.devices)
            default: return false
            }
        }
        list.sort { ($0.severity, $0.time) > ($1.severity, $1.time) }
        // Keep the original first-seen time of insights that persist.
        let old = Dictionary(uniqueKeysWithValues: insights.map { ($0.id, $0.time) })
        for i in list.indices { if let t = old[list[i].id] { list[i].time = t } }
        for i in list where old[i.id] == nil && i.severity >= .warning && prefs.notifyInsights {
            notify("insight-\(i.id)", i.title, i.detail)
        }
        if insights != list { insights = list }

        var h = HealthScore()
        h.performance = max(0, min(100, perf))
        h.network = max(0, min(100, net))
        h.storage = max(0, min(100, stor))
        h.security = security.posture.isEmpty ? 100 : security.score
        // Only the parts that are measured count: network and security need their modules.
        var parts: [(Double, Double)] = [(Double(h.performance), 0.3), (Double(h.storage), 0.2)]
        if isInstalled(.network) { parts.append((Double(h.network), 0.2)) }
        if isInstalled(.security) { parts.append((Double(h.security), 0.3)) }
        h.overall = Int((parts.reduce(0) { $0 + $1.0 * $1.1 } / parts.reduce(0) { $0 + $1.1 }).rounded())
        let worst = list.first { $0.severity >= .warning }
        h.summary = worst.map { String(localized: "Attention — \($0.title)") } ?? (list.isEmpty ? String(localized: "All good; your Mac is running healthy.") : String(localized: "Overall in good shape; a few suggestions."))
        h.ready = (storage.rootVolume != nil && !security.posture.isEmpty) || Date().timeIntervalSince(launchedAt) > 20
        if health != h { health = h }
    }

    private func evaluateAlertRules() {
        for r in rules.alertRules where r.enabled {
            switch r.kind {
            case .appDataPerDay:
                let apps = r.appKey.map { k in network.apps.filter { $0.id == k } } ?? network.apps
                for a in apps where Double(a.todayTotal) > r.threshold * 1_000_000 {
                    notify("rule-\(r.id)-\(a.id)-\(UsageStore.dayString(Date()))", String(localized: "\(a.name) went over its data limit"), String(localized: "\(a.name) used \(Fmt.bytes(a.todayTotal)) of data today."), cooldown: 86400)
                }
            case .appCPU:
                let gs = r.appKey.map { k in processes.groups.filter { $0.id == k } } ?? processes.groups
                // The threshold is in whole-Mac percent, like every CPU figure on screen.
                for g in gs where cpuTracker.count(g.id) >= 12 && CPUScale.share(cpuTracker.average(g.id)) > r.threshold {
                    notify("rule-\(r.id)-\(g.id)", String(localized: "\(g.name) is using a lot of CPU"), String(localized: "Averaged \(TR.cpu(cpuTracker.average(g.id))) of this Mac's CPU over the last minute."))
                }
            case .appMemory:
                let gs = r.appKey.map { k in processes.groups.filter { $0.id == k } } ?? processes.groups
                for g in gs where Double(g.memory) > r.threshold * 1_000_000 {
                    notify("rule-\(r.id)-\(g.id)", String(localized: "\(g.name) is using a lot of memory"), String(localized: "\(Fmt.memory(g.memory)) of memory in use."))
                }
            default: break
            }
        }
    }

    private func notify(_ id: String, _ title: String, _ body: String, cooldown: TimeInterval = 1800) {
        if let t = notified[id], Date().timeIntervalSince(t) < cooldown { return }
        notified[id] = Date()
        Notifier.shared.send(id: id, title: title, body: body, cooldown: cooldown)
    }

    func dismiss(_ insight: Insight) {
        dismissedInsights.insert(insight.id)
        insights.removeAll { $0.id == insight.id }
    }
}
