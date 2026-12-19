import Foundation
import SwiftUI

/// What kind of place an installer touched; decides the label, the icon and how much it matters.
enum InstallCategory: String, Codable, CaseIterable, Sendable {
    case app, launchAgent, launchDaemon, helperTool, systemExtension, plugin, support, preferences, container, cache, logs,
         cli, shell, systemConfig, receipt, fonts, frameworks, userAccount, temp, other, hidden

    var title: String {
        switch self {
        case .app: return String(localized: "Apps")
        case .launchAgent: return String(localized: "Run at login")
        case .launchDaemon: return String(localized: "Background services (administrator)")
        case .helperTool: return String(localized: "Privileged helpers")
        case .systemExtension: return String(localized: "System extensions and drivers")
        case .plugin: return String(localized: "Plug-ins")
        case .support: return String(localized: "App data")
        case .preferences: return String(localized: "Preference files")
        case .container: return String(localized: "App containers")
        case .cache: return String(localized: "Caches")
        case .logs: return String(localized: "Log files")
        case .cli: return String(localized: "Command line tools")
        case .shell: return String(localized: "Terminal (shell) settings")
        case .systemConfig: return String(localized: "System settings")
        case .receipt: return String(localized: "Package receipts")
        case .fonts: return String(localized: "Fonts")
        case .frameworks: return String(localized: "Shared libraries")
        case .userAccount: return String(localized: "User accounts")
        case .temp: return String(localized: "Temporary files")
        case .other: return String(localized: "Other locations")
        case .hidden: return String(localized: "Hidden items in your home folder")
        }
    }

    var symbol: String {
        switch self {
        case .app: return "app.badge.fill"
        case .launchAgent: return "person.badge.clock.fill"
        case .launchDaemon: return "gearshape.2.fill"
        case .helperTool: return "key.fill"
        case .systemExtension: return "cpu.fill"
        case .plugin: return "puzzlepiece.extension.fill"
        case .support: return "folder.fill"
        case .preferences: return "slider.horizontal.3"
        case .container: return "shippingbox.fill"
        case .cache: return "tray.full.fill"
        case .logs: return "doc.text.fill"
        case .cli: return "terminal.fill"
        case .shell: return "terminal"
        case .systemConfig: return "gearshape.fill"
        case .receipt: return "doc.plaintext.fill"
        case .fonts: return "textformat"
        case .frameworks: return "books.vertical.fill"
        case .userAccount: return "person.crop.circle.badge.plus"
        case .temp: return "clock.arrow.circlepath"
        case .other: return "questionmark.folder.fill"
        case .hidden: return "eye.slash.fill"
        }
    }

    var color: Color {
        switch risk {
        case 2: return .orange
        case 1: return .yellow
        default:
            switch self {
            case .app: return .blue
            case .temp: return .gray
            default: return .teal
            }
        }
    }

    /// 2 = changes how the Mac starts or runs (worth a look), 1 = worth knowing, 0 = ordinary app data.
    var risk: Int {
        switch self {
        case .launchAgent, .launchDaemon, .helperTool, .systemExtension, .shell, .systemConfig, .userAccount: return 2
        case .plugin, .cli, .frameworks, .hidden: return 1
        default: return 0
        }
    }

    var explanation: String {
        switch self {
        case .app: return String(localized: "The program itself.")
        case .launchAgent: return String(localized: "A program definition that runs on its own when you log in. It can run in the background even if you don't open the app.")
        case .launchDaemon: return String(localized: "A service that runs with administrator (root) rights while the Mac starts, before you log in.")
        case .helperTool: return String(localized: "A helper program that runs with administrator rights. The app uses it to change the system without asking for a password.")
        case .systemExtension: return String(localized: "A driver / extension hooked deep into the system (network filter, virtual device, kernel extension…).")
        case .plugin: return String(localized: "A part loaded into other programs (audio plug-in, Quick Look, Spotlight, input method…).")
        case .support: return String(localized: "The app's own data, settings folders and downloaded components.")
        case .preferences: return String(localized: "Files where the app keeps its settings.")
        case .container: return String(localized: "Own folders of sandboxed apps.")
        case .cache: return String(localized: "Temporary data kept for speed; it can be deleted.")
        case .logs: return String(localized: "Log files kept by the app.")
        case .cli: return String(localized: "Commands you can run from Terminal.")
        case .shell: return String(localized: "Files Terminal reads every time it opens. If they change, Terminal behaves differently (e.g. PATH).")
        case .systemConfig: return String(localized: "System settings under /etc (hosts, PATH, sudoers…).")
        case .receipt: return String(localized: "The record macOS keeps of which package was installed.")
        case .fonts: return String(localized: "New fonts.")
        case .frameworks: return String(localized: "Libraries shared by several programs.")
        case .userAccount: return String(localized: "The installation created a new user/group account (usually a hidden account for services).")
        case .temp: return String(localized: "Temporary files used during installation, mostly deleted.")
        case .other: return String(localized: "Locations outside the ones above.")
        case .hidden: return String(localized: "Items whose name starts with a dot directly in your home folder, which Finder does not show. Developer tools keep their settings there; hidden programs placed there are a common trick of malware.")
        }
    }

