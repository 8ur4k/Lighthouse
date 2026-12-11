import Foundation
import SwiftUI

enum CleanupRisk: Int, Codable, Sendable, Comparable {
    case safe = 0, review = 1, caution = 2
    static func < (a: CleanupRisk, b: CleanupRisk) -> Bool { a.rawValue < b.rawValue }
    var title: String {
        switch self {
        case .safe: return "Güvenle silinebilir"
        case .review: return "Gözden geçirin"
        case .caution: return "Dikkat: kişisel/önemli olabilir"
        }
    }
    var color: Color {
        switch self {
        case .safe: return .green
        case .review: return .yellow
        case .caution: return .orange
        }
    }
    var symbol: String {
        switch self {
        case .safe: return "checkmark.seal.fill"
        case .review: return "eye.fill"
        case .caution: return "exclamationmark.triangle.fill"
        }
    }
}

enum CleanupKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case cache, browserCache, logs, developer, packageCache, orphan, unusedApp, oldDownload, installer, largeOld, duplicate,
         trash, iosBackup, iosUpdate, mail, messages, nodeModules, crashReports, savedState
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cache: return "Uygulama önbellekleri"
        case .browserCache: return "Tarayıcı ve Electron önbellekleri"
        case .logs: return "Günlük (log) dosyaları"
        case .developer: return "Geliştirici artıkları (Xcode, simülatör)"
        case .packageCache: return "Paket yöneticisi önbellekleri"
        case .orphan: return "Kaldırılmış uygulamaların kalıntıları"
        case .unusedApp: return "Uzun süredir kullanılmayan uygulamalar"
        case .oldDownload: return "Eski indirmeler"
        case .installer: return "Kurulum dosyaları (.dmg/.pkg/.zip)"
        case .largeOld: return "Büyük ve uzun süredir dokunulmamış dosyalar"
        case .duplicate: return "Kopya dosyalar"
        case .trash: return "Çöp Sepeti"
        case .iosBackup: return "iPhone/iPad yedekleri"
        case .iosUpdate: return "iOS güncelleme dosyaları"
        case .mail: return "Mail ek indirmeleri"
        case .messages: return "Mesajlar ekleri"
        case .nodeModules: return "Eski projelerdeki node_modules"
        case .crashReports: return "Çökme raporları"
        case .savedState: return "Kaydedilmiş pencere durumları"
        }
    }
    var symbol: String {
        switch self {
        case .cache: return "archivebox.fill"
        case .browserCache: return "globe"
        case .logs: return "doc.text.fill"
        case .developer: return "hammer.fill"
        case .packageCache: return "shippingbox.fill"
        case .orphan: return "questionmark.folder.fill"
        case .unusedApp: return "app.dashed"
        case .oldDownload: return "arrow.down.circle.fill"
        case .installer: return "opticaldiscdrive.fill"
        case .largeOld: return "tortoise.fill"
        case .duplicate: return "doc.on.doc.fill"
        case .trash: return "trash.fill"
        case .iosBackup: return "iphone"
        case .iosUpdate: return "iphone.and.arrow.forward"
        case .mail: return "envelope.fill"
        case .messages: return "message.fill"
        case .nodeModules: return "cube.box.fill"
        case .crashReports: return "exclamationmark.bubble.fill"
        case .savedState: return "macwindow"
        }
    }
}

struct AIVerdict: Codable, Sendable, Hashable {
    var importance: Int      // 0-100 (how important to keep)
    var deletable: Int       // 0-100 (how safe/worthwhile to delete)
    var verdict: String      // "sil", "incele", "koru"
    var reason: String
    var category: String?
}

struct CleanupItem: Identifiable, Sendable, Hashable {
    var id: String { path }
    var kind: CleanupKind
    var path: String
    var title: String
    var detail: String
    var size: Int64
    var risk: CleanupRisk
    var lastModified: Date?
    var lastUsed: Date?
    var ownerApp: String?
    var appInstalled: Bool?
    var regenerates: Bool
    var ai: AIVerdict?

    var ageDays: Int? {
        guard let d = lastUsed ?? lastModified else { return nil }
        return Int(Date().timeIntervalSince(d) / 86400)
    }
}

