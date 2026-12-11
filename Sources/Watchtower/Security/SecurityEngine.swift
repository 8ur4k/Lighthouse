import Foundation
import SwiftUI
import SQLite3
import CoreServices

// MARK: - Models ----------------------------------------------------------------------------------

struct PostureCheck: Identifiable, Sendable {
    enum Status: Int, Sendable { case good, info, warning, bad
        var color: Color { [Color.green, .blue, .orange, .red][rawValue] }
        var symbol: String { ["checkmark.shield.fill", "info.circle.fill", "exclamationmark.triangle.fill", "xmark.shield.fill"][rawValue] }
    }
    var id: String
    var title: String
    var symbol: String
    var status: Status
    var value: String
    var detail: String
    var settingsAnchor: String?
}

struct LaunchItem: Identifiable, Sendable, Hashable {
    enum Scope: String, Sendable { case userAgent, globalAgent, daemon, loginItem
        var title: String {
            switch self {
            case .userAgent: return "Kullanıcı başlatma aracı"
            case .globalAgent: return "Genel başlatma aracı"
            case .daemon: return "Sistem servisi (root)"
            case .loginItem: return "Giriş öğesi"
            }
        }
    }
    var id: String { plistPath ?? label }
    var label: String
    var plistPath: String?
    var scope: Scope
    var executable: String?
    var arguments: [String]
    var runAtLoad: Bool
    var keepAlive: Bool
    var interval: Int?
    var disabled: Bool
    var exists: Bool
    var signing: SigningInfo?
    var ownerApp: String?
    var created: Date?
    var modified: Date?
    var isRunning = false
    var riskScore: Int = 0
    var reasons: [String] = []

    var riskLevel: Int { riskScore >= 50 ? 2 : (riskScore >= 20 ? 1 : 0) }
    var riskTitle: String { ["Güvenli görünüyor", "İncelemeye değer", "Şüpheli"][riskLevel] }
    var riskColor: Color { [Color.green, .orange, .red][riskLevel] }
    var displayName: String { ownerApp ?? label }
}

struct QuarantinedLaunchItem: Codable, Identifiable, Sendable, Hashable {
    var id: String { storedPath }
    var label: String
    var originalPath: String
    var storedPath: String
    var date: Date
    var root: Bool
}

struct SystemExtensionInfo: Identifiable, Sendable, Hashable {
    var id: String { bundleID }
    var bundleID: String
    var name: String
    var teamID: String
    var category: String
    var state: String
    var enabled: Bool
}

struct BrowserExtension: Identifiable, Sendable, Hashable {
    var id: String { browser + "/" + profile + "/" + extID }
    var browser: String
    var profile: String
    var extID: String
    var name: String
    var version: String
    var permissions: [String]
    var enabled: Bool
    var path: String
    var installed: Date?
    var powerful: [String] {
        let strong = ["<all_urls>", "webRequest", "webRequestBlocking", "cookies", "history", "tabs", "nativeMessaging", "debugger",
                      "proxy", "management", "clipboardRead", "downloads", "declarativeNetRequestWithHostAccess", "scripting",
                      "privacy", "webNavigation", "*://*/*", "http://*/*", "https://*/*"]
        return permissions.filter { strong.contains($0) }
    }
    var riskLevel: Int { powerful.count >= 4 ? 2 : (powerful.count >= 2 ? 1 : 0) }
}

struct TCCEntry: Identifiable, Sendable, Hashable {
    var id: String { service + "|" + client }
    var service: String
    var serviceTitle: String
    var symbol: String
    var client: String
    var clientName: String
    var clientPath: String?
    var allowed: Bool
    var modified: Date?
    var systemWide: Bool
}

struct HostsEntry: Identifiable, Sendable, Hashable {
    var id: String { ip + " " + host }
    var ip: String
    var host: String
    var managedByWatchtower: Bool
    var suspicious: Bool
}

struct SuspiciousProcess: Identifiable, Sendable, Hashable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var path: String
    var reason: String
    var signing: SigningInfo?
    var level: Int
}

// MARK: - Engine ----------------------------------------------------------------------------------

@MainActor
@Observable
final class SecurityModel {
    var posture: [PostureCheck] = []
    var launchItems: [LaunchItem] = []
    var quarantined: [QuarantinedLaunchItem] = []
    var systemExtensions: [SystemExtensionInfo] = []
    var kernelExtensions: [String] = []
    var browserExtensions: [BrowserExtension] = []
    var tcc: [TCCEntry] = []
    var tccAvailable = true
    var hosts: [HostsEntry] = []
    var suspiciousProcesses: [SuspiciousProcess] = []
    var profilesSummary: String?
    var scanning = false
    var lastScan: Date?
    var btmRaw: String?

    @ObservationIgnored var onNewLaunchItem: ((LaunchItem) -> Void)?
    @ObservationIgnored private var knownItemIDs: Set<String> = []
    @ObservationIgnored private var fsStream: FSEventStreamRef?
    @ObservationIgnored private var debounce: DispatchWorkItem?

    var score: Int {
        var s = 100
        for c in posture {
            switch c.status {
            case .bad: s -= (c.id == "sip" || c.id == "gatekeeper") ? 30 : 15
            case .warning: s -= 6
            default: break
            }
        }
        s -= min(30, launchItems.filter { $0.riskLevel == 2 }.count * 15)
        s -= min(10, launchItems.filter { $0.riskLevel == 1 }.count * 2)
        s -= min(20, suspiciousProcesses.filter { $0.level >= 2 }.count * 10)
        return max(0, min(100, s))
    }