    /// Can a "clean uninstall" remove an item of this kind that the install created?
    var removable: Bool {
        switch self {
        case .temp, .receipt, .userAccount, .systemConfig, .shell: return false
        default: return true
        }
    }
}

enum InstallItemStatus: String, Codable, Sendable {
    case created, modified, deleted, temporary

    var title: String {
        switch self {
        case .created: return String(localized: "Added")
        case .modified: return String(localized: "Changed")
        case .deleted: return String(localized: "Deleted")
        case .temporary: return String(localized: "Temporary")
        }
    }
    var color: Color {
        switch self {
        case .created: return .green
        case .modified: return .yellow
        case .deleted: return .red
        case .temporary: return .gray
        }
    }
}

/// One place the install touched (a whole app bundle, a support folder, a launch plist…), all its files folded in.
struct InstallItem: Codable, Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var category: InstallCategory
    var status: InstallItemStatus
    var size: Int64 = 0
    /// How many writes / creations / deletions happened inside it.
    var touches: Int = 0
    var processes: [String] = []
    var firstSeen: Date
    var lastSeen: Date
    /// A launch plist's program and schedule, a receipt's package id…
    var detail: String?
    var removedAt: Date?
    /// An older version was there before the install and was replaced (status `created`).
    var replaced: Bool?
    /// A copy of how it was before the install (deleted, replaced or changed items), to put back on uninstall.
    var backup: InstallBackup?
    /// Why no copy was kept (too large, helper missing…).
    var backupNote: String?
    /// Appeared after the report was finished (found while following the app).
    var later: Bool?
    /// Writes inside it after the report was finished.
    var laterTouches: Int?
    var laterSeen: Date?
    /// The programs that wrote it, with who signed them (Endpoint Security only).
    var writers: [InstallWriter]?
    /// Whether the writes were proven to come from the installation's own processes (`install`) or only from Apple's
    /// programs (`system`). Nil: recorded with fs_usage, or no writer seen.
    var origin: InstallOrigin?

    /// It was there before the install: putting the backup back undoes what the install did to it.
    var existedBefore: Bool { status == .deleted || status == .modified || replaced == true }
}

/// The copy of an item as it was when the recording started (from an APFS snapshot).
struct InstallBackup: Codable, Hashable, Sendable {
    var size: Int64
    /// Kept by the helper (outside the home folder, root-only place) or by the app (data folder).
    var byHelper: Bool
    var savedAt: Date
    var restoredAt: Date?
}

/// Why a change after the report counts for it.
enum InstallLaterReason: String, Codable, Sendable {
    case ownItemChanged, ownItemDeleted, ownLaunchItemChanged, appChanged, newItemNamed, newLaunchItemRunsApp, shellMentions

    var title: String {
        switch self {
        case .ownItemChanged: return String(localized: "Changed a file it installed")
        case .ownItemDeleted: return String(localized: "Something it installed was deleted")
        case .ownLaunchItemChanged: return String(localized: "Its background item was changed")
        case .appChanged: return String(localized: "The app's own program files changed (an update?)")
        case .newItemNamed: return String(localized: "New item with the app's name")
        case .newLaunchItemRunsApp: return String(localized: "New background item that runs the app's files")
        case .shellMentions: return String(localized: "Terminal setting changed to mention the app")
        }
    }
    /// Worth a notification.
    var serious: Bool {
        switch self {
        case .newLaunchItemRunsApp, .shellMentions, .ownLaunchItemChanged: return true
        default: return false
        }
    }
}