struct CleanupGroup: Identifiable, Sendable {
    var id: CleanupKind { kind }
    var kind: CleanupKind
    var items: [CleanupItem]
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var risk: CleanupRisk { items.map(\.risk).min() ?? .review }
}

/// Fast recursive size of a path using fts (allocated blocks), plus newest modification date.
enum PathSize {
    static func measure(_ path: String, limitSeconds: Double = 20) -> (size: Int64, newest: Date?, count: Int) {
        var total: Int64 = 0
        var newest: Int = 0
        var count = 0
        let start = Date()
        var seen = Set<UInt64>()
        guard let cpath = strdup(path) else { return (0, nil, 0) }
        defer { free(cpath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cpath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return (0, nil, 0) }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_F || info == FTS_SL || info == FTS_DEFAULT {
                if let st = ent.pointee.fts_statp {
                    if st.pointee.st_nlink > 1 {
                        let ino = UInt64(st.pointee.st_ino)
                        if seen.contains(ino) { continue }
                        seen.insert(ino)
                    }
                    total += Int64(st.pointee.st_blocks) * 512
                    newest = max(newest, st.pointee.st_mtimespec.tv_sec)
                    count += 1
                }
            } else if info == FTS_D, let st = ent.pointee.fts_statp {
                newest = max(newest, st.pointee.st_mtimespec.tv_sec)
            }
            if count % 2000 == 0 && Date().timeIntervalSince(start) > limitSeconds { break }
        }
        return (total, newest > 0 ? Date(timeIntervalSince1970: TimeInterval(newest)) : nil, count)
    }
}

/// The offline cleanup brain: knows where macOS and popular apps keep regenerable data and how risky
/// each location is. Produces grouped, explained findings.
enum SmartCleaner {
    static var home: String { NSHomeDirectory() }

    static let systemFolderNames: Set<String> = [
        "addressbook", "callhistorydb", "callhistorytransactions", "clouddocs", "crashreporter", "dock", "fileprovider", "icloud", "knowledge",
        "mobilesync", "syncservices", "animoji", "accounts", "icdd", "networkserviceproxy", "identityservicesd", "homed", "contextstoreagent",
        "diskimages", "askpermission", "btserver", "coreparsec", "differentialprivacy", "facetime", "siri", "speechrecognitioncore", "spotlight",
        "temporaryitems", "audiomxd", "applicationsupport", "caches", "logs", "default.store", "familycircle", "geoservices", "locationaccessstored",
        "metadata", "quicklook", "stickers", "tipsd", "voiceTrigger", "assistant", "assistantservices", "avfoundation", "bluetooth", "cloudkit",
        "colorsync", "coreaudio", "corefollowup", "dmd", "fsck_hfs", "gamecenter", "homeenergyd", "keyboardservices", "mobile documents",
        "mobileassets", "networkd", "photos", "reminders", "safari", "sharedfilelist", "shortcuts", "studentd", "sync", "translation", "trial",
        "voiceservices", "weather", "webkit", "google", "microsoft", "adobe", "jetbrains", "oracle", "zoom.us", "com.apple.sharedfilelist",
        "httpstorages", "containers", "group containers", "preferences", "cookies", "keychains", "mail", "messages", "calendars", "notes",
        "passkit", "wallet", "spotifycache", "cachedata", "crashpad", "pip", "node", "npm", "homebrew", "electron", "deviceregistration",
    ]

