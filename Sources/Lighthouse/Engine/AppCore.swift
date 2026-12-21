import Foundation
import SwiftUI
import UserNotifications
import ServiceManagement
import CoreBluetooth

// MARK: - Activity log ------------------------------------------------------------------------------

struct ActivityEvent: Identifiable, Codable, Sendable, Hashable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case network, process, storage, security, device, ai, rule, system, update
        var title: String {
            switch self {
            case .network: return String(localized: "Network")
            case .process: return String(localized: "Processes")
            case .storage: return String(localized: "Storage")
            case .security: return String(localized: "Security")
            case .device: return String(localized: "Devices")
            case .ai: return String(localized: "AI")
            case .rule: return String(localized: "Rules")
            case .system: return String(localized: "System")
            case .update: return String(localized: "Update")
            }
        }
        var symbol: String {
            switch self {
            case .network: return "network"
            case .process: return "cpu"
            case .storage: return "internaldrive"
            case .security: return "lock.shield"
            case .device: return "cable.connector"
            case .ai: return "sparkles"
            case .rule: return "slider.horizontal.3"
            case .system: return "gearshape"
            case .update: return "arrow.down.circle"
            }
        }
        var color: Color {
            switch self {
            case .network: return .blue
            case .process: return .orange
            case .storage: return .purple
            case .security: return .red
            case .device: return .teal
            case .ai: return .pink
            case .rule: return .indigo
            case .system: return .gray
            case .update: return .green
            }
        }
    }
    var id = UUID()
    var time = Date()
    var kind: Kind
    var title: String
    var detail: String?
    var severity: Int = 0          // 0 info, 1 notice, 2 warning, 3 critical
    var actor: String?             // "Siz", "Lighthouse", "Claude (MCP)", "DeepSeek"
}

@MainActor
@Observable
final class ActivityLog {
    var events: [ActivityEvent] = []
    @ObservationIgnored private let maxEvents = 4000
    @ObservationIgnored private let queue = DispatchQueue(label: "wt.activity-log", qos: .utility)
    @ObservationIgnored private var lastKeyTimes: [String: Date] = [:]

    init() { load() }

    func log(_ kind: ActivityEvent.Kind, _ title: String, detail: String? = nil, severity: Int = 0, actor: String? = nil, dedupeKey: String? = nil, dedupeSeconds: TimeInterval = 300) {
        if let key = dedupeKey {
            if let t = lastKeyTimes[key], Date().timeIntervalSince(t) < dedupeSeconds { return }
            lastKeyTimes[key] = Date()
        }
        let e = ActivityEvent(kind: kind, title: title, detail: detail, severity: severity, actor: actor)
        events.insert(e, at: 0)
        if events.count > maxEvents { events.removeLast(events.count - maxEvents) }
        let path = AppPaths.activityFile.path
        queue.async {
            guard let data = try? JSONEncoder.wt.encode(e) else { return }
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            guard let h = FileHandle(forWritingAtPath: path) else { return }
            h.seekToEndOfFile()
            h.write(data)
            h.write(Data([0x0A]))
            try? h.close()
        }
    }

    func clear() {
        events.removeAll()
        try? FileManager.default.removeItem(atPath: AppPaths.activityFile.path)
    }

    private func load() {
        guard let data = FileManager.default.contents(atPath: AppPaths.activityFile.path) else { return }
        var out: [ActivityEvent] = []
        for line in data.split(separator: 0x0A).suffix(maxEvents) {
            if let e = try? JSONDecoder.wt.decode(ActivityEvent.self, from: Data(line)) { out.append(e) }
        }
        events = out.reversed()
        // Compact the file occasionally so it never grows without bound.
        if data.count > 4_000_000 {
            let keep = out.suffix(2000)
            var blob = Data()
            for e in keep { if let d = try? JSONEncoder.wt.encode(e) { blob.append(d); blob.append(0x0A) } }
            try? blob.write(to: AppPaths.activityFile)
        }
    }
}