/// A change found while following an installed app after its report was finished.
struct InstallLaterChange: Codable, Hashable, Sendable {
    var t: Date
    var path: String
    var item: String
    var op: String
    var category: InstallCategory
    var reason: InstallLaterReason
    var count: Int = 1
}

/// What the AI said about a report (only metadata was sent).
struct InstallAIReview: Codable, Hashable, Sendable {
    var date: Date
    var result: AIExplanation
    var flagged: [InstallAIFlag]
}

struct InstallAIFlag: Codable, Hashable, Sendable {
    var path: String
    var reason: String
    /// "low" / "medium" / "high" (stored in English, shown translated).
    var risk: String
}

/// A raw file event shown in the report's timeline.
struct InstallEvent: Codable, Hashable, Sendable {
    var t: Date
    var process: String
    var op: String
    var path: String
    var item: String
}

struct InstallSubject: Codable, Hashable, Sendable {
    var path: String
    var name: String
    var bundleID: String?
    var version: String?
    var signer: String?
    var size: Int64 = 0
}

struct InstallHost: Codable, Hashable, Sendable {
    var host: String
    var process: String
    var bytes: Int64
}

struct InstallReceipt: Codable, Hashable, Sendable {
    var id: String
    var version: String?
    var location: String?
    var files: Int
}

struct InstallLoginItem: Codable, Hashable, Sendable {
    var name: String
    var detail: String
}

struct InstallShellChange: Codable, Hashable, Sendable {
    var path: String
    var added: [String]
    var removed: [String]
    /// The file as it was before (only small text files), so it can be put back.
    var before: String?
    var restoredAt: Date?
}

struct InstallPhase: Codable, Hashable, Sendable {
    var title: String
    var start: Date
    var end: Date?
}

enum InstallTrigger: String, Codable, Sendable {
    case manual, diskImage, package, newApp, openedFile, firstLaunch, lab

    var title: String {
        switch self {
        case .manual: return String(localized: "Started by hand")
        case .diskImage: return String(localized: "Disk image (.dmg) opened")
        case .package: return String(localized: "Installer package (.pkg) ran")
        case .newApp: return String(localized: "New app appeared")
        case .openedFile: return String(localized: "Opened while watching")
        case .firstLaunch: return String(localized: "First launch")
        case .lab: return String(localized: "Tried in the Analysis Lab")
        }
    }
    var symbol: String {
        switch self {
        case .manual: return "record.circle"
        case .diskImage: return "externaldrive.fill"
        case .package: return "shippingbox.fill"
        case .newApp: return "app.badge.fill"
        case .openedFile: return "doc.viewfinder"
        case .firstLaunch: return "play.circle.fill"
        case .lab: return "testtube.2"
        }
    }
}

