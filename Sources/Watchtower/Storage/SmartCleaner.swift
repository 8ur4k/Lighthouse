import Foundation
import WatchtowerReplayKit
import SwiftUI

enum CleanupRisk: Int, Codable, Sendable, Comparable {
    case safe = 0, review = 1, caution = 2
    static func < (a: CleanupRisk, b: CleanupRisk) -> Bool { a.rawValue < b.rawValue }
    var title: String {
        switch self {
        case .safe: return String(localized: "Safe to delete")
        case .review: return String(localized: "Review")
        case .caution: return String(localized: "Careful: may be personal/important")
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
        case .cache: return String(localized: "App caches")
        case .browserCache: return String(localized: "Browser and Electron caches")
        case .logs: return String(localized: "Log files")
        case .developer: return String(localized: "Developer leftovers (Xcode, simulator)")
        case .packageCache: return String(localized: "Package manager caches")
        case .orphan: return String(localized: "Leftovers of removed apps")
        case .unusedApp: return String(localized: "Apps not used for a long time")
        case .oldDownload: return String(localized: "Old downloads")
        case .installer: return String(localized: "Installer files (.dmg/.pkg/.zip)")
        case .largeOld: return String(localized: "Large files untouched for a long time")
        case .duplicate: return String(localized: "Duplicate files")
        case .trash: return String(localized: "Trash")
        case .iosBackup: return String(localized: "iPhone/iPad backups")
        case .iosUpdate: return String(localized: "iOS update files")
        case .mail: return String(localized: "Mail attachment downloads")
        case .messages: return String(localized: "Messages attachments")
        case .nodeModules: return String(localized: "node_modules in old projects")
        case .crashReports: return String(localized: "Crash reports")
        case .savedState: return String(localized: "Saved window states")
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
    var verdict: String      // "delete", "review", "keep" (protocol values; "sil"/"incele"/"koru" in older results)
    var reason: String
    var category: String?

    static func isDelete(_ v: String) -> Bool { v == "delete" || v == "sil" }
    static func isKeep(_ v: String) -> Bool { v == "keep" || v == "koru" }
    /// The verdict as shown to the user, in the app's language.
    static func label(_ v: String) -> String {
        isDelete(v) ? String(localized: "Delete") : isKeep(v) ? String(localized: "Keep") : String(localized: "Review")
    }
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
        progress(String(localized: "Checking caches…"))
        let cachesDir = home + "/Library/Caches"
        for name in (try? fm.contentsOfDirectory(atPath: cachesDir)) ?? [] where !name.hasPrefix(".") {
            let path = cachesDir + "/" + name
            let owner = AppInventory.shared.owner(forFolderName: name)
            let ownerName = owner.app?.name ?? owner.guessedName
            var risk: CleanupRisk = .safe
            var detail = String(localized: "Temporary cache of \(ownerName). If deleted, the app recreates it when needed; the first launch may be a bit slower.")
            if name == "com.apple.bird" || name == "CloudKit" || name == "com.apple.cloudphotod" {
                risk = .review
                detail = String(localized: "iCloud cache. Safe to delete, but files will be downloaded from iCloud again (network use).")
            }
            if name.lowercased().contains("homebrew") {
                detail = String(localized: "Package archives downloaded by Homebrew. Can also be cleaned with `brew cleanup`; completely safe.")
            }
            add(.cache, path, title: String(localized: "\(ownerName) cache"), detail: detail, risk: risk, regenerates: true, minSize: 5_000_000,
                owner: ownerName, installed: owner.app != nil ? true : (owner.bundleLike ? false : nil))
        }

        // 2. Electron / Chromium caches inside Application Support
        progress(String(localized: "Browser and Electron caches…"))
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
                    detail: String(localized: "Web/graphics cache of \(owner.app?.name ?? app). Safe to delete while the app is closed; your sign-ins and settings are not deleted."),
                    risk: .safe, regenerates: true, minSize: 20_000_000, owner: owner.app?.name ?? app, installed: owner.app != nil)
            }
        }

        // 3. Logs and crash reports
        progress(String(localized: "Logs…"))
        add(.logs, home + "/Library/Logs", title: String(localized: "User logs"), detail: String(localized: "Log files kept by apps. Used for troubleshooting; safe to delete."), risk: .safe, regenerates: true, minSize: 20_000_000)
        add(.crashReports, home + "/Library/Logs/DiagnosticReports", title: String(localized: "Crash and diagnostic reports"), detail: String(localized: "Reports of apps that crashed. Only useful when reporting bugs to developers."), risk: .safe, regenerates: true, minSize: 5_000_000)
        add(.savedState, home + "/Library/Saved Application State", title: String(localized: "Saved window states"), detail: String(localized: "Data kept so apps remember their windows when reopened."), risk: .safe, regenerates: true, minSize: 20_000_000)

        // 4. Developer leftovers
        progress(String(localized: "Developer leftovers…"))
        let dev = home + "/Library/Developer"
        add(.developer, dev + "/Xcode/DerivedData", title: "Xcode DerivedData", detail: String(localized: "Xcode build intermediates. Completely safe; projects recreate them on the first build."), risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/iOS DeviceSupport", title: String(localized: "iOS device support files"), detail: String(localized: "Debug symbols for old iOS versions of iPhones you connected. Downloaded again when the device is reconnected."), risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/watchOS DeviceSupport", title: String(localized: "watchOS device support files"), detail: String(localized: "Old watchOS symbols."), risk: .safe, regenerates: true)
        add(.developer, dev + "/Xcode/Archives", title: String(localized: "Xcode archives"), detail: String(localized: "Builds of released apps. May be needed to read crash reports of old versions."), risk: .review, regenerates: false)
        add(.developer, dev + "/CoreSimulator/Caches", title: String(localized: "Simulator caches"), detail: String(localized: "iOS Simulator cache; safe to delete."), risk: .safe, regenerates: true)
        add(.developer, dev + "/CoreSimulator/Devices", title: String(localized: "iOS simulator devices"), detail: String(localized: "Apps and data in the simulators. Unused ones can be cleaned with `xcrun simctl delete unavailable`."), risk: .review, regenerates: false)
        add(.developer, home + "/Library/Containers/com.docker.docker/Data/vms", title: String(localized: "Docker virtual disk"), detail: String(localized: "Docker images and containers live on this virtual disk. If you don't use Docker it frees a lot of space; if you do, prefer `docker system prune`."), risk: .review, regenerates: false)

        // 5. Package manager caches
        progress(String(localized: "Package caches…"))
        let pkg: [(String, String, CleanupRisk)] = [
            (home + "/.npm/_cacache", String(localized: "npm cache"), .safe), (home + "/Library/Caches/Yarn", String(localized: "Yarn cache"), .safe), (home + "/.yarn/berry/cache", String(localized: "Yarn cache"), .safe),
            (home + "/Library/pnpm/store", String(localized: "pnpm store"), .safe), (home + "/.pnpm-store", String(localized: "pnpm store"), .safe), (home + "/.bun/install/cache", String(localized: "Bun cache"), .safe),
            (home + "/.cache/pip", String(localized: "pip cache"), .safe), (home + "/Library/Caches/pip", String(localized: "pip cache"), .safe), (home + "/.gradle/caches", String(localized: "Gradle cache"), .safe),
            (home + "/.m2/repository", String(localized: "Maven repository"), .review), (home + "/.cargo/registry", String(localized: "Cargo (Rust) registry cache"), .safe), (home + "/go/pkg/mod", String(localized: "Go module cache"), .review),
            (home + "/.cocoapods/repos", String(localized: "CocoaPods repos"), .safe), (home + "/Library/Caches/CocoaPods", String(localized: "CocoaPods cache"), .safe),
            (home + "/.cache/huggingface", String(localized: "Hugging Face model downloads"), .review), (home + "/.ollama/models", String(localized: "Ollama AI models"), .review),
            (home + "/Library/Caches/ms-playwright", String(localized: "Playwright browsers"), .safe), (home + "/.cache/puppeteer", String(localized: "Puppeteer browsers"), .safe),
            (home + "/.android/cache", String(localized: "Android cache"), .safe), (home + "/.expo", String(localized: "Expo cache"), .safe),
        ]
        for (p, t, r) in pkg {
            add(.packageCache, p, title: t, detail: r == .safe ? String(localized: "Copies of packages downloaded by developer tools. If deleted, they are downloaded again when needed.") : String(localized: "Can be downloaded again but may be large; keep it if you use it."), risk: r, regenerates: true, minSize: 20_000_000)
        }

        // 6. iOS backups & updates
        progress(String(localized: "iPhone backups…"))
        let backups = appSupport + "/MobileSync/Backup"
        for b in (try? fm.contentsOfDirectory(atPath: backups)) ?? [] where !b.hasPrefix(".") {
            let path = backups + "/" + b
            let info = NSDictionary(contentsOfFile: path + "/Info.plist")
            let device = (info?["Device Name"] as? String) ?? String(localized: "Unknown device")
            let date = info?["Last Backup Date"] as? Date
            let m = measure(path, tree: tree)
            guard m.size > 50_000_000 else { continue }
            let df = DateFormatter(); df.dateStyle = .medium; df.locale = LiveLanguage.locale
            items.append(CleanupItem(kind: .iosBackup, path: path, title: String(localized: "\(device) backup"),
                                     detail: String(localized: "Last backup: \(date.map { df.string(from: $0) } ?? String(localized: "unknown")). Can be deleted if you use iCloud backup or no longer have the device."),
                                     size: m.size, risk: .caution, lastModified: date ?? m.newest, lastUsed: date, ownerApp: "Finder", appInstalled: true, regenerates: false))
        }
        for dir in ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"] {
            add(.iosUpdate, home + "/Library/iTunes/" + dir, title: String(localized: "iOS software updates (\(dir.components(separatedBy: " ").first ?? ""))"), detail: String(localized: ".ipsw files downloaded for device updates. Not needed once the update is done."), risk: .safe, regenerates: true)
        }

        // 7. Mail / Messages
        add(.mail, home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", title: String(localized: "Attachments opened in Mail"), detail: String(localized: "Copies of attachments you previewed in Mail. The originals stay in the emails."), risk: .safe, regenerates: true)
        add(.messages, home + "/Library/Messages/Attachments", title: String(localized: "Messages attachments"), detail: String(localized: "Photos and videos in Messages. They are personal data; rather than deleting them, set Messages > Settings to delete old messages automatically."), risk: .caution, regenerates: false, minSize: 100_000_000)

        // 8. Trash
        add(.trash, home + "/.Trash", title: String(localized: "Trash"), detail: String(localized: "Files you already set aside for deletion. Emptying it frees the space."), risk: .safe, regenerates: false)

        // 9. Downloads
        progress(String(localized: "Downloads…"))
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
                items.append(CleanupItem(kind: .installer, path: path, title: f, detail: String(localized: "Installer/archive file (\(age) days ago). If the app was installed, this file is no longer needed."),
                                         size: m.size, risk: .safe, lastModified: mod, lastUsed: lastUsed, ownerApp: quarantineAgent(path), appInstalled: nil, regenerates: false))
            } else if age >= 90 {
                let m = measure(path, tree: tree)
                guard m.size > 20_000_000 else { continue }
                items.append(CleanupItem(kind: .oldDownload, path: path, title: f, detail: String(localized: "A download not opened for \(age) days."),
                                         size: m.size, risk: .review, lastModified: mod, lastUsed: lastUsed, ownerApp: quarantineAgent(path), appInstalled: nil, regenerates: false))
            }
        }

        // 10. Orphaned app data
        progress(String(localized: "Looking for leftovers of removed apps…"))
        let orphanRoots: [(String, String)] = [
            (appSupport, String(localized: "Application Support")), (cachesDir, String(localized: "Cache")), (home + "/Library/Containers", String(localized: "Container")),
            (home + "/Library/Group Containers", String(localized: "Group container")), (home + "/Library/HTTPStorages", String(localized: "HTTP storage")),
            (home + "/Library/WebKit", String(localized: "WebKit data")), (home + "/Library/Logs", String(localized: "Log")), (home + "/Library/Preferences", String(localized: "Preference file")),
            (home + "/Library/Saved Application State", String(localized: "Window state")), (home + "/Library/Application Scripts", String(localized: "App scripts")),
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
                                            ? String(localized: "The app that created this data (\((p as NSString).lastPathComponent)) is no longer installed on your computer. It can be deleted unless you plan to install the app again. (\(e.kinds.sorted().joined(separator: ", ")))")
                                            : String(localized: "No installed app named ‘\(display)’ was found. It may be left over from a removed app; look at its contents and decide."),
                                         size: m.size, risk: e.bundleLike ? .review : .caution, lastModified: m.newest, lastUsed: nil,
                                         ownerApp: display, appInstalled: false, regenerates: false))
            }
        }

        // 11. Unused apps
        progress(String(localized: "Unused apps…"))
        for app in AppInventory.shared.apps where !app.isSystem && !app.isApple && app.path.hasPrefix("/Applications") {
            guard let last = app.lastUsed else { continue }
            let days = Int(now.timeIntervalSince(last) / 86400)
            guard days >= 120 else { continue }
            let m = measure(app.path, tree: tree)
            guard m.size > 50_000_000 else { continue }
            items.append(CleanupItem(kind: .unusedApp, path: app.path, title: app.name, detail: String(localized: "Not opened for \(days) days. If you remove it, you can also clean up its support files from the Apps tab."),
                                     size: m.size, risk: .review, lastModified: m.newest, lastUsed: last, ownerApp: app.name, appInstalled: true, regenerates: false))
        }

        // 12. Tree-based analyses
        if let tree {
            progress(String(localized: "Large and old files…"))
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
                largeOld.append(CleanupItem(kind: .largeOld, path: p, title: tree.name(i), detail: String(localized: "A large file not opened or changed for \(days) days."),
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
                                      detail: String(localized: "The project hasn't changed for \(days) days. One `npm install` brings it back."),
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