extension JSONEncoder {
    static var wt: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }
}
extension JSONDecoder {
    static var wt: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }
}

// MARK: - Rules ------------------------------------------------------------------------------------

struct AlertRule: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case appDataPerDay, appCPU, appMemory, newNetworkApp, vpnBypass, diskFree
        var title: String {
            switch self {
            case .appDataPerDay: return String(localized: "If daily data use goes over")
            case .appCPU: return String(localized: "If CPU use stays high for long")
            case .appMemory: return String(localized: "If memory use goes over")
            case .newNetworkApp: return String(localized: "If a new app connects to the internet")
            case .vpnBypass: return String(localized: "If traffic goes outside the VPN")
            case .diskFree: return String(localized: "If free disk space runs low")
            }
        }
        var symbol: String {
            switch self {
            case .appDataPerDay: return "arrow.up.arrow.down.circle"
            case .appCPU: return "cpu"
            case .appMemory: return "memorychip"
            case .newNetworkApp: return "app.badge"
            case .vpnBypass: return "lock.open.trianglebadge.exclamationmark"
            case .diskFree: return "internaldrive"
            }
        }
        var unit: String {
            switch self {
            case .appDataPerDay: return "MB"
            case .appCPU: return "%"
            case .appMemory: return "MB"
            case .diskFree: return "GB"
            default: return ""
            }
        }
        var needsThreshold: Bool { self != .newNetworkApp && self != .vpnBypass }
    }
    var id = UUID().uuidString
    var kind: Kind
    var appKey: String?
    var appName: String?
    var threshold: Double = 0
    var enabled = true
    var lastFired: Date?
    /// CPU rules: true = threshold in whole-Mac percent (1.6.13+). Older rules were "% of one core" and are converted once.
    var cpuWholeMac: Bool?

    var summary: String {
        let who = appName ?? String(localized: "Any app")
        switch kind {
        case .appDataPerDay: return String(localized: "Notify when \(who) uses more than \(Int(threshold)) MB of data today")
        case .appCPU: return String(localized: "Notify when \(who) stays above \(TR.percent(threshold)) of this Mac's CPU for more than a minute")
        case .appMemory: return String(localized: "Notify when \(who) uses more than \(Int(threshold)) MB of memory")
        case .newNetworkApp: return String(localized: "Notify about every app that connects to the internet for the first time")
        case .vpnBypass: return String(localized: "Notify about connections that bypass the VPN while it is on")
        case .diskFree: return String(localized: "Notify when less than \(Int(threshold)) GB is free on the startup disk")
        }
    }
}

@MainActor
@Observable
final class RulesStore {
    var netRules: [NetPolicyRule] = []
    var blockedDomains: [String] = []
    var alertRules: [AlertRule] = []
    @ObservationIgnored var onPolicyChange: ((NetPolicy) -> Void)?

    private struct Stored: Codable {
        var netRules: [NetPolicyRule]
        var blockedDomains: [String]
        var alertRules: [AlertRule]
    }

    init() { load() }

    var policy: NetPolicy { NetPolicy(rules: netRules, blockedDomains: blockedDomains) }

    func rule(forApp key: String) -> NetPolicyRule? {
        netRules.first { r in r.enabled && r.isAppWide && r.matchPaths.contains(key) }
    }
    func rules(forPaths paths: [String]) -> [NetPolicyRule] {
        netRules.filter { r in r.matchPaths.contains { paths.contains($0) } }
    }