struct InstallReport: Codable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var trigger: InstallTrigger
    var triggerDetail: String?
    var started: Date
    var ended: Date?
    var phases: [InstallPhase] = []
    var subjects: [InstallSubject] = []
    var items: [InstallItem] = []
    var events: [InstallEvent] = []
    var eventCount = 0
    var otherEventCount = 0
    var processes: [String: Int] = [:]
    var hosts: [InstallHost] = []
    var receipts: [InstallReceipt] = []
    var loginItems: [InstallLoginItem] = []
    var shellChanges: [InstallShellChange] = []
    /// No privileged helper: only the before/after comparison of known places.
    var fileWatchMissing = false
    /// How processes were identified: "endpointSecurity" (exact, with the process tree) or "fsUsage" (names only).
    var trace: String?
    /// Endpoint Security events the kernel dropped / the helper left out over its cap during the recording.
    var traceLost: Int?
    var traceCapped: Int?
    /// Why Endpoint Security was not used.
    var traceNote: String?
    /// Changes other, already installed software made during the recording: proven unrelated, kept out of the items.
    var unrelated: [InstallUnrelated]?
    var pinned = false
    var firstLaunchRecorded = false
    var uninstalledAt: Date?
    /// Following the app after the report: until when, and whether the user stopped it.
    var followUntil: Date?
    var followStopped: Bool?
    var later: [InstallLaterChange]?
    var aiReview: InstallAIReview?
    /// Set for a report made in the Analysis Lab: nothing of it is on this Mac (no removal, no following).
    var lab: InstallLabInfo?
    /// Why nothing could be backed up (no helper, snapshot failed…).
    var backupNote: String?

    static let maxEvents = 8000

    var meaningfulItems: [InstallItem] { items.filter { $0.category != .temp } }
    var created: [InstallItem] { items.filter { $0.status == .created && $0.category != .temp } }
    var addedSize: Int64 { created.reduce(0) { $0 + $1.size } }
    var riskyItems: [InstallItem] { items.filter { $0.category.risk >= 2 && $0.status != .temporary } }
    var duration: TimeInterval { (ended ?? Date()).timeIntervalSince(started) }
    var removableItems: [InstallItem] {
        // A replaced item was there before the install (another app's file): never removed, only put back from its copy.
        items.filter { $0.status == .created && $0.replaced != true && $0.category.removable && $0.removedAt == nil && !InstallPaths.isSystemManaged($0.path)
            && FileManager.default.fileExists(atPath: $0.path) }
    }
    var laterChanges: [InstallLaterChange] { later ?? [] }
    var isFollowing: Bool { uninstalledAt == nil && followStopped != true && (followUntil ?? .distantPast) > Date() }
    var backedUpItems: [InstallItem] { items.filter { $0.backup != nil } }
    var backupSize: Int64 { items.reduce(0) { $0 + ($1.backup?.size ?? 0) } }
    /// Items whose earlier version can be put back.
    var restorableItems: [InstallItem] { items.filter { $0.backup != nil && $0.backup?.restoredAt == nil } }
    var hasUndo: Bool { !removableItems.isEmpty || !restorableItems.isEmpty }
}

/// Maps a path to the item it belongs to (the first folder/file under a known place) and the kind of place.
enum InstallPaths {
    static let home = NSHomeDirectory()

    struct Root {
        let prefix: String
        let category: InstallCategory
        /// The before/after listing covers this folder.
        let snapshot: Bool
    }