    func start() {
        loadQuarantine()
        refresh()
        startWatching()
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .utility) {
            let posture = SecurityScanner.posture()
            let items = SecurityScanner.launchItems()
            let sysext = SecurityScanner.systemExtensions()
            let kext = SecurityScanner.thirdPartyKexts()
            let browsers = SecurityScanner.browserExtensions()
            let (tcc, tccOK) = SecurityScanner.tccEntries()
            let hosts = SecurityScanner.hostsEntries()
            let profiles = SecurityScanner.profilesSummary()
            await MainActor.run {
                let firstRun = self.knownItemIDs.isEmpty
                for it in items where !self.knownItemIDs.contains(it.id) {
                    if !firstRun { self.onNewLaunchItem?(it) }
                    self.knownItemIDs.insert(it.id)
                }
                self.posture = posture
                self.launchItems = items
                self.systemExtensions = sysext
                self.kernelExtensions = kext
                self.browserExtensions = browsers
                self.tcc = tcc
                self.tccAvailable = tccOK
                self.hosts = hosts
                self.profilesSummary = profiles
                self.lastScan = Date()
                self.scanning = false
            }
        }
    }

    /// Cross-checks running processes against code signatures and on-disk presence.
    func auditProcesses(_ procs: [ProcStat]) {
        var out: [SuspiciousProcess] = []
        var seen = Set<String>()
        for p in procs {
            guard let path = p.identity.path, !seen.contains(path) else { continue }
            seen.insert(path)
            if path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/") || path.hasPrefix("/usr/bin/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/") { continue }
            if !FileManager.default.fileExists(atPath: path) {
                out.append(SuspiciousProcess(pid: p.pid, name: p.name, path: path, reason: "Çalışıyor ama programın dosyası diskten silinmiş. Güncellenen uygulamalarda normaldir; tanımıyorsanız inceleyin.", signing: nil, level: 1))
                continue
            }
            guard let sig = SignatureCache.shared.lookup(path) else { continue }
            switch sig.kind {
            case .unsigned:
                let tmp = path.hasPrefix("/tmp") || path.hasPrefix("/private/tmp") || path.hasPrefix("/Users/Shared") || path.contains("/.")
                out.append(SuspiciousProcess(pid: p.pid, name: p.name, path: path, reason: tmp ? "İmzasız ve geçici/gizli bir klasörden çalışıyor." : "İmzasız program: kimin yaptığı doğrulanamıyor.", signing: sig, level: tmp ? 2 : 1))
            case .invalid:
                out.append(SuspiciousProcess(pid: p.pid, name: p.name, path: path, reason: "Kod imzası bozuk: program imzalandıktan sonra değiştirilmiş olabilir.", signing: sig, level: 2))
            case .adhoc:
                if !path.contains("/Homebrew/") && !path.hasPrefix("/opt/homebrew") && !path.contains("/.cargo/") && !path.contains("Watchtower") {
                    out.append(SuspiciousProcess(pid: p.pid, name: p.name, path: path, reason: "Geçici (ad-hoc) imzalı: genellikle geliştirici araçları veya kendi derlenmiş programlar.", signing: sig, level: 0))
                }
            default: break
            }
        }
        suspiciousProcesses = out.sorted { $0.level > $1.level }
    }

    // MARK: Disable / restore launch items

    func disable(_ item: LaunchItem, helper: HelperClient) async -> String? {
        guard let plist = item.plistPath else { return "Bu öğenin bir plist dosyası yok." }
        if item.scope == .userAgent {
            _ = Shell.runFull("/bin/launchctl", ["bootout", "gui/\(getuid())/\(item.label)"], timeout: 10)
            let short = String(UUID().uuidString.prefix(8))
            let fileName = (plist as NSString).lastPathComponent
            try? FileManager.default.createDirectory(at: AppPaths.quarantineDir, withIntermediateDirectories: true)
            let dest = "\(AppPaths.quarantineDir.path)/\(short)-\(fileName)"
            do {
                try FileManager.default.moveItem(atPath: plist, toPath: dest)
            } catch { return "Taşınamadı: \(error.localizedDescription)" }
            quarantined.append(QuarantinedLaunchItem(label: item.label, originalPath: plist, storedPath: dest, date: Date(), root: false))
            saveQuarantine()
            refresh()
            return nil
        }
        guard helper.isConnected else { return "Sistem genelindeki öğeler için yardımcı servis gerekiyor." }
        do {
            let r = try await helper.request(HelperCmd.disableLaunchItem, ["path": .string(plist), "label": .string(item.label)])
            if let stored = r["storedPath"]?.stringValue {
                quarantined.append(QuarantinedLaunchItem(label: item.label, originalPath: plist, storedPath: stored, date: Date(), root: true))
                saveQuarantine()
            }
            refresh()
            return nil
        } catch { return error.localizedDescription }
    }

    func restore(_ q: QuarantinedLaunchItem, helper: HelperClient) async -> String? {
        if q.root {
            guard helper.isConnected else { return "Yardımcı servis gerekiyor." }
            do { _ = try await helper.request(HelperCmd.disableLaunchItem, ["restore": .string(q.storedPath), "path": .string(q.originalPath), "label": .string(q.label)]) }
            catch { return error.localizedDescription }
        } else {
            do { try FileManager.default.moveItem(atPath: q.storedPath, toPath: q.originalPath) }
            catch { return error.localizedDescription }
            _ = Shell.runFull("/bin/launchctl", ["bootstrap", "gui/\(getuid())", q.originalPath], timeout: 10)
        }
        quarantined.removeAll { $0.id == q.id }
        saveQuarantine()
        refresh()
        return nil
    }

    private var quarantineIndex: String { AppPaths.quarantineDir.path + "/index.json" }
    private func loadQuarantine() {
        if let d = FileManager.default.contents(atPath: quarantineIndex), let q = try? JSONDecoder.wt.decode([QuarantinedLaunchItem].self, from: d) { quarantined = q }
    }
    private func saveQuarantine() {
        if let d = try? JSONEncoder.wt.encode(quarantined) { try? d.write(to: URL(fileURLWithPath: quarantineIndex), options: .atomic) }
    }

    func loadBTM(helper: HelperClient) async {
        guard helper.isConnected else { return }
        if let r = try? await helper.request(HelperCmd.btm, [:], timeout: 30) { btmRaw = r["output"]?.stringValue }
    }

    // MARK: Persistence watcher

    private func startWatching() {
        let paths = [NSHomeDirectory() + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] as CFArray
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let me = Unmanaged<SecurityModel>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.scheduleRefresh() } }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2.0, UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.global(qos: .utility))
        FSEventStreamStart(s)
        fsStream = s
    }

    private func scheduleRefresh() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }
}