    func upsert(_ rule: NetPolicyRule) {
        if let i = netRules.firstIndex(where: { $0.id == rule.id }) { netRules[i] = rule } else { netRules.append(rule) }
        changed()
    }
    func remove(ruleID: String) { netRules.removeAll { $0.id == ruleID }; changed() }
    func setEnabled(_ id: String, _ on: Bool) {
        if let i = netRules.firstIndex(where: { $0.id == id }) { netRules[i].enabled = on; changed() }
    }
    func blockDomain(_ d: String) {
        let host = d.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .components(separatedBy: "/").first ?? ""
        // /etc/hosts maps names only: an IP address there would block nothing.
        guard !host.isEmpty, host.contains("."), !IPKit.isIPLiteral(host), !blockedDomains.contains(host) else { return }
        blockedDomains.append(host)
        changed()
    }
    func unblockDomain(_ d: String) { blockedDomains.removeAll { $0 == d }; changed() }

    func upsertAlert(_ a: AlertRule) {
        if let i = alertRules.firstIndex(where: { $0.id == a.id }) { alertRules[i] = a } else { alertRules.append(a) }
        save()
    }
    func removeAlert(_ id: String) { alertRules.removeAll { $0.id == id }; save() }
    func markFired(_ id: String) {
        if let i = alertRules.firstIndex(where: { $0.id == id }) { alertRules[i].lastFired = Date(); save() }
    }

    /// Back to a new install: no block / limit rules, no blocked domains, the default alerts; rules.json removed.
    func reset() {
        netRules = []
        blockedDomains = []
        alertRules = [AlertRule(kind: .newNetworkApp), AlertRule(kind: .vpnBypass), AlertRule(kind: .diskFree, threshold: 15)]
        try? FileManager.default.removeItem(at: AppPaths.rulesFile)
        onPolicyChange?(policy)
    }

    private func changed() {
        save()
        onPolicyChange?(policy)
    }

    func save() {
        let s = Stored(netRules: netRules, blockedDomains: blockedDomains, alertRules: alertRules)
        if let d = try? JSONEncoder.wt.encode(s) { try? d.write(to: AppPaths.rulesFile, options: .atomic) }
    }

    private func load() {
        guard let d = FileManager.default.contents(atPath: AppPaths.rulesFile.path),
              let s = try? JSONDecoder.wt.decode(Stored.self, from: d) else {
            alertRules = [AlertRule(kind: .newNetworkApp), AlertRule(kind: .vpnBypass), AlertRule(kind: .diskFree, threshold: 15)]
            return
        }
        netRules = s.netRules
        blockedDomains = s.blockedDomains
        alertRules = s.alertRules
        var converted = false
        for i in alertRules.indices where alertRules[i].kind == .appCPU && alertRules[i].cpuWholeMac != true {
            alertRules[i].threshold = max(1, (CPUScale.share(alertRules[i].threshold) * 10).rounded() / 10)
            alertRules[i].cpuWholeMac = true
            converted = true
        }
        if converted { save() }
    }
}

// MARK: - Preferences ----------------------------------------------------------------------------

@MainActor
@Observable
final class Preferences {
    @ObservationIgnored private let d = UserDefaults.standard
    var notifyInsights: Bool { didSet { d.set(notifyInsights, forKey: "notifyInsights") } }
    var notifyNewApps: Bool { didSet { d.set(notifyNewApps, forKey: "notifyNewApps") } }
    var showMenuBar: Bool { didSet { d.set(showMenuBar, forKey: "showMenuBar") } }
    var launchAnimation: Bool { didSet { d.set(launchAnimation, forKey: "launchAnimation") } }
    var onboardingDone: Bool { didSet { d.set(onboardingDone, forKey: "onboardingDone") } }
    var autoCheckUpdates: Bool { didSet { d.set(autoCheckUpdates, forKey: "autoCheckUpdates") } }
    var aiSendSizes: Bool { didSet { d.set(aiSendSizes, forKey: "aiSendSizes") } }
    var mcpEnabled: Bool { didSet { d.set(mcpEnabled, forKey: "mcpEnabled") } }
    var excludedScanPaths: [String] { didSet { d.set(excludedScanPaths, forKey: "excludedScanPaths") } }
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {}
            loginToggleTick += 1
        }
    }
    var loginToggleTick = 0

    init() {
        d.register(defaults: ["notifyInsights": true, "notifyNewApps": true, "showMenuBar": true, "autoCheckUpdates": true,
                              "aiSendSizes": true, "mcpEnabled": true, "launchAnimation": true])
        notifyInsights = d.bool(forKey: "notifyInsights")
        notifyNewApps = d.bool(forKey: "notifyNewApps")
        showMenuBar = d.bool(forKey: "showMenuBar")
        launchAnimation = d.bool(forKey: "launchAnimation")
        onboardingDone = d.bool(forKey: "onboardingDone")
        autoCheckUpdates = d.bool(forKey: "autoCheckUpdates")
        aiSendSizes = d.bool(forKey: "aiSendSizes")
        mcpEnabled = d.bool(forKey: "mcpEnabled")
        excludedScanPaths = d.stringArray(forKey: "excludedScanPaths") ?? []
    }
}