    static let roots: [Root] = {
        let h = home
        var r: [Root] = [
            Root(prefix: "/Applications/", category: .app, snapshot: true),
            Root(prefix: h + "/Applications/", category: .app, snapshot: true),
            Root(prefix: "/Library/LaunchAgents/", category: .launchAgent, snapshot: true),
            Root(prefix: h + "/Library/LaunchAgents/", category: .launchAgent, snapshot: true),
            Root(prefix: "/Library/LaunchDaemons/", category: .launchDaemon, snapshot: true),
            Root(prefix: "/Library/PrivilegedHelperTools/", category: .helperTool, snapshot: true),
            Root(prefix: "/Library/Extensions/", category: .systemExtension, snapshot: true),
            Root(prefix: "/Library/SystemExtensions/", category: .systemExtension, snapshot: false),
            Root(prefix: "/Library/DriverExtensions/", category: .systemExtension, snapshot: true),
            Root(prefix: "/Library/Audio/Plug-Ins/HAL/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Audio/Plug-Ins/Components/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Audio/Plug-Ins/VST/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Audio/Plug-Ins/VST3/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/Audio/Plug-Ins/Components/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Internet Plug-Ins/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Input Methods/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/Input Methods/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/QuickLook/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/QuickLook/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Spotlight/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/PreferencePanes/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/PreferencePanes/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Screen Savers/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/Screen Savers/", category: .plugin, snapshot: true),
            Root(prefix: h + "/Library/Services/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Services/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/ColorPickers/", category: .plugin, snapshot: true),
            Root(prefix: "/Library/Application Support/", category: .support, snapshot: true),
            Root(prefix: h + "/Library/Application Support/", category: .support, snapshot: true),
            Root(prefix: "/Library/Preferences/", category: .preferences, snapshot: true),
            Root(prefix: h + "/Library/Preferences/", category: .preferences, snapshot: true),
            Root(prefix: h + "/Library/Containers/", category: .container, snapshot: true),
            Root(prefix: h + "/Library/Group Containers/", category: .container, snapshot: true),
            Root(prefix: "/Library/Caches/", category: .cache, snapshot: true),
            Root(prefix: h + "/Library/Caches/", category: .cache, snapshot: true),
            Root(prefix: h + "/Library/HTTPStorages/", category: .cache, snapshot: true),
            Root(prefix: h + "/Library/WebKit/", category: .cache, snapshot: true),
            Root(prefix: h + "/Library/Saved Application State/", category: .cache, snapshot: true),
            Root(prefix: h + "/Library/Cookies/", category: .cache, snapshot: false),
            Root(prefix: "/Library/Logs/", category: .logs, snapshot: true),
            Root(prefix: h + "/Library/Logs/", category: .logs, snapshot: true),
            Root(prefix: "/usr/local/bin/", category: .cli, snapshot: true),
            Root(prefix: "/usr/local/sbin/", category: .cli, snapshot: true),
            Root(prefix: "/usr/local/lib/", category: .cli, snapshot: true),
            Root(prefix: "/usr/local/share/", category: .cli, snapshot: true),
            Root(prefix: "/usr/local/", category: .cli, snapshot: true),
            Root(prefix: "/opt/homebrew/bin/", category: .cli, snapshot: false),
            Root(prefix: "/opt/", category: .cli, snapshot: true),
            Root(prefix: h + "/.local/bin/", category: .cli, snapshot: true),
            // Dot entries directly in the home folder (Finder hides them): the shortest prefix, so every longer root wins.
            Root(prefix: h + "/.", category: .hidden, snapshot: true),
            Root(prefix: "/private/etc/paths.d/", category: .systemConfig, snapshot: true),
            Root(prefix: "/private/etc/", category: .systemConfig, snapshot: false),
            Root(prefix: "/private/var/db/receipts/", category: .receipt, snapshot: true),
            Root(prefix: "/Library/Receipts/", category: .receipt, snapshot: true),
            Root(prefix: "/private/var/db/dslocal/nodes/Default/users/", category: .userAccount, snapshot: false),
            Root(prefix: "/private/var/db/dslocal/nodes/Default/groups/", category: .userAccount, snapshot: false),
            Root(prefix: "/Library/Fonts/", category: .fonts, snapshot: true),
            Root(prefix: h + "/Library/Fonts/", category: .fonts, snapshot: true),
            Root(prefix: "/Library/Frameworks/", category: .frameworks, snapshot: true),
            Root(prefix: "/Users/Shared/", category: .support, snapshot: true),
            Root(prefix: "/private/var/folders/", category: .temp, snapshot: false),
            Root(prefix: "/private/tmp/", category: .temp, snapshot: false),
            Root(prefix: "/private/var/tmp/", category: .temp, snapshot: false),
            Root(prefix: h + "/Library/Application Support/CrashReporter/", category: .logs, snapshot: false),
        ]
        r.sort { $0.prefix.count > $1.prefix.count }
        return r
    }()

    /// Terminal start-up files (kept whole before a recording so changes can be shown and undone).
    static let shellFiles: [String] = [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bash_profile", ".bashrc", ".profile",
                                       ".config/fish/config.fish"].map { home + "/" + $0 }

    /// Places nothing interesting happens in (system bookkeeping, Spotlight, our own data…).
    static let noisePrefixes: [String] = [
        "/dev/", "/System/", "/private/var/db/uuidtext", "/private/var/db/diagnostics", "/private/var/db/analyticsd",
        "/private/var/db/lsd", "/private/var/db/mds", "/private/var/db/xprotect", "/private/var/db/fpsd", "/private/var/db/BootCaches",
        "/private/var/db/oah", "/private/var/db/SystemPolicy", "/private/var/db/DetachedSignatures", "/private/var/protected",
        "/private/var/log/", "/private/var/db/powerlog", "/private/var/db/spindump", "/private/var/vm/", "/private/var/run/",
        "/Library/Caches/com.apple.", "/Library/Logs/DiagnosticReports", "/.Spotlight-V100", "/.fseventsd", "/Volumes/",
        "/private/var/db/CoreDuet", "/private/var/db/biome", "/private/var/db/locationd", "/private/var/db/timed",
        home + "/Library/Caches/com.apple.", home + "/Library/Biome", home + "/Library/Metadata", home + "/Library/Assistant",
        home + "/Library/Application Support/Lighthouse", home + "/Library/Application Support/Watchtower", home + "/Library/Logs/Watchtower", home + "/Library/Suggestions",
        home + "/Library/Application Support/com.apple.", home + "/Library/Containers/com.apple.", home + "/Library/Group Containers/group.com.apple.",
        home + "/Library/Caches/CloudKit", home + "/Library/Mail", home + "/Library/Messages", home + "/Library/Safari",
        home + "/Library/Daemon Containers", home + "/Library/IntelligencePlatform", home + "/Library/Trial",
        home + "/Library/Preferences/com.apple.", "/Library/Preferences/com.apple.", "/private/var/db/dslocal/nodes/Default/sqlindex",
        home + "/.zsh_history", home + "/.bash_history", home + "/.zsh_sessions", home + "/Library/Accounts",
        home + "/Library/DuetExpertCenter", home + "/Library/Photos", home + "/Library/Calendars", home + "/Library/Reminders",
        home + "/Library/PersonalizationPortrait", home + "/Library/Shortcuts", home + "/Library/Sharing", home + "/Library/Keychains",
        "/private/var/db/com.apple.", "/Library/Application Support/Apple", "/Library/Application Support/com.apple.",
    ]

