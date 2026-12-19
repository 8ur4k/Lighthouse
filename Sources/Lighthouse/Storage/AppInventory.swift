import Foundation
import AppKit
import CoreServices

/// Installed applications, their bundle identifiers and last-use dates (from Spotlight metadata).
struct InstalledApp: Identifiable, Sendable, Hashable {
    var id: String { path }
    var path: String
    var name: String
    var bundleID: String?
    var version: String?
    var lastUsed: Date?
    var useCount: Int?
    var isApple: Bool
    var isSystem: Bool
    var size: Int64 = 0
    var leftoverSize: Int64 = 0
    var leftovers: [String] = []
}

final class AppInventory: @unchecked Sendable {
    static let shared = AppInventory()

    private let lock = NSLock()
    private(set) var apps: [InstalledApp] = []
    private var byBundle: [String: InstalledApp] = [:]
    private var byName: [String: InstalledApp] = [:]
    private var loadedAt: Date?

    func refreshIfNeeded() {
        lock.lock()
        let stale = loadedAt.map { Date().timeIntervalSince($0) > 300 } ?? true
        lock.unlock()
        if stale { refresh() }
    }

    func refresh() {
        var paths = Set<String>()
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let roots = ["/Applications", "/Applications/Utilities", home + "/Applications", "/System/Applications", "/System/Applications/Utilities"]
        for r in roots {
            for item in (try? fm.contentsOfDirectory(atPath: r)) ?? [] where item.hasSuffix(".app") {
                paths.insert(r + "/" + item)
            }
            // one level of sub-folders (e.g. /Applications/Adobe Photoshop 2025/...)
            for item in (try? fm.contentsOfDirectory(atPath: r)) ?? [] where !item.hasSuffix(".app") && !item.hasPrefix(".") {
                let sub = r + "/" + item
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue {
                    for s in (try? fm.contentsOfDirectory(atPath: sub)) ?? [] where s.hasSuffix(".app") { paths.insert(sub + "/" + s) }
                }
            }
        }
        // Spotlight finds apps anywhere else (Homebrew casks, Setapp, developer builds...)
        let mdfind = Shell.run("/usr/bin/mdfind", ["kMDItemContentType == 'com.apple.application-bundle'"], timeout: 8)
        for line in mdfind.split(separator: "\n") {
            let p = String(line)
            if p.contains("/Contents/") || p.hasPrefix("/Volumes/") || p.contains("/.Trash/") || p.contains("/Library/Developer/") { continue }
            paths.insert(p)
        }

        var list: [InstalledApp] = []
        for p in paths {
            let b = Bundle(path: p)
            let name = fm.displayName(atPath: p).replacingOccurrences(of: ".app", with: "")
            var lastUsed: Date?
            var useCount: Int?
            if let item = MDItemCreate(kCFAllocatorDefault, p as CFString) {
                lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
                useCount = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue
            }
            let bid = b?.bundleIdentifier
            list.append(InstalledApp(path: p, name: name, bundleID: bid,
                                     version: b?.infoDictionary?["CFBundleShortVersionString"] as? String,
                                     lastUsed: lastUsed, useCount: useCount,
                                     isApple: bid?.hasPrefix("com.apple.") ?? false,
                                     isSystem: p.hasPrefix("/System/")))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        var bb: [String: InstalledApp] = [:]
        var bn: [String: InstalledApp] = [:]
        for a in list {
            if let id = a.bundleID?.lowercased() { bb[id] = a }
            bn[AppInventory.normalize(a.name)] = a
        }
        lock.lock()
        apps = list
        byBundle = bb
        byName = bn
        loadedAt = Date()
        lock.unlock()
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "").replacingOccurrences(of: ".app", with: "")
    }

    func app(bundleID: String) -> InstalledApp? {
        lock.lock(); defer { lock.unlock() }
        return byBundle[bundleID.lowercased()]
    }

    /// Best-effort owner for a folder name found in ~/Library (bundle id or app name).
    func owner(forFolderName raw: String) -> (app: InstalledApp?, bundleLike: Bool, guessedName: String) {
        var name = raw
        for suffix in [".plist", ".savedState", ".binarycookies", ".sqlite"] where name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        let parts = name.split(separator: ".")
        let bundleLike = parts.count >= 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
        lock.lock(); defer { lock.unlock() }
        if bundleLike {
            // strip team prefix used by group containers: "UBF8T346G9.com.microsoft.x" / "group.com.x"
            var comps = parts.map(String.init)
            if comps.first == "group" { comps.removeFirst() }
            if let f = comps.first, f.count == 10, f == f.uppercased(), f.allSatisfy({ $0.isLetter || $0.isNumber }) { comps.removeFirst() }
            var probe = comps
            while probe.count >= 2 {
                let id = probe.joined(separator: ".").lowercased()
                if let a = byBundle[id] { return (a, true, a.name) }
                // any installed app whose bundle id starts with this id (e.g. com.google.Chrome.helper)
                if probe.count >= 3, let a = byBundle.first(where: { $0.key.hasPrefix(id + ".") || id.hasPrefix($0.key + ".") })?.value { return (a, true, a.name) }
                probe.removeLast()
            }
            let guess = comps.dropFirst(min(2, max(0, comps.count - 1))).joined(separator: " ")
            return (nil, true, guess.isEmpty ? name : guess)
        }
        let n = AppInventory.normalize(name)
        if let a = byName[n] { return (a, false, a.name) }
        let aliases: [String: String] = ["code": "visualstudiocode", "google": "googlechrome", "chrome": "googlechrome", "brave": "bravebrowser",
                                         "bravesoftware": "bravebrowser", "microsoftedge": "microsoftedge", "zoom": "zoom.us", "slack": "slack",
                                         "teams": "microsoftteams", "msteams": "microsoftteams", "obs": "obs", "iterm2": "iterm", "jetbrains": "intellijidea"]
        if let alias = aliases[n], let a = byName[alias] ?? byName.first(where: { $0.key.hasPrefix(alias) })?.value { return (a, false, a.name) }
        if n.count >= 4, let a = byName.first(where: { $0.key.hasPrefix(n) || n.hasPrefix($0.key) && $0.key.count >= 4 })?.value { return (a, false, a.name) }
        return (nil, false, name)
    }
}