// MARK: - Notifications ---------------------------------------------------------------------------

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var lastSent: [String: Date] = [:]
    var onOpen: ((String) -> Void)?

    func setUp() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func send(id: String, title: String, body: String, cooldown: TimeInterval = 1800, sound: Bool = false) {
        if let t = lastSent[id], Date().timeIntervalSince(t) < cooldown { return }
        lastSent[id] = Date()
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.userInfo = ["key": id]
        if sound { c.sound = .default }
        let req = UNNotificationRequest(identifier: id + "-" + String(Int(Date().timeIntervalSince1970)), content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let key = response.notification.request.content.userInfo["key"] as? String ?? ""
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            Notifier.shared.onOpen?(key)
        }
    }
}

// MARK: - Permissions -----------------------------------------------------------------------------

@MainActor
@Observable
final class PermissionCenter: NSObject {
    enum State { case granted, denied, notDetermined, unknown }
    var fullDiskAccess: State = .unknown
    var notifications: State = .unknown
    var bluetooth: State = .unknown
    /// "System audio recording" (Sound Mixer); read silently, never asked here.
    var systemAudio: State = .unknown
    /// "App Management": whether this copy may replace itself when updating (see `SelfUpdateCheck`).
    var appManagement: State = .unknown
    var selfUpdateBlock: SelfUpdateCheck.Block = .none
    @ObservationIgnored private var lastSelfUpdateProbe = Date.distantPast
    @ObservationIgnored private var activeObserver: NSObjectProtocol?

    func refresh() {
        if WT.isDemo { return }
        refreshAppManagement()
        let fda: State = PermissionCenter.hasFullDiskAccess() ? .granted : .denied
        if fullDiskAccess != fda { fullDiskAccess = fda }
        let bt: State
        switch CBManager.authorization {
        case .allowedAlways: bt = .granted
        case .denied, .restricted: bt = .denied
        case .notDetermined: bt = .notDetermined
        @unknown default: bt = .unknown
        }
        if bluetooth != bt { bluetooth = bt }
        let sa: State
        switch AudioCapturePermission.current() {
        case .granted: sa = .granted
        case .denied: sa = .denied
        case .unknown: sa = .notDetermined
        }
        if systemAudio != sa { systemAudio = sa }
        Task {
            let s = await UNUserNotificationCenter.current().notificationSettings()
            await MainActor.run {
                let n: State
                switch s.authorizationStatus {
                case .authorized, .provisional, .ephemeral: n = .granted
                case .denied: n = .denied
                case .notDetermined: n = .notDetermined
                @unknown default: n = .unknown
                }
                if self.notifications != n { self.notifications = n }
            }
        }
    }