    /// Writes in these places are always part of the report, whoever makes them.
    static let sensitivePrefixes: [String] = [
        "/Applications/", home + "/Applications/", "/Library/LaunchAgents/", home + "/Library/LaunchAgents/", "/Library/LaunchDaemons/",
        "/Library/PrivilegedHelperTools/", "/Library/Extensions/", "/Library/SystemExtensions/", "/Library/DriverExtensions/",
        "/private/etc/", "/usr/local/", "/opt/", "/private/var/db/receipts/", "/Library/Audio/Plug-Ins/",
        "/private/var/db/dslocal/nodes/Default/users/", "/private/var/db/dslocal/nodes/Default/groups/", "/Library/Input Methods/",
        "/Library/Frameworks/",
    ]

    /// System processes left out of a recording's trace (the helper accepts only names from its own list).
    static let excludedProcesses = ["kernel_task", "mds", "mds_stores", "mdworker", "mdworker_shared", "fseventsd", "corespotlightd",
                                    "Spotlight", "logd", "powerlogHelperd", "spindump", "WindowServer", "bird", "cloudd", "photoanalysisd",
                                    "mediaanalysisd", "suggestd", "knowledge-agent", "biomesyncd", "BiomeAgent", "duetexpertd", "triald",
                                    "searchpartyd", "symptomsd", "trustd", "analyticsd", "coreduetd", "contextstored", "parsecd", "dasd", "lsd"]

    /// Places whose writes the helper sends first during a recording.
    static let focusPrefixes: [String] = {
        var p = Set(sensitivePrefixes)
        for r in roots where r.category != .temp { p.insert(r.prefix) }
        for f in shellFiles { p.insert(f) }
        return Array(p)
    }()