// MARK: - Scanner (background, stateless) ---------------------------------------------------------

enum SecurityScanner {
    static func posture() -> [PostureCheck] {
        var out: [PostureCheck] = []
        let sip = Shell.run("/usr/bin/csrutil", ["status"], timeout: 5).lowercased()
        let sipOn = sip.contains("enabled")
        out.append(PostureCheck(id: "sip", title: "Sistem Bütünlüğü Koruması", symbol: "lock.shield", status: sipOn ? .good : .bad,
                                value: sipOn ? "Açık" : "Kapalı",
                                detail: sipOn ? "macOS'in çekirdek dosyaları değiştirilmeye karşı korunuyor." : "SIP kapalı: zararlı yazılımlar sistem dosyalarını değiştirebilir. Kurtarma modundan `csrutil enable` ile açın.", settingsAnchor: nil))

        let gk = Shell.run("/usr/sbin/spctl", ["--status"], timeout: 5).lowercased()
        let gkOn = gk.contains("enabled")
        out.append(PostureCheck(id: "gatekeeper", title: "Gatekeeper", symbol: "checkmark.seal", status: gkOn ? .good : .bad,
                                value: gkOn ? "Açık" : "Kapalı",
                                detail: gkOn ? "Yalnızca imzalı ve onaylı uygulamalar sorunsuz açılır." : "Gatekeeper kapalı: doğrulanmamış uygulamalar uyarısız çalışabilir.", settingsAnchor: "privacy"))

        let fv = Shell.run("/usr/bin/fdesetup", ["status"], timeout: 5)
        let fvOn = fv.contains("is On")
        out.append(PostureCheck(id: "filevault", title: "FileVault Disk Şifreleme", symbol: "lock.doc", status: fvOn ? .good : .warning,
                                value: fvOn ? "Açık" : (fv.contains("progress") ? "Şifreleniyor" : "Kapalı"),
                                detail: fvOn ? "Disk şifreli: Mac çalınsa bile verileriniz okunamaz." : "Disk şifrelenmemiş. Mac kaybolursa dosyalarınız okunabilir.", settingsAnchor: "filevault"))

        let fw = Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"], timeout: 5)
        let fwOn = fw.contains("enabled") || fw.contains("State = 1") || fw.contains("State = 2")
        let stealth = Shell.run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getstealthmode"], timeout: 5).contains("on")
        out.append(PostureCheck(id: "firewall", title: "Güvenlik Duvarı", symbol: "flame", status: fwOn ? .good : .warning,
                                value: fwOn ? (stealth ? "Açık · Gizli mod" : "Açık") : "Kapalı",
                                detail: fwOn ? "Gelen bağlantılar denetleniyor." : "Güvenlik duvarı kapalı: dinleyen servisler ağdaki herkese açık olabilir (özellikle kafe/otel Wi‑Fi'larında).", settingsAnchor: "firewall"))

        let xp = NSDictionary(contentsOfFile: "/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist")
        let xpVer = xp?["CFBundleShortVersionString"] as? String ?? "?"
        let xpDate = (try? FileManager.default.attributesOfItem(atPath: "/Library/Apple/System/Library/CoreServices/XProtect.bundle"))?[.modificationDate] as? Date
        let xpOld = xpDate.map { Date().timeIntervalSince($0) > 60 * 86400 } ?? false
        out.append(PostureCheck(id: "xprotect", title: "XProtect (Apple Antivirüs)", symbol: "ant", status: xpOld ? .warning : .good,
                                value: "Sürüm \(xpVer)",
                                detail: "Apple'ın yerleşik zararlı yazılım tarayıcısı." + (xpDate.map { " Son güncelleme: \($0.formatted(date: .abbreviated, time: .omitted))." } ?? "") + (xpOld ? " İmzalar 2 aydan eski, güncellemeleri kontrol edin." : ""), settingsAnchor: xpOld ? "update" : nil))

        let su = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist")
        let autoCheck = (su?["AutomaticCheckEnabled"] as? Bool) ?? true
        let critical = (su?["CriticalUpdateInstall"] as? Bool) ?? true
        let config = (su?["ConfigDataInstall"] as? Bool) ?? true
        let okUpd = autoCheck && critical && config
        out.append(PostureCheck(id: "updates", title: "Otomatik Güvenlik Güncellemeleri", symbol: "arrow.triangle.2.circlepath", status: okUpd ? .good : .warning,
                                value: okUpd ? "Açık" : "Kısmen kapalı",
                                detail: okUpd ? "Güvenlik yamaları ve XProtect tanımları otomatik yükleniyor." : "Güvenlik yanıtları veya sistem veri dosyaları otomatik yüklenmiyor.", settingsAnchor: "update"))

        let disabled = Shell.run("/bin/launchctl", ["print-disabled", "system"], timeout: 5)
        func serviceEnabled(_ label: String) -> Bool { disabled.contains("\"\(label)\" => enabled") || disabled.contains("\"\(label)\" => false") }
        let ssh = serviceEnabled("com.openssh.sshd")
        out.append(PostureCheck(id: "ssh", title: "Uzaktan Giriş (SSH)", symbol: "terminal", status: ssh ? .warning : .good,
                                value: ssh ? "Açık" : "Kapalı",
                                detail: ssh ? "Ağdaki biri şifrenizle bu Mac'e komut satırından bağlanabilir. Kullanmıyorsanız kapatın." : "Uzaktan komut satırı erişimi kapalı.", settingsAnchor: "privacy"))
        let screen = serviceEnabled("com.apple.screensharing")
        out.append(PostureCheck(id: "screensharing", title: "Ekran Paylaşımı", symbol: "rectangle.on.rectangle", status: screen ? .warning : .good,
                                value: screen ? "Açık" : "Kapalı",
                                detail: screen ? "Ağdaki kişiler ekranınızı görüp kontrol edebilir (yetkiliyse)." : "Uzaktan ekran erişimi kapalı.", settingsAnchor: nil))

        let lw = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.loginwindow.plist")
        let autoLogin = lw?["autoLoginUser"] as? String
        out.append(PostureCheck(id: "autologin", title: "Otomatik Giriş", symbol: "person.badge.key", status: autoLogin == nil ? .good : .warning,
                                value: autoLogin == nil ? "Kapalı" : "Açık (\(autoLogin!))",
                                detail: autoLogin == nil ? "Mac açılışta şifre istiyor." : "Mac açılınca şifresiz giriş yapıyor: fiziksel erişimi olan herkes kullanabilir.", settingsAnchor: nil))
        let guest = (lw?["GuestEnabled"] as? Bool) ?? false
        if guest {
            out.append(PostureCheck(id: "guest", title: "Misafir Hesabı", symbol: "person.crop.circle.badge.questionmark", status: .info, value: "Açık",
                                    detail: "Misafir kullanıcı şifresiz giriş yapabilir (verileriniz korunur).", settingsAnchor: nil))
        }
        let lockdown = (UserDefaults(suiteName: ".GlobalPreferences")?.bool(forKey: "LDMGlobalEnabled")) ?? false
        out.append(PostureCheck(id: "lockdown", title: "Kilitlenme Modu", symbol: "lock.trianglebadge.exclamationmark", status: .info,
                                value: lockdown ? "Açık" : "Kapalı",
                                detail: "Hedefli saldırılara karşı aşırı koruma modu. Çoğu kullanıcının ihtiyacı yoktur.", settingsAnchor: nil))
        let os = OSInfo.display
        out.append(PostureCheck(id: "os", title: "macOS Sürümü", symbol: "apple.logo", status: .info, value: os,
                                detail: "Sistem güncellemeleri güvenlik açıklarını kapatır; bekleyen güncelleme varsa yükleyin.", settingsAnchor: "update"))
        return out
    }

