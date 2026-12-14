import Foundation
import SwiftUI
import AppKit

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case overview, network, performance, storage, devices, sound, security, rules, activity, installs, dpi, replay, assistant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Genel Bakış"
        case .network: return "Ağ"
        case .performance: return "Performans"
        case .storage: return "Depolama"
        case .devices: return "Cihazlar"
        case .sound: return "Ses Mikseri"
        case .installs: return "Kurulum Dedektifi"
        case .security: return "Güvenlik"
        case .rules: return "Kurallar"
        case .activity: return "Etkinlik"
        case .dpi: return "DPI Bypass"
        case .replay: return "Replay Buffer"
        case .assistant: return "Asistan"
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
        case .installs: return "shippingbox.and.arrow.backward.fill"
        case .security: return "lock.shield.fill"
        case .rules: return "slider.horizontal.3"
        case .activity: return "clock.arrow.circlepath"
        case .dpi: return "globe.europe.africa.fill"
        case .replay: return "record.circle"
        case .assistant: return "sparkles"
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
        case .installs: return .brown
        case .security: return .red
        case .rules: return .indigo
        case .activity: return .gray
        case .dpi: return .mint
        case .replay: return .red
        case .assistant: return .pink
        }
    }
}

enum NetworkTab: String, CaseIterable, Identifiable {
    case apps, connections, domains, history, listening, wifi, diagnostics, packets
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return "Uygulamalar"
        case .connections: return "Bağlantılar"
        case .domains: return "Alan Adları"
        case .history: return "Geçmiş"
        case .listening: return "Dinleyen Portlar"
        case .wifi: return "Wi‑Fi ve VPN"
        case .diagnostics: return "Tanılama"
        case .packets: return "Paketler ve DNS"
        }
    }
}

enum PerformanceTab: String, CaseIterable, Identifiable {
    case apps, processes, cpu, memory, gpu, energy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apps: return "Uygulamalar"
        case .processes: return "Tüm Süreçler"
        case .cpu: return "İşlemci"
        case .memory: return "Bellek"
        case .gpu: return "Grafik"
        case .energy: return "Enerji ve Pil"
        }
    }
}

enum SecurityTab: String, CaseIterable, Identifiable {
    case overview, startup, extensions, privacy, network, processes
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Durum"
        case .startup: return "Başlangıç Öğeleri"
        case .extensions: return "Uzantılar"
        case .privacy: return "Gizlilik İzinleri"
        case .network: return "Ağ Güvenliği"
        case .processes: return "Süreç Denetimi"
        }
    }
}

enum DevicesTab: String, CaseIterable, Identifiable {
    case bluetooth, radar, usb, audio, displays
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .radar: return "Yakındaki Cihazlar"
        case .usb: return "USB ve Diskler"
        case .audio: return "Ses, Mikrofon, Kamera"
        case .displays: return "Ekranlar"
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
    let mixer = AudioMixer()
    let installs = InstallDetective()

    var section: AppSection = .overview
    var networkTab: NetworkTab = .apps
    var performanceTab: PerformanceTab = .apps
    var securityTab: SecurityTab = .overview
    var devicesTab: DevicesTab = .bluetooth
    var selectedNetApp: String?
    var selectedGroup: String?
    var selectedPID: Int32?
    var insights: [Insight] = []
    var dismissedInsights: Set<String> = []
    var health = HealthScore()
    private let launchedAt = Date()
    var toast: Toast?
    var showOnboarding = false
    var started = false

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

        Notifier.shared.setUp()
        Notifier.shared.onOpen = { [weak self] key in self?.openFromNotification(key) }

        system.start()
        processes.helper = helper
        processes.start()

        network.onNewApp = { [weak self] key, name in self?.newNetworkApp(key: key, name: name) }
        network.onSnapshot = { [weak self] snap in self?.networkSample(snap) }
        network.start()

        helper.onConnected = { [weak self] in
            guard let self else { return }
            Task {
                try? await self.helper.setPolicy(self.rules.policy)
                if self.helper.fsWatching || self.installs.isRecording { await self.helper.syncFS() }
            }
            self.log(.system, "Yardımcı servis bağlandı", detail: "Gelişmiş izleme ve kontrol özellikleri etkin.", dedupe: "helper-up")
        }
        helper.start()
        dpi.onEvent = { [weak self] title, detail in self?.log(.network, title, detail: detail, severity: 1) }
        dpi.start()
        replay.onEvent = { [weak self] title, detail in self?.log(.system, title, detail: detail, severity: 0) }
        replay.start()
        mixer.start()
        installs.start()
        rules.onPolicyChange = { [weak self] p in
            guard let self else { return }
            Task {
                do { try await self.helper.setPolicy(p) }
                catch { if self.helper.isConnected { self.flash("Kural uygulanamadı: \(error.localizedDescription)", ok: false) } }
            }
        }

