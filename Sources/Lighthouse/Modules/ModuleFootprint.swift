import Foundation
import AppKit
import LighthouseKit
import LighthouseReplayKit

/// Everything a module leaves on the Mac, split in two:
/// - its vault: what it recorded or saved for the user (clips, reports, history, quarantined files, a script module's
///   data folder). Removing the module asks about each vault place that holds something (ticked = goes to the Trash);
///   a module whose vault is empty is removed without a question.
/// - leftovers: its settings, caches, logs and services. Always removed with it.
struct ModuleVaultPlace: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Files or folders, moved to the Trash.
        case files([URL])
        /// The Network module's history (rows in usage.sqlite, emptied in place).
        case usageHistory
        /// Rules the user made (rules.json).
        case rules
    }
    /// Stable id, e.g. "replay.clips" or "module:<id>.data".
    var id: String
    /// Sidebar key of the module it belongs to.
    var owner: String
    var ownerTitle: String
    var title: String
    var symbol: String
    var kind: Kind
}

/// A vault place with what is in it now.
struct ModuleVaultItem: Identifiable, Hashable, Sendable {
    var place: ModuleVaultPlace
    var size: Int64
    /// Files, rows or rules, as `countText` says.
    var count: Int
    var id: String { place.id }

    var countText: String {
        switch place.kind {
        case .usageHistory: return String(localized: "\(count) days")
        case .rules: return String(localized: "\(count) rules")
        case .files: return String(localized: "\(count) files")
        }
    }

    /// A folder or file to show in Finder.
    var revealURL: URL? {
        switch place.kind {
        case .files(let u): return u.first
        case .usageHistory: return AppPaths.dataDir.appendingPathComponent("usage.sqlite")
        case .rules: return AppPaths.rulesFile
        }
    }
}

enum ModuleFootprint {
    // MARK: Vault