    /// The first time (and when the user comes back to the app, at most every 5 s, while it is blocked) the bundle is
    /// really written to: a copy macOS protects shows up in Settings › App Management that way. Otherwise only the
    /// silent TCC preflight is read, so the system's "prevented from modifying apps" notice is not repeated.
    func refreshAppManagement(probe: Bool = false) {
        if WT.isDemo { return }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Coming back from System Settings: a permission given there shows at once.
                    let fda: State = PermissionCenter.hasFullDiskAccess() ? .granted : .denied
                    if self.fullDiskAccess != fda { self.fullDiskAccess = fda }
                    guard self.appManagement != .granted else { return }
                    self.refreshAppManagement(probe: true)
                }
            }
        }
        if appManagement == .granted { return }
        if SelfUpdateCheck.preflightGranted() { set(.granted, .none); return }
        guard appManagement == .unknown || (probe && Date().timeIntervalSince(lastSelfUpdateProbe) > 5) else { return }
        lastSelfUpdateProbe = Date()
        let block = SelfUpdateCheck.run()
        set(block == .none ? .granted : .denied, block)
    }

    private func set(_ s: State, _ b: SelfUpdateCheck.Block) {
        if appManagement != s { appManagement = s }
        if selfUpdateBlock != b { selfUpdateBlock = b }
    }

    /// Repairs a Full Disk Access entry macOS keeps but no longer honours (after `tccutil reset` System Settings may
    /// show Lighthouse turned on while nothing is granted, and turning it off/on does not help): removes the entry,
    /// tries a protected file so Lighthouse is listed again, opens the pane and shows the app in Finder to drag in.
    func repairFullDiskAccess() {
        guard !WT.isDemo else { return }
        Task {
            let id = WT.appBundleID
            _ = await Task.detached { Shell.runFull("/usr/bin/tccutil", ["reset", "SystemPolicyAllFiles", id], timeout: 20) }.value
            _ = PermissionCenter.hasFullDiskAccess()
            try? await Task.sleep(nanoseconds: 600_000_000)
            PermissionCenter.openSettings("fda")
            try? await Task.sleep(nanoseconds: 900_000_000)
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            refresh()
        }
    }

    nonisolated static var fdaProbes: [String] {
        [NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db",
         NSHomeDirectory() + "/Library/Safari/Bookmarks.plist",
         "/Library/Application Support/com.apple.TCC/TCC.db"]
    }

    nonisolated static func hasFullDiskAccess() -> Bool {
        for p in fdaProbes {
            let fd = open(p, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }

    func requestNotifications() {
        Task {
            _ = await Notifier.shared.requestAuthorization()
            refresh()
        }
    }

    static func openSettings(_ anchor: String) {
        let urls = [
            "fda": "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            "appManagement": "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles",
            "bluetooth": "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth",
            "notifications": "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "login": "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "firewall": "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall",
            "filevault": "x-apple.systempreferences:com.apple.preference.security?FileVault",
            "update": "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
            "privacy": "x-apple.systempreferences:com.apple.preference.security",
            "camera": "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera",
            "microphone": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
        ]
        if let s = urls[anchor], let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }
}

/// Can this copy replace its own bundle (what the updater does)? A copy that came from the internet and passed
/// Gatekeeper is protected by macOS ("App Management"): only apps the user allows in System Settings › Privacy &
/// Security › App Management, or apps of the same Apple developer team, may change it. Lighthouse is signed with its
/// own certificate (no team), so even its own updater needs that permission. A copy built on this Mac is not protected.
enum SelfUpdateCheck {
    enum Block: Equatable { case none, appManagement, translocated, noWriteAccess }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    /// The permission as macOS has it (private TCC call, no prompt, no notice); false when unknown.
    static func preflightGranted() -> Bool {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return false }
        return unsafeBitCast(sym, to: Preflight.self)("kTCCServiceSystemPolicyAppBundles" as CFString, nil) == 0
    }

    /// Writes and removes a small file inside the bundle: exactly what macOS checks when the update replaces it.
    static func run(bundlePath: String = Bundle.main.bundlePath) -> Block {
        if bundlePath.contains("/AppTranslocation/") { return .translocated }   // opened where it was downloaded (read-only copy)
        let parent = (bundlePath as NSString).deletingLastPathComponent
        let contents = bundlePath + "/Contents"
        guard access(parent, W_OK) == 0, access(contents, W_OK) == 0 else { return .noWriteAccess }
        let probe = contents + "/.lighthouse-update-check"
        let fd = open(probe, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        if fd < 0 { return errno == EPERM ? .appManagement : .noWriteAccess }
        close(fd)
        unlink(probe)
        return .none
    }

    /// What to tell the user (nil: nothing stands in the way).
    static func message(_ b: Block) -> String? {
        switch b {
        case .none: return nil
        case .appManagement: return String(localized: "macOS doesn't let Lighthouse replace itself. Turn on Lighthouse in System Settings › Privacy & Security › App Management, then press Update again.")
        case .translocated: return String(localized: "Lighthouse runs from the folder it was downloaded to, which macOS keeps read-only. Move Lighthouse into the Applications folder, open it from there and update again.")
        case .noWriteAccess: return String(localized: "This user account can't change Lighthouse in its folder. Update from an administrator account, or download the new version from GitHub.")
        }
    }
}

// MARK: - Insights ("the brain") -----------------------------------------------------------------

enum InsightAction: Sendable, Hashable {
    case networkApp(String)
    case processGroup(String)
    case storage
    case cleanup
    case security(String?)
    case devices
    case installHelper
    case permissions
    case diagnostics
    case rules
    case dpi
}

struct Insight: Identifiable, Sendable, Hashable {
    enum Severity: Int, Comparable, Sendable {
        case info = 0, notice, warning, critical
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
        var color: Color {
            switch self {
            case .info: return .secondary
            case .notice: return .blue
            case .warning: return .orange
            case .critical: return .red
            }
        }
        var symbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .notice: return "lightbulb.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .critical: return "xmark.octagon.fill"
            }
        }
    }
    enum Area: String, Sendable {
        case performance, network, storage, security, devices, system
        var title: String {
            switch self {
            case .performance: return String(localized: "Performance")
            case .network: return String(localized: "Network")
            case .storage: return String(localized: "Storage")
            case .security: return String(localized: "Security")
            case .devices: return String(localized: "Devices")
            case .system: return String(localized: "System")
            }
        }
    }
    var id: String
    var area: Area
    var severity: Severity
    var title: String
    var detail: String
    var symbol: String
    var time = Date()
    var action: InsightAction?
    var actionTitle: String?
}