    static func normalize(_ raw: String) -> String {
        var p = raw
        if p.hasPrefix("/System/Volumes/Data/") { p = String(p.dropFirst("/System/Volumes/Data".count)) }
        if p.hasPrefix("/var/") { p = "/private" + p }
        else if p.hasPrefix("/tmp/") { p = "/private" + p }
        else if p.hasPrefix("/etc/") { p = "/private" + p }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    static func isNoise(_ p: String) -> Bool {
        if p.contains("/.git/") { return true }
        if p.hasSuffix("/.DS_Store") || p.contains("/.Spotlight-V100") || p.contains("/.TemporaryItems") { return true }
        if p.hasPrefix("/Applications/") || p.hasPrefix("/Library/Application Support/") && !p.hasPrefix("/Library/Application Support/Apple") {
            return false
        }
        return noisePrefixes.contains { p.hasPrefix($0) }
    }

    /// macOS's own bookkeeping inside install places: hidden entries (`/Library/SystemExtensions/.staging`,
    /// `/Library/Receipts/.InstallHistory…`) and system extensions, which only `sysextd` may remove. Never offered for removal.
    static func isSystemManaged(_ p: String) -> Bool {
        if p.hasPrefix("/Library/SystemExtensions/") || p.hasPrefix("/Library/Apple/") { return true }
        // Hidden bookkeeping of macOS sits in root places (/Library, /private); a hidden item in a home or /Users/Shared is
        // an app's own and stays removable (malware likes hiding there).
        guard !shellFiles.contains(p), p.hasPrefix("/Library/") || p.hasPrefix("/private/") else { return false }
        let name = (p as NSString).lastPathComponent
        return name.hasPrefix(".") && roots.contains { p.hasPrefix($0.prefix) && $0.category != .cli }
    }

    static func isSensitive(_ p: String) -> Bool {
        sensitivePrefixes.contains { p.hasPrefix($0) } || shellFiles.contains(p)
    }

    /// The item key (folder/file directly under a known place) and its kind.
    static func classify(_ p: String) -> (key: String, category: InstallCategory, root: Root?) {
        if shellFiles.contains(p) { return (p, .shell, nil) }
        for r in roots where p.hasPrefix(r.prefix) {
            if r.category == .temp { return ("§temp", .temp, r) }
            let rest = p.dropFirst(r.prefix.count)
            guard let first = rest.split(separator: "/", omittingEmptySubsequences: true).first else { return (p, r.category, r) }
            var key = r.prefix + first
            // A folder of apps (/Applications/Adobe Foo/Foo.app): the .app inside is the item.
            if r.category == .app, !first.hasSuffix(".app"), let second = rest.split(separator: "/").dropFirst().first, second.hasSuffix(".app") {
                key += "/" + second
            }
            var cat = r.category
            if r.category == .receipt { key = key.replacingOccurrences(of: ".bom", with: "").replacingOccurrences(of: ".plist", with: "") }
            if r.category == .app && !key.hasSuffix(".app") && !first.hasSuffix(".app") { cat = .app }
            return (key, cat, r)
        }
        // Elsewhere: the containing folder groups its files.
        let parent = (p as NSString).deletingLastPathComponent
        return (parent.isEmpty ? p : parent, .other, nil)
    }

    static func display(_ p: String) -> String {
        if p == "§temp" { return String(localized: "Temporary folders") }
        var s = p
        if s.hasPrefix(home) { s = "~" + s.dropFirst(home.count) }
        if s.hasPrefix("/private/etc/") { s = String(s.dropFirst("/private".count)) }
        return s
    }

    /// Item keys created by snapshot listings: every entry directly under a snapshot root (the receipt bom/plist pair
    /// folds into one key, like `classify`).
    static func snapshot() -> [String: Date] {
        let fm = FileManager.default
        var out: [String: Date] = [:]
        for r in roots where r.snapshot {
            if r.category == .hidden {
                for n in (try? fm.contentsOfDirectory(atPath: home)) ?? [] where n.hasPrefix(".") && n.count > 1 {
                    let key = home + "/" + n
                    guard !shellFiles.contains(key), !isNoise(key) else { continue }
                    out[key] = birth(key)
                }
                continue
            }
            guard let names = try? fm.contentsOfDirectory(atPath: String(r.prefix.dropLast())) else { continue }
            for n in names where !n.hasPrefix(".") || r.category == .cli {
                var key = r.prefix + n
                if r.category == .receipt { key = key.replacingOccurrences(of: ".bom", with: "").replacingOccurrences(of: ".plist", with: "") }
                if r.category == .app, !n.hasSuffix(".app"), let inner = try? fm.contentsOfDirectory(atPath: key) {
                    for i in inner where i.hasSuffix(".app") { out[key + "/" + i] = birth(key + "/" + i) }
                }
                out[key] = birth(key)
            }
        }
        for f in shellFiles where fm.fileExists(atPath: f) { out[f] = birth(f) }
        return out
    }

    static func isUnderSnapshotRoot(_ key: String) -> Bool {
        if shellFiles.contains(key) { return true }
        return roots.contains { $0.snapshot && key.hasPrefix($0.prefix) && !key.dropFirst($0.prefix.count).contains("/") }
            || roots.contains { $0.snapshot && $0.category == .app && key.hasPrefix($0.prefix) && key.hasSuffix(".app") }
    }

    static func birth(_ p: String) -> Date {
        var st = stat()
        guard lstat(p, &st) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec) + TimeInterval(st.st_birthtimespec.tv_nsec) / 1e9)
    }

    static func exists(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) == 0
    }

    /// Allocated size of a file or folder (not following links).
    static func size(of path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return Int64(st.st_blocks) * 512 }
        var total: Int64 = 0
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) {
            for case let u as URL in e {
                if let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { total += Int64(v.totalFileAllocatedSize ?? 0) }
            }
        }
        return total
    }
}