    /// Runs the full offline analysis. `tree` (if a full scan exists) is used for large/old/duplicate/node_modules analyses.
    static func analyze(tree: FileTree?, progress: @escaping @Sendable (String) -> Void) -> [CleanupGroup] {
        AppInventory.shared.refreshIfNeeded()
        var items: [CleanupItem] = []
        let fm = FileManager.default
        let now = Date()

        func add(_ kind: CleanupKind, _ path: String, title: String, detail: String, risk: CleanupRisk, regenerates: Bool, minSize: Int64 = 1_000_000, owner: String? = nil, installed: Bool? = nil) {
            guard fm.fileExists(atPath: path) else { return }
            let m = measure(path, tree: tree)
            guard m.size >= minSize else { return }
            items.append(CleanupItem(kind: kind, path: path, title: title, detail: detail, size: m.size, risk: risk, lastModified: m.newest,
                                     lastUsed: nil, ownerApp: owner, appInstalled: installed, regenerates: regenerates))
        }

        // 1. User caches, one item per owner
        progress("Önbellekler inceleniyor…")
        let cachesDir = home + "/Library/Caches"
        for name in (try? fm.contentsOfDirectory(atPath: cachesDir)) ?? [] where !name.hasPrefix(".") {
            let path = cachesDir + "/" + name
            let owner = AppInventory.shared.owner(forFolderName: name)
            let ownerName = owner.app?.name ?? owner.guessedName
            var risk: CleanupRisk = .safe
            var detail = "\(ownerName) uygulamasının geçici önbelleği. Silinirse uygulama gerektiğinde yeniden oluşturur; ilk açılış biraz yavaş olabilir."
            if name == "com.apple.bird" || name == "CloudKit" || name == "com.apple.cloudphotod" {
                risk = .review
                detail = "iCloud önbelleği. Silmek güvenlidir ancak dosyalar iCloud'dan yeniden indirilir (ağ kullanımı)."
            }
            if name.lowercased().contains("homebrew") {
                detail = "Homebrew'un indirdiği paket arşivleri. `brew cleanup` ile de temizlenebilir; tamamen güvenlidir."
            }
            add(.cache, path, title: "\(ownerName) önbelleği", detail: detail, risk: risk, regenerates: true, minSize: 5_000_000,
                owner: ownerName, installed: owner.app != nil ? true : (owner.bundleLike ? false : nil))
        }

        // 2. Electron / Chromium caches inside Application Support
        progress("Tarayıcı ve Electron önbellekleri…")
        let appSupport = home + "/Library/Application Support"
        let cacheLeafs = ["Cache", "Code Cache", "GPUCache", "CachedData", "DawnCache", "DawnGraphiteCache", "ShaderCache", "GrShaderCache", "Service Worker/CacheStorage", "CachedExtensionVSIXs", "PersistentCache", "Crashpad/completed"]
        for app in (try? fm.contentsOfDirectory(atPath: appSupport)) ?? [] where !app.hasPrefix(".") {
            let base = appSupport + "/" + app
            var candidates: [String] = cacheLeafs.map { base + "/" + $0 }
            // Chromium profiles: Default, Profile 1...
            for sub in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where sub == "Default" || sub.hasPrefix("Profile ") || sub == "User Data" {
                for leaf in cacheLeafs { candidates.append(base + "/" + sub + "/" + leaf) }
                if sub == "User Data" {
                    for p in (try? fm.contentsOfDirectory(atPath: base + "/User Data")) ?? [] where p == "Default" || p.hasPrefix("Profile ") {
                        for leaf in cacheLeafs { candidates.append(base + "/User Data/" + p + "/" + leaf) }
                    }
                }
            }
            // Google/Chrome, BraveSoftware/Brave-Browser, Microsoft Edge style vendor folders
            for sub in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                let subBase = base + "/" + sub
                for p in (try? fm.contentsOfDirectory(atPath: subBase)) ?? [] where p == "Default" || p.hasPrefix("Profile ") {
                    for leaf in cacheLeafs { candidates.append(subBase + "/" + p + "/" + leaf) }
                }
            }
            let owner = AppInventory.shared.owner(forFolderName: app)
            for c in candidates where fm.fileExists(atPath: c) {
                let leaf = (c as NSString).lastPathComponent
                add(.browserCache, c, title: "\(owner.app?.name ?? app) · \(leaf)",
                    detail: "\(owner.app?.name ?? app) uygulamasının web/grafik önbelleği. Uygulama kapalıyken silinmesi güvenlidir; giriş bilgileriniz ve ayarlarınız silinmez.",
                    risk: .safe, regenerates: true, minSize: 20_000_000, owner: owner.app?.name ?? app, installed: owner.app != nil)
            }
        }