struct HealthScore: Sendable, Equatable {
    var overall = 100
    var performance = 100
    var network = 100
    var storage = 100
    var security = 100
    var summary = String(localized: "Everything looks fine.")
    /// False until the disk and the security checks have reported: before that the score would read a flattering 100.
    var ready = false

    static func label(_ v: Int) -> String {
        switch v {
        case 90...: return String(localized: "Excellent")
        case 75..<90: return String(localized: "Good")
        case 55..<75: return String(localized: "Attention")
        default: return String(localized: "Problematic")
        }
    }
    static func color(_ v: Int) -> Color {
        switch v {
        case 90...: return .green
        case 75..<90: return .mint
        case 55..<75: return .orange
        default: return .red
        }
    }
}

/// Rolling CPU averages per app group used for sustained-load detection.
struct LoadTracker {
    private var samples: [String: [Double]] = [:]
    mutating func add(_ key: String, _ v: Double, keep: Int) {
        var a = samples[key, default: []]
        a.append(v)
        if a.count > keep { a.removeFirst(a.count - keep) }
        samples[key] = a
    }
    func average(_ key: String) -> Double {
        guard let a = samples[key], !a.isEmpty else { return 0 }
        return a.reduce(0, +) / Double(a.count)
    }
    func count(_ key: String) -> Int { samples[key]?.count ?? 0 }
    mutating func retain(_ keys: Set<String>) { samples = samples.filter { keys.contains($0.key) } }
}