        storage.onEvent = { [weak self] k, t, d, s in self?.log(k, t, detail: d, severity: s) }
        storage.excluded = Set(prefs.excludedScanPaths)
        storage.refreshVolumes()

        security.onNewLaunchItem = { [weak self] item in
            guard let self else { return }
            self.log(.security, "Yeni başlangıç öğesi eklendi: \(item.displayName)", detail: item.executable, severity: item.riskLevel >= 1 ? 2 : 1)
            Notifier.shared.send(id: "launch-\(item.id)", title: "Yeni başlangıç öğesi", body: "\(item.displayName) bilgisayar açılışında çalışacak şekilde kendini ekledi. (\(item.riskTitle))", cooldown: 0)
        }
        security.start()

        devices.onEvent = { [weak self] k, t, d, s in self?.log(k, t, detail: d, severity: s) }
        devices.start()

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

        timers.append(Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.evaluate() } })
        timers.append(Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.security.auditProcesses(self.processes.processes)
                self.storage.refreshVolumes()
                self.permissions.refresh()
            }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.security.auditProcesses(self.processes.processes)
                self.evaluate()
            }
        }
        if !prefs.onboardingDone { showOnboarding = true }
        log(.system, "Watchtower başlatıldı", detail: "Sürüm \(UpdateManager.currentVersion) (\(UpdateManager.currentBuild))", dedupe: "launch", seconds: 30)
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
        installs.prepareForExit()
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
        log(.network, "\(name) internete ilk kez bağlandı", detail: key, severity: 1)
        if prefs.notifyNewApps, rules.alertRules.contains(where: { $0.kind == .newNetworkApp && $0.enabled }) {
            Notifier.shared.send(id: "newapp-\(key)", title: "Yeni uygulama internete bağlandı", body: "\(name) ilk kez internet bağlantısı kurdu.", cooldown: 0)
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
    func quit(group: AppGroup, force: Bool, actor: String = "Siz") async -> String? {
        if group.pids.contains(where: { KnownProcesses.protectedNames.contains(IdentityCache.shared.identity(pid: $0).execName) }) {
            return "\(group.name) macOS için kritik; kapatılması sistemi kararsız yapabilir."
        }
        if let app = runningApp(for: group) {
            let ok = force ? app.forceTerminate() : app.terminate()
            if ok {
                log(.process, "\(group.name) \(force ? "zorla kapatıldı" : "kapatıldı")", severity: 1, actor: actor)
                return nil
            }
        }
        var errors = 0
        for pid in group.pids {
            if let e = await signal(pid: pid, force ? SIGKILL : SIGTERM, actor: nil) { errors += 1; _ = e }
        }
        if errors == group.pids.count && errors > 0 { return "\(group.name) kapatılamadı (izin gerekebilir)." }
        log(.process, "\(group.name) \(force ? "zorla kapatıldı" : "kapatıldı")", severity: 1, actor: actor)
        return nil
    }

    @discardableResult
    func signal(pid: Int32, _ sig: Int32, actor: String? = "Siz") async -> String? {
        let ident = IdentityCache.shared.identity(pid: pid)
        if pid <= 1 || KnownProcesses.protectedNames.contains(ident.execName) { return "\(ident.displayName) korumalı bir sistem sürecidir." }
        if kill(pid, sig) == 0 {
            if let actor { log(.process, "\(ident.displayName) (\(pid)) → \(signalName(sig))", severity: 1, actor: actor) }
            return nil
        }
        if errno == EPERM, helper.isConnected {
            do {
                try await helper.signal(pid: pid, signal: sig)
                if let actor { log(.process, "\(ident.displayName) (\(pid)) → \(signalName(sig))", detail: "yönetici yetkisiyle", severity: 1, actor: actor) }
                return nil
            } catch { return error.localizedDescription }
        }
        return errno == EPERM ? "Bu süreç başka bir kullanıcıya (root) ait; yardımcı servis gerekiyor." : String(cString: strerror(errno))
    }

    func signalName(_ s: Int32) -> String {
        switch s {
        case SIGTERM: return "kapat"
        case SIGKILL: return "zorla kapat"
        case SIGSTOP: return "duraklat"
        case SIGCONT: return "devam ettir"
        case SIGHUP: return "yeniden yükle"
        default: return "sinyal \(s)"
        }
    }

    func setPriority(pid: Int32, nice: Int32, actor: String = "Siz") async -> String? {
        if setpriority(PRIO_PROCESS, id_t(pid), nice) == 0 {
            log(.process, "\(IdentityCache.shared.identity(pid: pid).displayName) önceliği → \(nice)", actor: actor)
            return nil
        }
        guard helper.isConnected else { return "Önceliği yükseltmek veya başka kullanıcının sürecini değiştirmek için yardımcı servis gerekiyor." }
        do {
            _ = try await helper.request(HelperCmd.setPriority, ["pid": .number(Double(pid)), "nice": .number(Double(nice))])
            log(.process, "\(IdentityCache.shared.identity(pid: pid).displayName) önceliği → \(nice)", actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func setBackground(pid: Int32, on: Bool, actor: String = "Siz") async -> String? {
        let r = Shell.runFull("/usr/sbin/taskpolicy", [on ? "-b" : "-B", "-p", String(pid)], timeout: 5)
        if r.status == 0 {
            log(.process, "\(IdentityCache.shared.identity(pid: pid).displayName) \(on ? "arka plan moduna alındı (yalnız verimli çekirdekler)" : "normal moda döndü")", actor: actor)
            return nil
        }
        guard helper.isConnected else { return "Yardımcı servis gerekiyor." }
        do {
            _ = try await helper.request(HelperCmd.setBackground, ["pid": .number(Double(pid)), "on": .bool(on)])
            log(.process, "\(IdentityCache.shared.identity(pid: pid).displayName) \(on ? "arka plan moduna alındı" : "normal moda döndü")", actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func blockApp(key: String, name: String, paths: [String], actor: String = "Siz") {
        let match = paths.isEmpty ? [key] : paths
        if var existing = rules.netRules.first(where: { $0.matchPaths == match && $0.isAppWide }) {
            existing.action = .block
            existing.enabled = true
            rules.upsert(existing)
        } else {
            rules.upsert(NetPolicyRule(appName: name, matchPaths: match, action: .block))
        }
        log(.rule, "\(name) için internet erişimi engellendi", severity: 1, actor: actor)
    }

    func limitApp(key: String, name: String, paths: [String], downKbps: Int?, upKbps: Int?, actor: String = "Siz") {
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
        log(.rule, "\(name) hızı sınırlandı", detail: "İndirme \(LimitText.kbps(downKbps)) · Yükleme \(LimitText.kbps(upKbps))", severity: 1, actor: actor)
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
                       downKbps: Int? = nil, upKbps: Int? = nil, actor: String = "Siz") {
        let target = host ?? ip ?? "?"
        let existing = targetRule(paths: paths, host: host, ip: ip)
        guard let action else {
            if let existing { rules.remove(ruleID: existing.id) }
            log(.rule, "\(name) → \(target) kuralı kaldırıldı", actor: actor)
            return
        }
        var r = existing ?? NetPolicyRule(appName: name, matchPaths: paths, action: action,
                                          hostSuffixes: host.map { [$0.lowercased()] }, remoteAddrs: ip.map { [$0.lowercased()] },
                                          scopeLabel: "Hedef: \(target)")
        r.action = action
        r.downKbps = action == .limit ? downKbps : nil
        r.upKbps = action == .limit ? upKbps : nil
        r.enabled = true
        rules.upsert(r)
        if action == .block {
            log(.rule, "\(name) → \(target) bağlantısı engellendi", severity: 1, actor: actor)
        } else {
            log(.rule, "\(name) → \(target) hızı sınırlandı", detail: "İndirme \(LimitText.kbps(downKbps)) · Yükleme \(LimitText.kbps(upKbps))", severity: 1, actor: actor)
        }
    }

    func removeRules(paths: [String], name: String, actor: String = "Siz") {
        for r in rules.rules(forPaths: paths) { rules.remove(ruleID: r.id) }
        log(.rule, "\(name) için ağ kuralı kaldırıldı", actor: actor)
    }

    func purgeMemory(actor: String = "Siz") async -> String? {
        guard helper.isConnected else { return "Bellek temizleme için yardımcı servis gerekiyor." }
        do {
            _ = try await helper.request(HelperCmd.purge, [:], timeout: 60)
            log(.process, "Disk önbelleği bellekten temizlendi (purge)", actor: actor)
            return nil
        } catch { return error.localizedDescription }
    }

    func flushDNS(actor: String = "Siz") async -> String? {
        guard helper.isConnected else { return "DNS önbelleğini temizlemek için yardımcı servis gerekiyor." }
        do {
            _ = try await helper.request(HelperCmd.flushDNS, [:])
            log(.network, "DNS önbelleği temizlendi", actor: actor)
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
            let why = k?.busyReason.map { " Olası neden: \($0)" } ?? ""
            list.append(Insight(id: "cpu-\(g.id)", area: .performance, severity: avg > 200 ? .warning : .notice,
                                title: "\(g.name) sürekli yoğun işlemci kullanıyor",
                                detail: "Son bir dakikadır ortalama %\(Int(avg)) işlemci (yaklaşık \(String(format: "%.1f", avg / 100)) çekirdek)." + why,
                                symbol: "cpu", action: .processGroup(g.id), actionTitle: "İncele"))
            perf -= avg > 200 ? 15 : 8
        }
        if snap.cpuTotal > 90 { perf -= 10 }
        let mem = snap.memory
        if mem.pressureLevel >= 4 {
            let top = groups.max { $0.memory < $1.memory }
            list.append(Insight(id: "mem-critical", area: .performance, severity: .critical, title: "Bellek baskısı kritik",
                                detail: "Mac belleği yetmiyor ve diske takas yapıyor; her şey yavaşlar." + (top.map { " En çok bellek kullanan: \($0.name) (\(Fmt.memory($0.memory)))." } ?? ""),
                                symbol: "memorychip", action: top.map { .processGroup($0.id) }, actionTitle: "Göster"))
            perf -= 35
        } else if mem.pressureLevel >= 2 {
            let top = groups.max { $0.memory < $1.memory }
            list.append(Insight(id: "mem-warn", area: .performance, severity: .warning, title: "Bellek baskısı yükseldi",
                                detail: "Uygulamalar belleği zorluyor." + (top.map { " En büyük tüketici: \($0.name) (\(Fmt.memory($0.memory)))." } ?? ""),
                                symbol: "memorychip", action: top.map { .processGroup($0.id) }, actionTitle: "Göster"))
            perf -= 15
        }
        if mem.swapUsed > 4_000_000_000 {
            list.append(Insight(id: "swap", area: .performance, severity: .notice, title: "Takas alanı büyük: \(Fmt.memory(mem.swapUsed))",
                                detail: "Bellek yetmediğinde diske yazılan veri. Uzun süre açık kalan ağır uygulamaları kapatmak hızlandırır.", symbol: "arrow.left.arrow.right"))
            perf -= 5
        }
        if snap.thermal == .serious || snap.thermal == .critical {
            list.append(Insight(id: "thermal", area: .performance, severity: .warning, title: "Mac ısındı, işlemci yavaşlatılıyor",
                                detail: "Sıcaklık nedeniyle performans düşürülüyor. Yoğun uygulamaları kontrol edin.", symbol: "thermometer.high"))
            perf -= 20
        }
        for g in groups where powerTracker.count(g.id) >= 6 && powerTracker.average(g.id) > 4000 {
            list.append(Insight(id: "power-\(g.id)", area: .performance, severity: .notice, title: "\(g.name) çok enerji tüketiyor",
                                detail: "Ortalama yaklaşık \(String(format: "%.1f", powerTracker.average(g.id) / 1000)) W. Pil ömrünü kısaltır ve fanı çalıştırabilir.",
                                symbol: "bolt.fill", action: .processGroup(g.id), actionTitle: "İncele"))
        }

        // Network.
        // Internet only: an iPhone camera or AirDrop transfer on the local network does not use the connection.
        let total = network.snapshot.appsInRate + network.snapshot.appsOutRate
        if total > 1_500_000, let top = network.apps.filter({ !$0.isVPNCarrier }).max(by: { $0.internetRate < $1.internetRate }), top.internetRate / total > 0.7 {
            list.append(Insight(id: "nethog-\(top.id)", area: .network, severity: .notice, title: "\(top.name) bağlantınızın %\(Int(min(100, top.internetRate / total * 100)))'ini kullanıyor",
                                detail: "Şu anda \(Fmt.rate(top.internetInRate)) indiriyor, \(Fmt.rate(top.internetOutRate)) yüklüyor." + (top.categories.first(where: { $0.category != .local }).map { " En çok: \($0.category.title)." } ?? ""),
                                symbol: "speedometer", action: .networkApp(top.id), actionTitle: "Ayrıntılar"))
        }
        let uploaders = network.apps.filter { $0.internetOutRate > 1_000_000 && !$0.isVPNCarrier }
        for a in uploaders.prefix(2) {
            list.append(Insight(id: "upload-\(a.id)", area: .network, severity: .notice, title: "\(a.name) yoğun veri yüklüyor",
                                detail: "\(Fmt.rate(a.internetOutRate)) yükleme. Yedekleme/eşitleme olabilir; tanımıyorsanız inceleyin.",
                                symbol: "arrow.up.circle", action: .networkApp(a.id), actionTitle: "Nereye?"))
        }
        if network.vpn.active {
            let bypassAll = network.apps.filter { $0.bypassFlows > 0 && !$0.isVPNCarrier }
            let bypass = bypassAll.filter { !$0.isApple }
            if bypass.isEmpty, let first = bypassAll.first {
                list.append(Insight(id: "vpn-bypass-system", area: .network, severity: .info, title: "macOS servisleri VPN dışından bağlandı",
                                    detail: bypassAll.prefix(3).map(\.name).joined(separator: ", ") + " kısa süreliğine doğrudan bağlandı. macOS kendi servisleri için bunu zaman zaman yapar (ör. Wi‑Fi'nin DNS sunucusu); uygulamalarınızın trafiği şu an VPN'den geçiyor.",
                                    symbol: "lock.open", action: .networkApp(first.id), actionTitle: "Göster"))
            }
            if !bypass.isEmpty {
                list.append(Insight(id: "vpn-bypass", area: .network, severity: .warning, title: "Bazı bağlantılar VPN dışından gidiyor",
                                    detail: bypass.prefix(4).map(\.name).joined(separator: ", ") + " VPN tüneli yerine doğrudan internete bağlanıyor. Gerçek IP adresiniz görünebilir.",
                                    symbol: "lock.open.trianglebadge.exclamationmark", action: .networkApp(bypass[0].id), actionTitle: "Göster"))
                net -= 15
                if Date().timeIntervalSince(bypassLogged) > 600, rules.alertRules.contains(where: { $0.kind == .vpnBypass && $0.enabled }) {
                    bypassLogged = Date()
                    log(.network, "VPN atlayan bağlantılar tespit edildi", detail: bypass.map(\.name).joined(separator: ", "), severity: 2)
                    notify("vpn-bypass", "VPN dışından giden trafik", "\(bypass.map(\.name).joined(separator: ", ")) VPN'i atlıyor.")
                }
            }
        }
        if let w = network.wifi, w.ssid != nil, w.rssi < -75 {
            list.append(Insight(id: "wifi-weak", area: .network, severity: .notice, title: "Wi‑Fi sinyali zayıf (\(w.rssi) dBm)",
                                detail: "Modeme yaklaşmak veya 5 GHz ağa geçmek hızı ve gecikmeyi iyileştirir.", symbol: "wifi.exclamationmark", action: .diagnostics, actionTitle: "Tanıla"))
            net -= 10
        }
        if !network.proxies.isEmpty {
            list.append(Insight(id: "proxy", area: .network, severity: .notice, title: "Sistem proxy'si etkin",
                                detail: "Trafiğiniz bir aracı sunucudan geçiyor: " + network.proxies.map { "\($0.key) → \($0.value)" }.joined(separator: ", ") + ". Siz kurmadıysanız inceleyin.",
                                symbol: "arrow.triangle.branch", action: .security("network"), actionTitle: "İncele"))
            net -= 10
        }

        // Storage.
        if let root = storage.rootVolume, root.total > 0 {
            let freeRatio = Double(root.available) / Double(root.total)
            if freeRatio < 0.05 {
                list.append(Insight(id: "disk-critical", area: .storage, severity: .critical, title: "Disk neredeyse dolu: \(Fmt.bytes(root.available)) boş",
                                    detail: "macOS'in sağlıklı çalışması için en az %10 boş alan gerekir. Akıllı Temizlik güvenle silinebilecekleri gösterir.",
                                    symbol: "internaldrive.fill", action: .cleanup, actionTitle: "Temizle"))
                stor -= 50
            } else if freeRatio < 0.12 {
                list.append(Insight(id: "disk-low", area: .storage, severity: .warning, title: "Boş disk alanı azalıyor: \(Fmt.bytes(root.available))",
                                    detail: "Toplam alanın %\(Int(freeRatio * 100))'i boş.", symbol: "internaldrive", action: .cleanup, actionTitle: "Temizle"))
                stor -= 25
            }
            for r in rules.alertRules where r.kind == .diskFree && r.enabled && Double(root.available) < r.threshold * 1e9 {
                notify("rule-\(r.id)", "Boş disk alanı azaldı", "Başlangıç diskinde \(Fmt.bytes(root.available)) boş alan kaldı.")
            }
        }
        if storage.safeCleanupTotal > 3_000_000_000 {
            list.append(Insight(id: "cleanup", area: .storage, severity: .notice, title: "\(Fmt.bytes(storage.safeCleanupTotal)) güvenle temizlenebilir",
                                detail: "Önbellekler, günlükler ve geliştirici artıkları kendiliğinden yeniden oluşur.", symbol: "sparkles", action: .cleanup, actionTitle: "Göster"))
            stor -= 5
        }

        // Security.
        for c in security.posture where c.status == .bad {
            list.append(Insight(id: "posture-\(c.id)", area: .security, severity: .critical, title: "\(c.title) kapalı", detail: c.detail, symbol: "xmark.shield.fill", action: .security("overview"), actionTitle: "Düzelt"))
        }
        let risky = security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }
        if !risky.isEmpty {
            list.append(Insight(id: "launch-risky", area: .security, severity: .warning, title: "\(risky.count) şüpheli başlangıç öğesi",
                                detail: risky.prefix(3).map(\.displayName).joined(separator: ", ") + " bilgisayar açılışında çalışıyor ve risk işaretleri taşıyor.",
                                symbol: "exclamationmark.shield.fill", action: .security("startup"), actionTitle: "İncele"))
        }
        let badProcs = security.suspiciousProcesses.filter { $0.level >= 2 }
        if !badProcs.isEmpty {
            list.append(Insight(id: "procs-bad", area: .security, severity: .warning, title: "\(badProcs.count) şüpheli süreç çalışıyor",
                                detail: badProcs.prefix(3).map(\.name).joined(separator: ", "), symbol: "ladybug.fill", action: .security("processes"), actionTitle: "İncele"))
        }

        // Devices.
        for d in devices.bluetooth where d.connected {
            if let low = d.lowestBattery, low <= 15 {
                list.append(Insight(id: "bt-\(d.address)", area: .devices, severity: .notice, title: "\(d.name) pili azaldı (%\(low))", detail: "Şarj etmeyi unutmayın.", symbol: "battery.25", action: .devices, actionTitle: "Cihazlar"))
            }
        }
        if devices.cameraInUse {
            list.append(Insight(id: "camera", area: .devices, severity: .info, title: "Kamera şu anda açık", detail: "Bir uygulama kamerayı kullanıyor.", symbol: "video.fill", action: .devices, actionTitle: "Göster"))
        }
        if !devices.micClients.isEmpty {
            list.append(Insight(id: "mic", area: .devices, severity: .info, title: "Mikrofon kullanımda", detail: devices.micClients.map(\.name).joined(separator: ", ") + " mikrofonu dinliyor.", symbol: "mic.fill", action: .devices, actionTitle: "Göster"))
        }
        for n in devices.nearby where n.isTrackerLike && Date().timeIntervalSince(n.firstSeen) > 900 {
            list.append(Insight(id: "tracker-\(n.id)", area: .devices, severity: .warning, title: "Yakınınızda uzun süredir bir takip cihazı var",
                                detail: "\(n.appleType ?? n.company ?? "Bilinmeyen") \(Int(Date().timeIntervalSince(n.firstSeen) / 60)) dakikadır algılanıyor. Size ait değilse eşyalarınızı kontrol edin.",
                                symbol: "location.viewfinder", action: .devices, actionTitle: "Radar"))
        }

        // Setup.
        if helper.status == .notInstalled {
            list.append(Insight(id: "helper", area: .system, severity: .notice, title: "Tam kontrol için yardımcı servisi kurun",
                                detail: "İnternet engelleme/hız sınırı, root süreçler, paket izleme ve sistem öğeleri için gerekir. Kurulumda Mac şifreniz bir kez istenir.",
                                symbol: "key.fill", action: .installHelper, actionTitle: "Kur"))
        } else if helper.status == .outdated {
            list.append(Insight(id: "helper-old", area: .system, severity: .notice, title: "Yardımcı servis güncellenmeli", detail: "Yeni özellikler ve güvenlik düzeltmeleri için yardımcı servisi güncelleyin; Mac şifreniz bir kez sorulur.", symbol: "arrow.triangle.2.circlepath", action: .installHelper, actionTitle: "Güncelle"))
        }
        switch dpi.state {
        case .running where dpi.status.safeMode:
            list.append(Insight(id: "dpi-safe", area: .network, severity: .warning, title: "DPI Bypass güvenli modda durdu",
                                detail: dpi.status.safeReason ?? "Bir sorun algılandığı için trafik doğrudan gidiyor.", symbol: "exclamationmark.shield.fill",
                                action: .dpi, actionTitle: "Göster"))
        case .failed:
            list.append(Insight(id: "dpi-down", area: .network, severity: .warning, title: "DPI Bypass servisi yanıt vermiyor",
                                detail: "Servis kurulu ama ulaşılamıyor. İnternetiniz normal çalışıyor; yeniden kurmak sorunu giderir.", symbol: "globe.europe.africa",
                                action: .dpi, actionTitle: "Göster"))
        case .outdated:
            list.append(Insight(id: "dpi-old", area: .system, severity: .notice, title: "DPI Bypass servisi güncellenmeli",
                                detail: "Kurulu servis bu Watchtower sürümüyle tam uyumlu değil; Mac şifreniz bir kez sorulur.", symbol: "arrow.triangle.2.circlepath",
                                action: .dpi, actionTitle: "Göster"))
        default:
            break
        }
        if permissions.fullDiskAccess == .denied {
            list.append(Insight(id: "fda", area: .system, severity: .notice, title: "Tam Disk Erişimi verilmemiş",
                                detail: "Depolama analizi, gizlilik izinleri ve bazı güvenlik denetimleri eksik kalır.", symbol: "lock.open", action: .permissions, actionTitle: "İzin ver"))
        }

        // User-defined alert rules.
        evaluateAlertRules()

        list.removeAll { dismissedInsights.contains($0.id) }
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
        h.overall = Int((Double(h.performance) * 0.3 + Double(h.network) * 0.2 + Double(h.storage) * 0.2 + Double(h.security) * 0.3).rounded())
        let worst = list.first { $0.severity >= .warning }
        h.summary = worst.map { "Dikkat — \($0.title)" } ?? (list.isEmpty ? "Her şey yolunda; Mac'iniz sağlıklı çalışıyor." : "Genel durum iyi; birkaç öneri var.")
        h.ready = (storage.rootVolume != nil && !security.posture.isEmpty) || Date().timeIntervalSince(launchedAt) > 20
        if health != h { health = h }
    }

    private func evaluateAlertRules() {
        for r in rules.alertRules where r.enabled {
            switch r.kind {
            case .appDataPerDay:
                let apps = r.appKey.map { k in network.apps.filter { $0.id == k } } ?? network.apps
                for a in apps where Double(a.todayTotal) > r.threshold * 1_000_000 {
                    notify("rule-\(r.id)-\(a.id)-\(UsageStore.dayString(Date()))", "\(a.name) veri sınırını aştı", "\(a.name) bugün \(Fmt.bytes(a.todayTotal)) veri kullandı.", cooldown: 86400)
                }
            case .appCPU:
                let gs = r.appKey.map { k in processes.groups.filter { $0.id == k } } ?? processes.groups
                for g in gs where cpuTracker.count(g.id) >= 12 && cpuTracker.average(g.id) > r.threshold {
                    notify("rule-\(r.id)-\(g.id)", "\(g.name) yoğun işlemci kullanıyor", "Son bir dakikadır ortalama %\(Int(cpuTracker.average(g.id))).")
                }
            case .appMemory:
                let gs = r.appKey.map { k in processes.groups.filter { $0.id == k } } ?? processes.groups
                for g in gs where Double(g.memory) > r.threshold * 1_000_000 {
                    notify("rule-\(r.id)-\(g.id)", "\(g.name) çok bellek kullanıyor", "\(Fmt.memory(g.memory)) bellek kullanımında.")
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