    @MainActor
    static func places(_ m: LHModule) -> [ModuleVaultPlace] {
        let key = m.section.rawValue
        func p(_ id: String, _ title: String, _ symbol: String, _ kind: ModuleVaultPlace.Kind) -> ModuleVaultPlace {
            ModuleVaultPlace(id: m.rawValue + "." + id, owner: key, ownerTitle: m.title, title: title, symbol: symbol, kind: kind)
        }
        let data = WT.userDataDir
        switch m {
        case .network:
            return [p("history", String(localized: "Traffic history"), "chart.bar.xaxis", .usageHistory)]
        case .rules:
            return [p("rules", String(localized: "Your rules"), "slider.horizontal.3", .rules)]
        case .security:
            return [p("quarantine", String(localized: "Quarantined files"), "lock.doc.fill", .files([AppPaths.quarantineDir]))]
        case .installs:
            return [p("reports", String(localized: "Install reports and undo copies"), "doc.text.magnifyingglass",
                      .files([data.appendingPathComponent("installs", isDirectory: true), data.appendingPathComponent("shell-backups", isDirectory: true)]))]
        case .lab:
            let vm = ((try? FileManager.default.contentsOfDirectory(at: Lab.dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != Lab.runs.lastPathComponent }
            return [p("reports", String(localized: "Analysis reports"), "doc.text.fill", .files([Lab.runs])),
                    p("vm", String(localized: "The virtual Mac (set up once, about 20–70 GB)"), "macwindow", .files(vm))]
        case .replay:
            return [p("clips", String(localized: "Saved clips"), "film.stack", .files(clipLocations()))]
        case .performance, .storage, .devices, .sound, .wheel, .heat, .dpi, .connect:
            return []
        }
    }

    /// Replay's clips: its own folder, or only the videos in a folder the user picked that is not Replay's own (never
    /// e.g. the whole ~/Movies).
    @MainActor
    static func clipLocations() -> [URL] {
        let dir = AppModel.shared.replay.config.recordingsDir.standardizedFileURL
        if dir.lastPathComponent.range(of: "Replay", options: .caseInsensitive, locale: nil) != nil { return [dir] }
        // The clips Replay lists there (its library), not other files of that folder.
        return AppModel.shared.replay.recordings.map(\.url)
    }

    /// A script module's vault: its data folder (lh.storage and what its program wrote there), without the trust card
    /// and review Lighthouse keeps itself.
    @MainActor
    static func places(script m: UserModule) -> [ModuleVaultPlace] {
        let dir = UserModuleStore.dataRoot.appendingPathComponent(m.id, isDirectory: true)
        let own: Set<String> = ["trust.json", "review.json"]
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !own.contains($0.lastPathComponent) && $0.lastPathComponent != ".DS_Store" }
        return [ModuleVaultPlace(id: "module:\(m.id).data", owner: "module:" + m.id, ownerTitle: m.name,
                                 title: String(localized: "Saved data"), symbol: "tray.full.fill", kind: .files(files))]
    }

    @MainActor
    static func places(key: String) -> [ModuleVaultPlace] {
        if key.hasPrefix("module:") {
            return AppModel.shared.userModules.module(String(key.dropFirst(7))).map { places(script: $0) } ?? []
        }
        return AppSection(rawValue: key).flatMap(LHModule.init(section:)).map { places($0) } ?? []
    }

    /// What each place holds now (off the main thread); empty places are left out.
    static func measure(_ places: [ModuleVaultPlace], rules: Int) -> [ModuleVaultItem] {
        let fm = FileManager.default
        return places.compactMap { p in
            switch p.kind {
            case .files(let urls):
                var size: Int64 = 0, count = 0
                for u in urls where fm.fileExists(atPath: u.path) {
                    var dir: ObjCBool = false
                    fm.fileExists(atPath: u.path, isDirectory: &dir)
                    if dir.boolValue {
                        if let e = fm.enumerator(at: u, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) {
                            for case let f as URL in e {
                                let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
                                guard v?.isRegularFile == true, f.lastPathComponent != ".DS_Store" else { continue }
                                count += 1
                                size += Int64(v?.totalFileAllocatedSize ?? 0)
                            }
                        }
                    } else {
                        count += 1
                        size += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
                    }
                }
                return count == 0 ? nil : ModuleVaultItem(place: p, size: size, count: count)
            case .usageHistory:
                let days = UsageStore.shared.dayCount()
                let path = AppPaths.dataDir.appendingPathComponent("usage.sqlite").path
                let size = Int64((try? fm.attributesOfItem(atPath: path)[.size] as? Int) ?? 0)
                return days == 0 ? nil : ModuleVaultItem(place: p, size: size, count: days)
            case .rules:
                return rules == 0 ? nil : ModuleVaultItem(place: p, size: 0, count: rules)
            }
        }
    }

    // MARK: Removing

    /// Empties a vault place: files to the Trash, history rows deleted, rules cleared.
    @MainActor
    static func delete(_ p: ModuleVaultPlace) async {
        let app = AppModel.shared
        switch p.kind {
        case .files(let urls):
            await Task.detached {
                for u in urls where FileManager.default.fileExists(atPath: u.path) {
                    try? FileManager.default.trashItem(at: u, resultingItemURL: nil)
                }
            }.value
        case .usageHistory:
            UsageStore.shared.wipe()
        case .rules:
            app.rules.reset()
            app.pushPolicy()
        }
    }

    /// Settings, caches and logs of an official module: removed with it, never asked.
    @MainActor
    static func removeLeftovers(_ m: LHModule) async {
        let data = WT.userDataDir
        var files: [URL] = []
        var keys: [String] = []
        switch m {
        case .network: keys = ["netSigFilterKinds", "netSigFilterMode", "readablePackets"]
        case .storage: keys = ["excludedScanPaths"]
        case .sound:
            files = ["mixer.json", "mic-priority.json", "mixer-pause.json"].map { data.appendingPathComponent($0) }
            keys = ["mixerMenuBar", "mixerPauseWhileShared"]
        case .wheel: files = [WheelModel.file]
        case .heat: files = [HeatModel.file]
        case .installs:
            keys = ["installAutoDetect", "installFollowDays", "installRetention"]
            let snapshots = UserDefaults.standard.stringArray(forKey: "installSnapshots") ?? []
            await Task.detached { for d in snapshots { InstallDetective.deleteSnapshot(d) } }.value
            keys.append("installSnapshots")
        case .lab:
            for a in NSRunningApplication.runningApplications(withBundleIdentifier: Lab.bundleID) { a.forceTerminate() }
        case .performance, .devices, .security, .rules, .dpi, .replay, .connect:
            break
        }
        for f in files { try? FileManager.default.removeItem(at: f) }
        for k in keys { UserDefaults.standard.removeObject(forKey: k) }
    }
}

extension AppModel {
    /// Rules the user made (block / limit rules and blocked domains; the default alert rules do not count).
    var userRuleCount: Int { rules.netRules.count + rules.blockedDomains.count }

    /// The vault of one module (sidebar key), measured off the main thread.
    func vault(of keys: [String]) async -> [ModuleVaultItem] {
        let places = keys.flatMap { ModuleFootprint.places(key: $0) }
        if WT.isDemo {
            // Made-up contents (the demo data folder is empty): clips, history and reports, nothing elsewhere.
            let demo: [String: (Int, Int64)] = ["replay.clips": (24, 3_400_000_000), "network.history": (38, 14_200_000),
                                                "installs.reports": (9, 61_000_000), "rules.rules": (5, 0), "lab.reports": (3, 2_100_000)]
            return places.compactMap { p in demo[p.id].map { ModuleVaultItem(place: p, size: $0.1, count: $0.0) } }
        }
        let rules = userRuleCount
        return await Task.detached { ModuleFootprint.measure(places, rules: rules) }.value
    }
}