        // 3. Logs and crash reports
        progress("Günlükler…")
        add(.logs, home + "/Library/Logs", title: "Kullanıcı günlükleri", detail: "Uygulamaların tuttuğu kayıt dosyaları. Sorun gidermede kullanılır; silinmeleri güvenlidir.", risk: .safe, regenerates: true, minSize: 20_000_000)
        add(.crashReports, home + "/Library/Logs/DiagnosticReports", title: "Çökme ve tanı raporları", detail: "Çöken uygulamaların raporları. Yalnızca geliştiricilere hata bildirirken işe yarar.", risk: .safe, regenerates: true, minSize: 5_000_000)
        add(.savedState, home + "/Library/Saved Application State", title: "Kaydedilmiş pencere durumları", detail: "Uygulamaların yeniden açılınca pencerelerini hatırlaması için tutulan veriler.", risk: .safe, regenerates: true, minSize: 20_000_000)

        // 4. Developer leftovers
        progress("Geliştirici artıkları…")
        let dev = home + "/Library/Developer"
        add(.developer, dev + "/Xcode/DerivedData", title: "Xcode DerivedData", detail: "Xcode'un derleme ara dosyaları. Tamamen güvenli; projeler ilk derlemede yeniden oluşturur.", risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/iOS DeviceSupport", title: "iOS cihaz destek dosyaları", detail: "Bağladığınız iPhone'ların eski iOS sürümleri için hata ayıklama sembolleri. Cihaz tekrar bağlanınca yeniden indirilir.", risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/watchOS DeviceSupport", title: "watchOS cihaz destek dosyaları", detail: "Eski watchOS sembolleri.", risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/Archives", title: "Xcode arşivleri", detail: "Yayınlanmış uygulama derlemeleri. Eski sürümlerin hata raporlarını çözmek için gerekebilir.", risk: .review, regenerates: false)
        add(.developer, dev + "/CoreSimulator/Caches", title: "Simülatör önbellekleri", detail: "iOS Simülatör önbelleği; güvenle silinebilir.", risk: .safe, regenerates: true)
        add(.developer, dev + "/CoreSimulator/Devices", title: "iOS simülatör cihazları", detail: "Simülatörlerdeki uygulamalar ve veriler. `xcrun simctl delete unavailable` ile kullanılmayanlar temizlenebilir.", risk: .review, regenerates: false)
        add(.developer, home + "/Library/Containers/com.docker.docker/Data/vms", title: "Docker sanal diski", detail: "Docker imajları ve konteynerleri bu sanal diskte durur. Docker kullanmıyorsanız büyük alan kazandırır; kullanıyorsanız `docker system prune` tercih edin.", risk: .review, regenerates: false)

        // 5. Package manager caches
        progress("Paket önbellekleri…")
        let pkg: [(String, String, CleanupRisk)] = [
            (home + "/.npm/_cacache", "npm önbelleği", .safe), (home + "/Library/Caches/Yarn", "Yarn önbelleği", .safe), (home + "/.yarn/berry/cache", "Yarn önbelleği", .safe),
            (home + "/Library/pnpm/store", "pnpm deposu", .safe), (home + "/.pnpm-store", "pnpm deposu", .safe), (home + "/.bun/install/cache", "Bun önbelleği", .safe),
            (home + "/.cache/pip", "pip önbelleği", .safe), (home + "/Library/Caches/pip", "pip önbelleği", .safe), (home + "/.gradle/caches", "Gradle önbelleği", .safe),
            (home + "/.m2/repository", "Maven deposu", .review), (home + "/.cargo/registry", "Cargo (Rust) kayıt önbelleği", .safe), (home + "/go/pkg/mod", "Go modül önbelleği", .review),
            (home + "/.cocoapods/repos", "CocoaPods depoları", .safe), (home + "/Library/Caches/CocoaPods", "CocoaPods önbelleği", .safe),
            (home + "/.cache/huggingface", "Hugging Face model indirmeleri", .review), (home + "/.ollama/models", "Ollama yapay zekâ modelleri", .review),
            (home + "/Library/Caches/ms-playwright", "Playwright tarayıcıları", .safe), (home + "/.cache/puppeteer", "Puppeteer tarayıcıları", .safe),
            (home + "/.android/cache", "Android önbelleği", .safe), (home + "/.expo", "Expo önbelleği", .safe),
        ]
        for (p, t, r) in pkg {
            add(.packageCache, p, title: t, detail: r == .safe ? "Geliştirme araçlarının indirdiği paketlerin kopyaları. Silinirse ihtiyaç olduğunda yeniden indirilir." : "Yeniden indirilebilir ama büyük olabilir; kullanıyorsanız saklayın.", risk: r, regenerates: true, minSize: 20_000_000)
        }

        // 6. iOS backups & updates
        progress("iPhone yedekleri…")
        let backups = appSupport + "/MobileSync/Backup"
        for b in (try? fm.contentsOfDirectory(atPath: backups)) ?? [] where !b.hasPrefix(".") {
            let path = backups + "/" + b
            let info = NSDictionary(contentsOfFile: path + "/Info.plist")
            let device = (info?["Device Name"] as? String) ?? "Bilinmeyen cihaz"
            let date = info?["Last Backup Date"] as? Date
            let m = measure(path, tree: tree)
            guard m.size > 50_000_000 else { continue }
            let df = DateFormatter(); df.dateStyle = .medium; df.locale = Locale(identifier: "tr_TR")
            items.append(CleanupItem(kind: .iosBackup, path: path, title: "\(device) yedeği",
                                     detail: "Son yedekleme: \(date.map { df.string(from: $0) } ?? "bilinmiyor"). iCloud yedeği kullanıyorsanız veya cihaz artık sizde değilse silinebilir.",
                                     size: m.size, risk: .caution, lastModified: date ?? m.newest, lastUsed: date, ownerApp: "Finder", appInstalled: true, regenerates: false))
        }
        for dir in ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"] {
            add(.iosUpdate, home + "/Library/iTunes/" + dir, title: "iOS yazılım güncellemeleri (\(dir.components(separatedBy: " ").first ?? ""))", detail: "Cihaz güncellemesi için indirilmiş .ipsw dosyaları. Güncelleme bittiyse gereksizdir.", risk: .safe, regenerates: true)
        }