    // MARK: Launch items

    static func launchItems() -> [LaunchItem] {
        let home = NSHomeDirectory()
        let dirs: [(String, LaunchItem.Scope)] = [(home + "/Library/LaunchAgents", .userAgent), ("/Library/LaunchAgents", .globalAgent), ("/Library/LaunchDaemons", .daemon)]
        let running = Set(Shell.run("/bin/launchctl", ["list"], timeout: 5).split(separator: "\n").compactMap { line -> String? in
            let cols = line.split(separator: "\t")
            guard cols.count == 3, cols[0] != "-", cols[0] != "PID" else { return nil }
            return String(cols[2])
        })
        let disabledUser = Shell.run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"], timeout: 5)
        let disabledSys = Shell.run("/bin/launchctl", ["print-disabled", "system"], timeout: 5)
        var out: [LaunchItem] = []
        let fm = FileManager.default
        for (dir, scope) in dirs {
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".plist") {
                let path = dir + "/" + file
                guard let data = fm.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
                let label = plist["Label"] as? String ?? (file as NSString).deletingPathExtension
                var args = plist["ProgramArguments"] as? [String] ?? []
                var exe = plist["Program"] as? String ?? args.first
                if let bp = plist["BundleProgram"] as? String, let ids = plist["AssociatedBundleIdentifiers"] as? [String] ?? (plist["AssociatedBundleIdentifiers"] as? String).map({ [$0] }) {
                    if let app = ids.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
                        exe = app.path + "/" + bp
                    }
                }
                if !args.isEmpty, plist["Program"] != nil { args = Array(args) }
                let keepAlive: Bool = (plist["KeepAlive"] as? Bool) ?? (plist["KeepAlive"] != nil)
                let attrs = try? fm.attributesOfItem(atPath: path)
                let disabledText = scope == .userAgent ? disabledUser : disabledSys
                let disabledFlag = (plist["Disabled"] as? Bool ?? false) || disabledText.contains("\"\(label)\" => disabled") || disabledText.contains("\"\(label)\" => true")
                var item = LaunchItem(label: label, plistPath: path, scope: scope, executable: exe, arguments: args,
                                      runAtLoad: plist["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive,
                                      interval: plist["StartInterval"] as? Int, disabled: disabledFlag,
                                      exists: exe.map { fm.fileExists(atPath: $0) } ?? false,
                                      signing: nil, ownerApp: nil,
                                      created: attrs?[.creationDate] as? Date, modified: attrs?[.modificationDate] as? Date)
                item.isRunning = running.contains(label)
                if let e = exe, item.exists { item.signing = SignatureCache.shared.lookupSync(e) }
                item.ownerApp = owner(of: item, plist: plist)
                score(&item)
                out.append(item)
            }
        }
        return out.sorted { ($0.riskScore, $0.displayName) > ($1.riskScore, $1.displayName) }
    }

    static func owner(of item: LaunchItem, plist: [String: Any]) -> String? {
        if item.label == WT.helperLabel { return "Watchtower Yardımcı Servisi" }
        if let e = item.executable, let app = ProcKit.outermostAppBundle(of: e) {
            return FileManager.default.displayName(atPath: app).replacingOccurrences(of: ".app", with: "")
        }
        if let ids = plist["AssociatedBundleIdentifiers"] as? [String], let id = ids.first,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        let o = AppInventory.shared.owner(forFolderName: item.label)
        if let a = o.app { return a.name }
        if let s = item.signing, let auth = s.authority, auth.hasPrefix("Developer ID Application: ") {
            return String(auth.dropFirst("Developer ID Application: ".count)).components(separatedBy: " (").first
        }
        return nil
    }

    static func score(_ item: inout LaunchItem) {
        var s = 0
        var r: [String] = []
        let exe = item.executable ?? ""
        let interpreters = ["/bin/sh", "/bin/bash", "/bin/zsh", "/usr/bin/python3", "/usr/bin/osascript", "/usr/bin/perl", "/usr/bin/ruby", "/usr/bin/env", "/usr/local/bin/node", "/opt/homebrew/bin/node", "/usr/bin/curl"]
        if !item.exists {
            s += 8; r.append("Çalıştıracağı program artık yok (kaldırılmış bir uygulamadan kalmış olabilir).")
        }
        if item.label == WT.helperLabel && exe == WT.helperInstallPath {
            item.riskScore = 0
            item.reasons = ["Watchtower'ın kendi servisi: ağ kuralları, paket ve dosya izleme için. Ayarlar'dan kaldırılabilir."]
            return
        }
        // `brew services` agents run programs built on this Mac: no signature (or an ad-hoc one) is normal for them.
        let homebrew = item.label.hasPrefix("homebrew.mxcl.")
            && (exe.hasPrefix("/opt/homebrew/") || exe.hasPrefix("/usr/local/Cellar/") || exe.hasPrefix("/usr/local/opt/"))
        if homebrew, let sig = item.signing, sig.kind == .unsigned || sig.kind == .adhoc {
            r.append("Homebrew ile kurulmuş bir geliştirici servisi; bu Mac'te derlendiği için imzasız olması normal.")
        } else if let sig = item.signing {
            switch sig.kind {
            case .unsigned: s += 35; r.append("Program imzasız: kimin yaptığı doğrulanamıyor.")
            case .invalid: s += 45; r.append("Kod imzası geçersiz: dosya imzalandıktan sonra değiştirilmiş.")
            case .adhoc: s += 20; r.append("Yalnızca geçici (ad-hoc) imza var.")
            case .apple, .appStore: s -= 10
            case .developerID: if sig.notarized == true { s -= 5 } else { s += 5; r.append("Geliştirici imzası var ama Apple onayından (notarization) geçmemiş.") }
            default: break
            }
        }
        let lower = exe.lowercased()
        if lower.hasPrefix("/tmp") || lower.hasPrefix("/private/tmp") || lower.hasPrefix("/users/shared") || lower.hasPrefix("/var/folders") {
            s += 30; r.append("Geçici veya paylaşılan bir klasörden çalışıyor.")
        }
        if exe.components(separatedBy: "/").contains(where: { $0.hasPrefix(".") && $0.count > 1 }) {
            s += 25; r.append("Gizli bir klasörde duruyor.")
        }
        if interpreters.contains(exe) || interpreters.contains(where: { exe.hasSuffix(($0 as NSString).lastPathComponent) && exe.hasPrefix("/") && !exe.contains(".app/") }) {
            let joined = item.arguments.joined(separator: " ")
            s += 15; r.append("Bir betik yorumlayıcısı çalıştırıyor: \(joined.prefix(120))")
            if joined.contains("curl") || joined.contains("base64") || joined.contains("http") { s += 25; r.append("Komut satırında indirme/şifre çözme izi var.") }
        }
        if item.label.hasPrefix("com.apple.") && !(item.signing?.kind == .apple) {
            s += 40; r.append("Apple'a ait gibi adlandırılmış ama Apple imzalı değil.")
        }
        if !homebrew && item.keepAlive && item.runAtLoad && (item.signing?.kind == .unsigned || item.signing?.kind == .adhoc) {
            s += 10; r.append("Sürekli açık kalacak şekilde ayarlanmış.")
        }
        if let c = item.created, Date().timeIntervalSince(c) < 7 * 86400 {
            s += 5; r.append("Son 7 gün içinde eklendi.")
        }
        if r.isEmpty {
            r.append(item.signing?.isTrustedVendor == true ? "İmzalı ve doğrulanmış bir geliştiriciye ait." : "Belirgin bir risk işareti yok.")
        }
        item.riskScore = max(0, s)
        item.reasons = r
    }

    // MARK: Extensions

    /// "activated enabled" and friends from systemextensionsctl, in plain Turkish.
    static func stateTitle(_ raw: String) -> String {
        let r = raw.lowercased()
        if r.contains("uninstall") { return "Yeniden başlatınca kaldırılacak" }
        if r.contains("waiting for user") { return "Onayınızı bekliyor" }
        if r.contains("activated") && r.contains("enabled") { return "Etkin" }
        if r.contains("disabled") { return "Kapalı" }
        if r.contains("terminated") { return "Durdurulmuş" }
        return raw
    }

    /// The app whose bundle ID is a prefix of the extension's (com.iriun.macwebcam.extension → Iriun Webcam).
    static func containingAppName(bundleID: String) -> String? {
        var parts = bundleID.split(separator: ".").map(String.init)
        while parts.count > 2 {
            parts.removeLast()
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")) {
                return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            }
        }
        return nil
    }

    static func systemExtensions() -> [SystemExtensionInfo] {
        let text = Shell.run("/usr/bin/systemextensionsctl", ["list"], timeout: 8)
        var out: [SystemExtensionInfo] = []
        var category = ""
        for line in text.split(separator: "\n").map(String.init) {
            if line.hasPrefix("---") { category = line.replacingOccurrences(of: "---", with: "").trimmingCharacters(in: .whitespaces); continue }
            let cols = line.components(separatedBy: "\t").filter { !$0.isEmpty }
            guard cols.count >= 5, cols[0] == "*" || cols[0] == " " || cols.count >= 6 else { continue }
            guard let bidCol = cols.first(where: { $0.contains("(") && $0.contains(".") }) else { continue }
            let bid = bidCol.components(separatedBy: " (").first ?? bidCol
            let idx = cols.firstIndex(of: bidCol) ?? 0
            let team = idx > 0 ? cols[idx - 1] : ""
            var name = idx + 1 < cols.count ? cols[idx + 1] : bid
            // Extensions often have generic names ("Extension", "Camera Extension"): name the app that ships it.
            if let app = containingAppName(bundleID: bid), !name.localizedCaseInsensitiveContains(app) {
                name = "\(app) · \(name)"
            }
            let state = (cols.last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let kind = category.replacingOccurrences(of: "com.apple.system_extension.", with: "")
                .components(separatedBy: " (").first ?? category
            let cat: String
            switch kind {
            case let c where c.contains("network"): cat = "Ağ uzantısı (VPN/filtre)"
            case let c where c.contains("endpoint"): cat = "Güvenlik (Endpoint Security)"
            case let c where c.contains("driver"): cat = "Sürücü"
            case let c where c.contains("cmio"): cat = "Kamera uzantısı"
            default: cat = kind
            }
            out.append(SystemExtensionInfo(bundleID: bid, name: name, teamID: team, category: cat, state: stateTitle(state),
                                           enabled: state.contains("enabled") && state.contains("activated")))
        }
        return out
    }

    static func thirdPartyKexts() -> [String] {
        let text = Shell.run("/usr/bin/kmutil", ["showloaded", "--list-only", "--variant-suffix", "release"], timeout: 15)
        return text.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ").map(String.init)
            guard let id = parts.first(where: { $0.contains(".") && !$0.hasPrefix("0x") && $0.first?.isLetter == true }) else { return nil }
            return id.hasPrefix("com.apple.") ? nil : id
        }
    }

    static func browserExtensions() -> [BrowserExtension] {
        let home = NSHomeDirectory()
        let chromium: [(String, String)] = [
            ("Google Chrome", home + "/Library/Application Support/Google/Chrome"),
            ("Brave", home + "/Library/Application Support/BraveSoftware/Brave-Browser"),
            ("Microsoft Edge", home + "/Library/Application Support/Microsoft Edge"),
            ("Arc", home + "/Library/Application Support/Arc/User Data"),
            ("Vivaldi", home + "/Library/Application Support/Vivaldi"),
            ("Opera", home + "/Library/Application Support/com.operasoftware.Opera"),
            ("Chromium", home + "/Library/Application Support/Chromium"),
            ("Comet", home + "/Library/Application Support/Comet"),
        ]
        var out: [BrowserExtension] = []
        let fm = FileManager.default
        for (browser, base) in chromium where fm.fileExists(atPath: base) {
            var profiles = ((try? fm.contentsOfDirectory(atPath: base)) ?? []).filter { $0 == "Default" || $0.hasPrefix("Profile ") }
            if fm.fileExists(atPath: base + "/Extensions") { profiles.append("") }
            for profile in profiles {
                let extDir = base + (profile.isEmpty ? "" : "/" + profile) + "/Extensions"
                for id in (try? fm.contentsOfDirectory(atPath: extDir)) ?? [] where id.count == 32 {
                    guard let ver = ((try? fm.contentsOfDirectory(atPath: extDir + "/" + id)) ?? []).filter({ !$0.hasPrefix(".") }).sorted().last else { continue }
                    let dir = extDir + "/" + id + "/" + ver
                    guard let d = fm.contents(atPath: dir + "/manifest.json"), let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                    var name = m["name"] as? String ?? id
                    if name.hasPrefix("__MSG_") { name = localized(name, dir: dir, defaultLocale: m["default_locale"] as? String) ?? name }
                    if name.lowercased().contains("chrome web store payments") || name == "Google Docs Offline" && false { continue }
                    var perms = (m["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
                    perms += (m["host_permissions"] as? [String] ?? [])
                    if let cs = m["content_scripts"] as? [[String: Any]] {
                        for c in cs { perms += (c["matches"] as? [String] ?? []) }
                    }
                    let attrs = try? fm.attributesOfItem(atPath: extDir + "/" + id)
                    out.append(BrowserExtension(browser: browser, profile: profile.isEmpty ? "Varsayılan" : profile, extID: id, name: name, version: m["version"] as? String ?? ver,
                                                permissions: Array(Set(perms)).sorted(), enabled: true, path: dir, installed: attrs?[.creationDate] as? Date))
                }
            }
        }
        // Firefox
        let ff = home + "/Library/Application Support/Firefox/Profiles"
        for prof in (try? fm.contentsOfDirectory(atPath: ff)) ?? [] {
            guard let d = fm.contents(atPath: ff + "/" + prof + "/extensions.json"),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let addons = j["addons"] as? [[String: Any]] else { continue }
            for a in addons where (a["type"] as? String) == "extension" && (a["location"] as? String) != "app-builtin" && (a["location"] as? String) != "app-system-defaults" {
                let loc = a["defaultLocale"] as? [String: Any]
                let up = a["userPermissions"] as? [String: Any]
                let perms = (up?["permissions"] as? [String] ?? []) + (up?["origins"] as? [String] ?? [])
                out.append(BrowserExtension(browser: "Firefox", profile: prof.components(separatedBy: ".").last ?? prof, extID: a["id"] as? String ?? "?",
                                            name: loc?["name"] as? String ?? (a["id"] as? String ?? "?"), version: a["version"] as? String ?? "",
                                            permissions: perms, enabled: a["active"] as? Bool ?? true, path: a["path"] as? String ?? "",
                                            installed: (a["installDate"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }))
            }
        }
        // Safari web extensions (via PlugInKit)
        let pk = Shell.run("/usr/bin/pluginkit", ["-mAvvv", "-p", "com.apple.Safari.web-extension"], timeout: 8)
        var current: (String, String)? = nil
        for line in pk.split(separator: "\n").map(String.init) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("+") || t.hasPrefix("-") || t.hasPrefix("!") || t.hasPrefix("=") {
                let body = t.dropFirst().trimmingCharacters(in: .whitespaces)
                let id = body.components(separatedBy: "(").first ?? body
                current = (id, t.hasPrefix("-") ? "off" : "on")
            } else if t.hasPrefix("Path = "), let cur = current {
                let p = String(t.dropFirst("Path = ".count))
                if p.hasPrefix("/System/") { continue }
                let app = ProcKit.outermostAppBundle(of: p)
                let name = app.map { FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "") } ?? cur.0
                out.append(BrowserExtension(browser: "Safari", profile: "—", extID: cur.0, name: name, version: "", permissions: [], enabled: cur.1 == "on", path: p, installed: nil))
            }
        }
        return out.sorted { ($0.riskLevel, $0.name) > ($1.riskLevel, $1.name) }
    }

    static func localized(_ key: String, dir: String, defaultLocale: String?) -> String? {
        let k = key.replacingOccurrences(of: "__MSG_", with: "").replacingOccurrences(of: "__", with: "")
        for loc in [defaultLocale ?? "en", "en", "en_US", "tr"] {
            if let d = FileManager.default.contents(atPath: dir + "/_locales/\(loc)/messages.json"),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                for (mk, v) in j where mk.lowercased() == k.lowercased() {
                    if let m = (v as? [String: Any])?["message"] as? String { return m }
                }
            }
        }
        return nil
    }

    // MARK: Privacy permissions (TCC)

    static let tccNames: [String: (String, String)] = [
        "kTCCServiceCamera": ("Kamera", "camera"),
        "kTCCServiceMicrophone": ("Mikrofon", "mic"),
        "kTCCServiceScreenCapture": ("Ekran Kaydı", "rectangle.dashed.badge.record"),
        "kTCCServiceAccessibility": ("Erişilebilirlik (bilgisayarı kontrol)", "accessibility"),
        "kTCCServiceSystemPolicyAllFiles": ("Tam Disk Erişimi", "externaldrive.badge.checkmark"),
        "kTCCServiceListenEvent": ("Girdi İzleme (klavye)", "keyboard"),
        "kTCCServicePostEvent": ("Girdi Gönderme", "keyboard.badge.ellipsis"),
        "kTCCServiceAppleEvents": ("Otomasyon", "gearshape.2"),
        "kTCCServiceAddressBook": ("Kişiler", "person.crop.circle"),
        "kTCCServiceCalendar": ("Takvim", "calendar"),
        "kTCCServiceReminders": ("Anımsatıcılar", "checklist"),
        "kTCCServicePhotos": ("Fotoğraflar", "photo"),
        "kTCCServiceSystemPolicyDesktopFolder": ("Masaüstü klasörü", "menubar.dock.rectangle"),
        "kTCCServiceSystemPolicyDocumentsFolder": ("Belgeler klasörü", "doc"),
        "kTCCServiceSystemPolicyDownloadsFolder": ("İndirilenler klasörü", "arrow.down.circle"),
        "kTCCServiceSystemPolicyRemovableVolumes": ("Çıkarılabilir diskler", "externaldrive"),
        "kTCCServiceSystemPolicyNetworkVolumes": ("Ağ diskleri", "server.rack"),
        "kTCCServiceBluetoothAlways": ("Bluetooth", "dot.radiowaves.left.and.right"),
        "kTCCServiceDeveloperTool": ("Geliştirici Aracı", "hammer"),
        "kTCCServiceEndpointSecurityClient": ("Güvenlik İzleme", "shield.lefthalf.filled"),
        "kTCCServiceMediaLibrary": ("Medya Arşivi", "music.note"),
        "kTCCServiceSpeechRecognition": ("Konuşma Tanıma", "waveform"),
        "kTCCServiceLiverpool": ("Konum bazlı", "location"),
        "kTCCServiceFileProviderDomain": ("Dosya Sağlayıcı", "folder.badge.gearshape"),
        "kTCCServiceSystemPolicyAppBundles": ("Uygulama Yönetimi", "app.badge"),
        "kTCCServiceSystemPolicyAppData": ("Diğer Uygulamaların Verisi", "tray.full"),
        "kTCCServiceWebBrowserPublicKeyCredential": ("Geçiş Anahtarları", "person.badge.key"),
    ]

    static func tccEntries() -> ([TCCEntry], Bool) {
        var out: [TCCEntry] = []
        var any = false
        for (path, system) in [(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", false), ("/Library/Application Support/com.apple.TCC/TCC.db", true)] {
            guard let rows = readTCC(path) else { continue }
            any = true
            for (service, client, ctype, auth, mod) in rows {
                guard let meta = tccNames[service] else { continue }
                var name = client
                var appPath: String?
                if ctype == 0 {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client) {
                        appPath = url.path
                        name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                    }
                } else {
                    appPath = client
                    name = (client as NSString).lastPathComponent
                }
                out.append(TCCEntry(service: service, serviceTitle: meta.0, symbol: meta.1, client: client, clientName: name, clientPath: appPath,
                                    allowed: auth >= 2, modified: mod > 0 ? Date(timeIntervalSince1970: TimeInterval(mod)) : nil, systemWide: system))
            }
        }
        return (out.sorted { ($0.serviceTitle, $0.clientName) < ($1.serviceTitle, $1.clientName) }, any)
    }

    static func readTCC(_ path: String) -> [(String, String, Int, Int, Int)]? {
        let tmp = NSTemporaryDirectory() + "wt-tcc-\(UUID().uuidString)"
        let fm = FileManager.default
        guard (try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? fm.removeItem(atPath: tmp) }
        for suffix in ["", "-wal", "-shm"] where fm.fileExists(atPath: path + suffix) {
            do { try fm.copyItem(atPath: path + suffix, toPath: tmp + "/TCC.db" + suffix) } catch { if suffix.isEmpty { return nil } }
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(tmp + "/TCC.db", &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT service, client, client_type, auth_value, last_modified FROM access", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        var rows: [(String, String, Int, Int, Int)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let s = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let c = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            rows.append((s, c, Int(sqlite3_column_int(stmt, 2)), Int(sqlite3_column_int(stmt, 3)), Int(sqlite3_column_int64(stmt, 4))))
        }
        return rows
    }

    // MARK: hosts / profiles

    static func hostsEntries() -> [HostsEntry] {
        guard let text = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) else { return [] }
        var out: [HostsEntry] = []
        var inBlock = false
        let defaults: Set<String> = ["localhost", "broadcasthost", "ip6-localhost", "ip6-loopback"]
        let wellKnown = ["apple.com", "icloud.com", "google.com", "microsoft.com", "github.com", "paypal.com", "bank", "facebook.com", "whatsapp", "binance", "coinbase"]
        for raw in text.split(separator: "\n").map(String.init) {
            if raw.contains(WT.hostsBeginMarker) { inBlock = true; continue }
            if raw.contains(WT.hostsEndMarker) { inBlock = false; continue }
            let line = raw.components(separatedBy: "#").first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { continue }
            for h in parts.dropFirst() where !defaults.contains(h) {
                let sinkhole = parts[0] == "0.0.0.0" || parts[0] == "127.0.0.1" || parts[0] == "::" || parts[0] == "::1"
                let sus = !sinkhole && wellKnown.contains { h.contains($0) }
                out.append(HostsEntry(ip: parts[0], host: h, managedByWatchtower: inBlock, suspicious: sus))
            }
        }
        return out
    }

    static func profilesSummary() -> String? {
        let t = Shell.run("/usr/bin/profiles", ["status", "-type", "enrollment"], timeout: 8)
        guard !t.isEmpty else { return nil }
        let mdm = t.lowercased().contains("mdm enrollment: yes")
        return mdm ? "Bu Mac bir kurum (MDM) tarafından yönetiliyor. Yönetici ayarları uzaktan değiştirebilir." : "Bu Mac herhangi bir kurum tarafından yönetilmiyor (MDM yok)."
    }
}