        // 7. Mail / Messages
        add(.mail, home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", title: "Mail'de açılan ekler", detail: "Mail'de önizlediğiniz eklerin kopyaları. Orijinalleri e-postalarda durur.", risk: .safe, regenerates: true)
        add(.messages, home + "/Library/Messages/Attachments", title: "Mesajlar ekleri", detail: "Mesajlar'daki fotoğraf ve videolar. Kişisel veridir; silmek yerine Mesajlar > Ayarlar'dan eski mesajları otomatik silmeyi tercih edin.", risk: .caution, regenerates: false, minSize: 100_000_000)

        // 8. Trash
        add(.trash, home + "/.Trash", title: "Çöp Sepeti", detail: "Zaten silmek için ayırdığınız dosyalar. Boşaltınca alan geri kazanılır.", risk: .safe, regenerates: false)

        // 9. Downloads
        progress("İndirilenler…")
        let downloads = home + "/Downloads"
        for f in (try? fm.contentsOfDirectory(atPath: downloads)) ?? [] where !f.hasPrefix(".") {
            let path = downloads + "/" + f
            let ext = (f as NSString).pathExtension.lowercased()
            guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
            let mod = attrs[.modificationDate] as? Date
            let lastUsed = lastUsedDate(path)
            let age = Int(now.timeIntervalSince(lastUsed ?? mod ?? now) / 86400)
            let isInstaller = ["dmg", "pkg", "mpkg", "iso", "xip"].contains(ext) || (ext == "zip" && age > 14)
            if isInstaller && age >= 3 {
                let m = measure(path, tree: tree)
                guard m.size > 5_000_000 else { continue }
                items.append(CleanupItem(kind: .installer, path: path, title: f, detail: "Kurulum/arşiv dosyası (\(age) gün önce). Uygulama kurulduysa bu dosyaya artık gerek yok.",
                                         size: m.size, risk: .safe, lastModified: mod, lastUsed: lastUsed, ownerApp: quarantineAgent(path), appInstalled: nil, regenerates: false))
            } else if age >= 90 {
                let m = measure(path, tree: tree)
                guard m.size > 20_000_000 else { continue }
                items.append(CleanupItem(kind: .oldDownload, path: path, title: f, detail: "\(age) gündür açılmamış bir indirme.",
                                         size: m.size, risk: .review, lastModified: mod, lastUsed: lastUsed, ownerApp: quarantineAgent(path), appInstalled: nil, regenerates: false))
            }
        }

        // 10. Orphaned app data
        progress("Kaldırılmış uygulama kalıntıları aranıyor…")
        let orphanRoots: [(String, String)] = [
            (appSupport, "Uygulama Desteği"), (cachesDir, "Önbellek"), (home + "/Library/Containers", "Kapsayıcı"),
            (home + "/Library/Group Containers", "Grup kapsayıcısı"), (home + "/Library/HTTPStorages", "HTTP depolama"),
            (home + "/Library/WebKit", "WebKit verisi"), (home + "/Library/Logs", "Günlük"), (home + "/Library/Preferences", "Tercih dosyası"),
            (home + "/Library/Saved Application State", "Pencere durumu"), (home + "/Library/Application Scripts", "Uygulama betikleri"),
        ]
        var orphanByOwner: [String: (paths: [String], size: Int64, newest: Date?, kinds: Set<String>, bundleLike: Bool)] = [:]
        for (root, label) in orphanRoots {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where !name.hasPrefix(".") {
                let lower = name.lowercased()
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.com.apple.") || lower.contains(".com.apple.") || lower.hasPrefix("apple") { continue }
                if systemFolderNames.contains(lower) { continue }
                let owner = AppInventory.shared.owner(forFolderName: name)
                if owner.app != nil { continue }
                if !owner.bundleLike && root != appSupport { continue }   // only trust plain names under Application Support
                let path = root + "/" + name
                let m = measure(path, tree: tree)
                if m.size < (owner.bundleLike ? 1_000_000 : 30_000_000) { continue }
                let key = owner.guessedName.lowercased()
                var e = orphanByOwner[key] ?? ([], 0, nil, [], owner.bundleLike)
                e.paths.append(path)
                e.size += m.size
                if let n = m.newest { e.newest = max(e.newest ?? n, n) }
                e.kinds.insert(label)
                orphanByOwner[key] = e
                _ = owner
            }
        }
        for (key, e) in orphanByOwner {
            let display = key.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            for p in e.paths {
                let m = measure(p, tree: tree)
                items.append(CleanupItem(kind: .orphan, path: p, title: "\(display) — \((p as NSString).lastPathComponent)",
                                         detail: e.bundleLike
                                            ? "Bu veriyi oluşturan uygulama (\((p as NSString).lastPathComponent)) artık bilgisayarınızda yüklü değil. Uygulamayı tekrar kurmayı düşünmüyorsanız silinebilir. (\(e.kinds.sorted().joined(separator: ", ")))"
                                            : "‘\(display)’ adında yüklü bir uygulama bulunamadı. Kaldırılmış bir uygulamadan kalmış olabilir; içeriğine bakıp karar verin.",
                                         size: m.size, risk: e.bundleLike ? .review : .caution, lastModified: m.newest, lastUsed: nil,
                                         ownerApp: display, appInstalled: false, regenerates: false))
            }
        }

        // 11. Unused apps
        progress("Kullanılmayan uygulamalar…")
        for app in AppInventory.shared.apps where !app.isSystem && !app.isApple && app.path.hasPrefix("/Applications") {
            guard let last = app.lastUsed else { continue }
            let days = Int(now.timeIntervalSince(last) / 86400)
            guard days >= 120 else { continue }
            let m = measure(app.path, tree: tree)
            guard m.size > 50_000_000 else { continue }
            items.append(CleanupItem(kind: .unusedApp, path: app.path, title: app.name, detail: "\(days) gündür açılmadı. Kaldırırsanız ilgili destek dosyalarını da Uygulamalar sekmesinden temizleyebilirsiniz.",
                                     size: m.size, risk: .review, lastModified: m.newest, lastUsed: last, ownerApp: app.name, appInstalled: true, regenerates: false))
        }

        // 12. Tree-based analyses
        if let tree {
            progress("Büyük ve eski dosyalar…")
            tree.lock.lock()
            let big = tree.files(minSize: 200_000_000)
            var largeOld: [CleanupItem] = []
            for i in big {
                let p = tree.path(i)
                if p.contains("/Library/") && !p.contains("/Downloads/") { continue }
                if p.hasPrefix("/System") || p.contains(".app/") || p.contains("/private/var/vm") { continue }
                let mod = tree.modified(i)
                let acc = tree.accessed(i)
                let newest = max(mod ?? .distantPast, acc ?? .distantPast)
                let days = Int(now.timeIntervalSince(newest) / 86400)
                guard days > 180 else { continue }
                largeOld.append(CleanupItem(kind: .largeOld, path: p, title: tree.name(i), detail: "\(days) gündür açılmamış veya değiştirilmemiş büyük dosya.",
                                            size: tree.size[Int(i)], risk: .review, lastModified: mod, lastUsed: acc, ownerApp: nil, appInstalled: nil, regenerates: false))
            }
            // node_modules in stale projects
            var nm: [CleanupItem] = []
            for i in 1..<tree.count where tree.flags[i] & FileTree.fDir != 0 && tree.flags[i] & FileTree.fDeleted == 0 {
                guard tree.size[i] > 50_000_000, tree.name(Int32(i)) == "node_modules" else { continue }
                let parent = tree.parent[i]
                if tree.name(parent) == "node_modules" { continue }
                let p = tree.path(Int32(i))
                if p.contains("/Library/") || p.contains(".app/") { continue }
                let projMod = tree.modified(parent) ?? .distantPast
                let days = Int(now.timeIntervalSince(projMod) / 86400)
                guard days > 60 else { continue }
                nm.append(CleanupItem(kind: .nodeModules, path: p, title: "\(tree.name(parent))/node_modules",
                                      detail: "Proje \(days) gündür değiştirilmedi. `npm install` ile tek komutta geri gelir.",
                                      size: tree.size[i], risk: .safe, lastModified: projMod, lastUsed: nil, ownerApp: nil, appInstalled: nil, regenerates: true))
            }
            tree.lock.unlock()
            items.append(contentsOf: largeOld.sorted { $0.size > $1.size }.prefix(200))
            items.append(contentsOf: nm)
        }

        // Group & sort
        var groups: [CleanupKind: [CleanupItem]] = [:]
        var seenPaths = Set<String>()
        for it in items.sorted(by: { $0.size > $1.size }) {
            // avoid double counting nested items (e.g. Logs and Logs/DiagnosticReports)
            if seenPaths.contains(where: { it.path.hasPrefix($0 + "/") }) { continue }
            seenPaths.insert(it.path)
            groups[it.kind, default: []].append(it)
        }
        return groups.map { CleanupGroup(kind: $0.key, items: $0.value) }.sorted { $0.total > $1.total }
    }

    static func measure(_ path: String, tree: FileTree?) -> (size: Int64, newest: Date?) {
        if let tree, path.hasPrefix(tree.rootPath) || (tree.rootPath == "/System/Volumes/Data" && path.hasPrefix("/")) {
            let p = tree.rootPath == "/System/Volumes/Data" && !path.hasPrefix(tree.rootPath) ? tree.rootPath + path : path
            tree.lock.lock()
            defer { tree.lock.unlock() }
            if let idx = tree.index(of: p), tree.flags[Int(idx)] & FileTree.fRestricted == 0 {
                return (tree.size[Int(idx)], tree.modified(idx))
            }
        }
        let m = PathSize.measure(path)
        return (m.size, m.newest)
    }

    static func lastUsedDate(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// The app that downloaded a file, from the quarantine extended attribute ("0083;65a1b2c3;Safari;...").
    static func quarantineAgent(_ path: String) -> String? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard getxattr(path, "com.apple.quarantine", &buf, size, 0, 0) > 0 else { return nil }
        let parts = String(decoding: buf, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        return parts.count >= 3 && !parts[2].isEmpty ? String(parts[2]) : nil
    }
}
