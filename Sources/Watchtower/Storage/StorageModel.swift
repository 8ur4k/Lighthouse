import Foundation
import SwiftUI
import AppKit

struct CollectedItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var size: Int64
    var isDir: Bool
}

struct ScanTarget: Hashable, Sendable {
    var path: String
    var name: String
    var symbol: String
}

@MainActor
@Observable
final class StorageModel {
    enum Tab: String, CaseIterable, Identifiable {
        case map, cleanup, large, duplicates, apps, activity
        var id: String { rawValue }
        var title: String {
            switch self {
            case .map: return String(localized: "Map")
            case .cleanup: return String(localized: "Smart Cleanup")
            case .large: return String(localized: "Large Files")
            case .duplicates: return String(localized: "Duplicates")
            case .apps: return String(localized: "Apps")
            case .activity: return String(localized: "Live Disk Activity")
            }
        }
        var symbol: String {
            switch self {
            case .map: return "circle.circle"
            case .cleanup: return "sparkles"
            case .large: return "doc.badge.ellipsis"
            case .duplicates: return "doc.on.doc"
            case .apps: return "square.grid.2x2"
            case .activity: return "waveform.path.ecg"
            }
        }
    }

    var tab: Tab = .map
    var volumes: [VolumeInfo] = []
    var target: ScanTarget?
    var tree: FileTree?
    var scanning = false
    var progress = DiskScanner.Progress()
    var focus: Int32 = 0
    var hovered: Int32?
    /// Ring layout of the disk map; the file list beside it uses the same colours.
    @ObservationIgnored let sunburst = SunburstLayout()
    var selected: Int32?
    var revision = 0
    var collector: [CollectedItem] = []
    var cleanupGroups: [CleanupGroup] = []
    var cleanupRunning = false
    var cleanupStatus = ""
    var cleanupDone = false
    var duplicates: [DuplicateGroup] = []
    var duplicatesRunning = false
    var duplicatesProgress: Double = 0
    /// A search ran to the end on the current scan (so an empty result means "no copies").
    var duplicatesSearched = false
    var apps: [InstalledApp] = []
    var appsLoading = false
    var details: FileDetails?
    var detailsUsers: [(pid: Int32, name: String)]?
    var detailsUsersLoading = false
    var lastError: String?
    var aiVerdicts: [String: AIVerdict] = [:]
    var aiRunning = false
    var aiError: String?
    var aiSummary: String?
    var aiNote = ""
    var sortMode: SortMode = .size
    var showHidden = true
    var filterText = ""

    enum SortMode: String, CaseIterable, Identifiable {
        case size, name, modified, accessed, ai
        var id: String { rawValue }
        var title: String {
            switch self {
            case .size: return String(localized: "Size")
            case .name: return "Ad"
            case .modified: return String(localized: "Modified")
            case .accessed: return String(localized: "Last opened")
            case .ai: return String(localized: "AI score")
            }
        }
    }

    @ObservationIgnored var scanner: DiskScanner?
    @ObservationIgnored private var progressTimer: Timer?
    @ObservationIgnored private let dupCancel = CancelFlag()
    @ObservationIgnored var onEvent: ((ActivityEvent.Kind, String, String?, Int) -> Void)?
    @ObservationIgnored var excluded: Set<String> = []

    // MARK: Volumes & targets

    func refreshVolumes() {
        Task.detached(priority: .utility) {
            let v = VolumeInfo.all()
            await MainActor.run { self.volumes = v }
        }
    }

    var rootVolume: VolumeInfo? { volumes.first { $0.isRoot } }

    var suggestedTargets: [ScanTarget] {
        var t: [ScanTarget] = []
        for v in volumes {
            t.append(ScanTarget(path: v.isRoot ? "/System/Volumes/Data" : v.url.path, name: v.name, symbol: v.isInternal ? "internaldrive" : "externaldrive"))
        }
        t.append(ScanTarget(path: NSHomeDirectory(), name: String(localized: "Home Folder"), symbol: "house"))
        t.append(ScanTarget(path: NSHomeDirectory() + "/Library", name: String(localized: "Library (~/Library)"), symbol: "books.vertical"))
        t.append(ScanTarget(path: NSHomeDirectory() + "/Downloads", name: String(localized: "Downloads"), symbol: "arrow.down.circle"))
        return t
    }

    // MARK: Scanning

    func scan(_ t: ScanTarget) {
        cancelScan()
        target = t
        let tree = FileTree(rootPath: t.path, displayName: t.name)
        let sc = DiskScanner(tree: tree, excluded: excluded)
        self.tree = nil
        scanner = sc
        scanning = true
        progress = DiskScanner.Progress()
        focus = 0
        selected = nil
        hovered = nil
        details = nil
        cleanupDone = false
        aiVerdicts = [:]
        duplicates = []
        duplicatesSearched = false
        DispatchQueue.global(qos: .userInitiated).async {
            sc.run(threads: 8)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.scanner === sc else { return }
                    self.progressTimer?.invalidate()
                    self.progress = sc.currentProgress
                    self.scanning = false
                    if !self.progress.cancelled {
                        self.tree = tree
                        self.revision += 1
                        self.onEvent?(.storage, String(localized: "\(t.name) scanned"), String(localized: "\(self.progress.files.formatted()) files · \(Fmt.bytes(self.progress.bytes))"), 0)
                        if !self.cleanupDone { self.runCleanupAnalysis() }
                    }
                }
            }
        }
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let s = self.scanner else { return }
                self.progress = s.currentProgress
            }
        }
    }

    func cancelScan() {
        scanner?.cancel()
        progressTimer?.invalidate()
        scanning = false
    }

    func rescan() { if let t = target { scan(t) } }

    // MARK: Navigation

    func realPath(_ i: Int32) -> String {
        guard let tree else { return "" }
        return StorageModel.canonical(tree.path(i))
    }

    nonisolated static func canonical(_ p: String) -> String {
        let prefix = "/System/Volumes/Data"
        if p.hasPrefix(prefix + "/") {
            let rest = String(p.dropFirst(prefix.count))
            let firm = ["/Users", "/Applications", "/Library", "/private", "/usr/local", "/opt", "/cores", "/Volumes", "/sw"]
            if firm.contains(where: { rest == $0 || rest.hasPrefix($0 + "/") }) { return rest }
        }
        return p
    }

    func drill(_ i: Int32) {
        guard let tree, tree.isDir(i) else { select(i); return }
        focus = i
        selected = i
        loadDetails(i)
    }

    func up() {
        guard let tree, focus != 0 else { return }
        let p = tree.ancestors(focus)
        if p.count >= 2 { drill(p[p.count - 2]) }
    }

    func select(_ i: Int32?) {
        selected = i
        if let i { loadDetails(i) } else { details = nil }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func children(of i: Int32) -> [Int32] {
        guard let tree else { return [] }
        var kids = tree.children(i).filter { !tree.isDeleted($0) }
        if !showHidden { kids = kids.filter { tree.flags[Int($0)] & FileTree.fHidden == 0 } }
        if !filterText.isEmpty {
            let f = filterText.lowercased()
            kids = kids.filter { tree.name($0).lowercased().contains(f) }
        }
        switch sortMode {
        case .size: kids.sort { tree.size[Int($0)] > tree.size[Int($1)] }
        case .name: kids.sort { tree.name($0).localizedStandardCompare(tree.name($1)) == .orderedAscending }
        case .modified: kids.sort { (tree.modified($0) ?? .distantPast) > (tree.modified($1) ?? .distantPast) }
        case .accessed: kids.sort { (tree.accessed($0) ?? .distantPast) < (tree.accessed($1) ?? .distantPast) }
        case .ai:
            kids.sort {
                let a = aiVerdicts[realPath($0)]?.deletable ?? -1, b = aiVerdicts[realPath($1)]?.deletable ?? -1
                return a == b ? tree.size[Int($0)] > tree.size[Int($1)] : a > b
            }
        }
        return kids
    }

    // MARK: Details

    func loadDetails(_ i: Int32) {
        guard let tree else { return }
        let path = realPath(i)
        let size = tree.size[Int(i)]
        let count = tree.isDir(i) ? Int(tree.fileCount[Int(i)]) : nil
        detailsUsers = nil
        Task.detached(priority: .userInitiated) {
            let d = FileDetails.load(path: path, treeSize: size, itemCount: count)
            await MainActor.run { if self.selected == i { self.details = d } }
        }
    }

    func loadDetails(path: String) {
        detailsUsers = nil
        Task.detached(priority: .userInitiated) {
            let d = FileDetails.load(path: path, treeSize: nil, itemCount: nil)
            await MainActor.run { self.details = d }
        }
    }

    func findUsers() {
        guard let p = details?.path else { return }
        detailsUsersLoading = true
        Task.detached(priority: .userInitiated) {
            let users = FileDetails.processesUsing(path: p)
            await MainActor.run {
                self.detailsUsers = users
                self.detailsUsersLoading = false
            }
        }
    }

    // MARK: Collector & deletion

    func collect(_ i: Int32) {
        guard let tree else { return }
        let p = realPath(i)
        guard !collector.contains(where: { $0.path == p }) else { return }
        // Avoid double counting parent/child pairs.
        collector.removeAll { $0.path.hasPrefix(p + "/") }
        if collector.contains(where: { p.hasPrefix($0.path + "/") }) { return }
        collector.append(CollectedItem(path: p, name: tree.name(i), size: tree.size[Int(i)], isDir: tree.isDir(i)))
    }

    func collect(path: String, size: Int64) {
        guard !collector.contains(where: { $0.path == path }) else { return }
        collector.removeAll { $0.path.hasPrefix(path + "/") }
        if collector.contains(where: { path.hasPrefix($0.path + "/") }) { return }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        collector.append(CollectedItem(path: path, name: (path as NSString).lastPathComponent, size: size, isDir: isDir.boolValue))
    }

    func uncollect(_ path: String) { collector.removeAll { $0.path == path } }
    func isCollected(_ path: String) -> Bool { collector.contains { $0.path == path } }
    var collectorTotal: Int64 { collector.reduce(0) { $0 + $1.size } }

    static let protectedPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private/var/db", "/Library/Apple", "/private/etc", "/etc", "/dev", "/cores"]

    nonisolated static func isProtected(_ path: String) -> Bool {
        let p = canonical(path)
        if p == "/" || p == NSHomeDirectory() || p == "/Users" || p == "/Applications" || p == "/Library" { return true }
        if p == NSHomeDirectory() + "/Library" || p == NSHomeDirectory() + "/Documents" || p == NSHomeDirectory() + "/Desktop" { return true }
        return protectedPrefixes.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// Moves items to the Trash (recoverable). Returns failures with reasons.
    @discardableResult
    func trash(_ paths: [String], actor: String = "You") -> [(String, String)] {
        var failures: [(String, String)] = []
        var freed: Int64 = 0
        var done = 0
        for p in paths {
            if StorageModel.isProtected(p) { failures.append((p, String(localized: "Protected system location"))); continue }
            let url = URL(fileURLWithPath: p)
            let size = sizeOf(p)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                freed += size
                done += 1
                markGone(p)
            } catch {
                failures.append((p, (error as NSError).localizedDescription))
            }
        }
        if done > 0 {
            onEvent?(.storage, String(localized: "\(done) items moved to the Trash"), String(localized: "\(Fmt.bytes(freed)) will be freed (when the Trash is emptied)"), 1)
            refreshVolumes()
        }
        if !failures.isEmpty { lastError = failures.map { "\(($0.0 as NSString).lastPathComponent): \($0.1)" }.joined(separator: "\n") }
        return failures
    }

    /// Permanently deletes (used for Trash emptying and items the user explicitly confirmed).
    @discardableResult
    func deletePermanently(_ paths: [String], helper: HelperClient?) async -> [(String, String)] {
        var failures: [(String, String)] = []
        var needRoot: [String] = []
        var freed: Int64 = 0
        for p in paths {
            if StorageModel.isProtected(p) { failures.append((p, String(localized: "Protected system location"))); continue }
            let size = sizeOf(p)
            do {
                try FileManager.default.removeItem(atPath: p)
                freed += size
                markGone(p)
            } catch {
                let ns = error as NSError
                if ns.code == NSFileWriteNoPermissionError || ns.code == 513 { needRoot.append(p) } else { failures.append((p, ns.localizedDescription)) }
            }
        }
        if !needRoot.isEmpty {
            if let helper, helper.isConnected {
                do {
                    let r = try await helper.request(HelperCmd.deletePaths, ["paths": .array(needRoot.map { .string($0) })], timeout: 120)
                    for p in needRoot {
                        if let err = r["errors"]?[p]?.stringValue { failures.append((p, err)) } else { markGone(p) }
                    }
                } catch { failures.append(contentsOf: needRoot.map { ($0, error.localizedDescription) }) }
            } else {
                failures.append(contentsOf: needRoot.map { ($0, String(localized: "Administrator permission needed (install the helper service)")) })
            }
        }
        onEvent?(.storage, String(localized: "\(paths.count - failures.count) items permanently deleted"), Fmt.bytes(freed), 2)
        refreshVolumes()
        if !failures.isEmpty { lastError = failures.map { "\(($0.0 as NSString).lastPathComponent): \($0.1)" }.joined(separator: "\n") }
        return failures
    }

    func emptyTrash() async {
        let trash = NSHomeDirectory() + "/.Trash"
        let items = ((try? FileManager.default.contentsOfDirectory(atPath: trash)) ?? []).map { trash + "/" + $0 }
        await deletePermanently(items, helper: nil)
    }

    private func sizeOf(_ p: String) -> Int64 {
        if let tree, let i = tree.index(of: p) ?? tree.index(of: "/System/Volumes/Data" + p) { return tree.size[Int(i)] }
        return PathSize.measure(p, limitSeconds: 3).size
    }

    private func markGone(_ p: String) {
        collector.removeAll { $0.path == p || $0.path.hasPrefix(p + "/") }
        for gi in cleanupGroups.indices { cleanupGroups[gi].items.removeAll { $0.path == p || $0.path.hasPrefix(p + "/") } }
        cleanupGroups.removeAll { $0.items.isEmpty }
        for di in duplicates.indices { duplicates[di].paths.removeAll { $0 == p } }
        duplicates.removeAll { $0.paths.count < 2 }
        if let tree, let i = tree.index(of: p) ?? tree.index(of: "/System/Volumes/Data" + p) {
            tree.lock.lock()
            tree.markDeleted(i)
            tree.lock.unlock()
            if selected == i { selected = nil; details = nil }
            if tree.ancestors(focus).contains(i) { focus = tree.parentIndex(i) }
            revision += 1
        }
    }

    // MARK: Smart cleanup

    func runCleanupAnalysis() {
        guard !cleanupRunning else { return }
        cleanupRunning = true
        cleanupStatus = String(localized: "Starting analysis…")
        let tree = self.tree
        Task.detached(priority: .utility) {
            let groups = SmartCleaner.analyze(tree: tree) { status in
                Task { @MainActor in self.cleanupStatus = status }
            }
            await MainActor.run {
                self.cleanupGroups = groups
                self.cleanupRunning = false
                self.cleanupDone = true
                self.cleanupStatus = ""
            }
        }
    }

    var cleanupTotal: Int64 { cleanupGroups.reduce(0) { $0 + $1.total } }
    var safeCleanupTotal: Int64 { cleanupGroups.flatMap(\.items).filter { $0.risk == .safe }.reduce(0) { $0 + $1.size } }

    // MARK: Large files & duplicates

    func largeFiles(limit: Int = 400) -> [Int32] {
        guard let tree else { return [] }
        return Array(tree.files(minSize: 50_000_000).sorted { tree.size[Int($0)] > tree.size[Int($1)] }.prefix(limit))
    }

    func findDuplicates() {
        guard let tree, !duplicatesRunning else { return }
        duplicatesRunning = true
        duplicatesProgress = 0
        dupCancel.value = false
        let flag = dupCancel
        Task.detached(priority: .utility) {
            let res = DuplicateFinder.find(tree: tree, minSize: 1_000_000, progress: { p in
                Task { @MainActor in self.duplicatesProgress = p }
            }, cancelled: { flag.value })
            let canonical = res.map { g in DuplicateGroup(size: g.size, paths: g.paths.map(StorageModel.canonical)) }
            let finished = !flag.value
            await MainActor.run {
                self.duplicates = canonical
                self.duplicatesRunning = false
                self.duplicatesSearched = finished
            }
        }
    }

    func cancelDuplicates() { dupCancel.value = true }
    var duplicatesWasted: Int64 { duplicates.reduce(0) { $0 + $1.wasted } }

    // MARK: Apps

    func loadApps() {
        guard !appsLoading else { return }
        appsLoading = true
        Task.detached(priority: .utility) {
            AppInventory.shared.refresh()
            var list = AppInventory.shared.apps.filter { !$0.isSystem }
            await MainActor.run { self.apps = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            for i in list.indices {
                list[i].size = PathSize.measure(list[i].path, limitSeconds: 4).size
                if i % 8 == 7 || i == list.count - 1 {
                    let snapshot = list
                    await MainActor.run { self.apps = snapshot.sorted { $0.size > $1.size } }
                }
            }
            await MainActor.run { self.appsLoading = false }
        }
    }

    func leftovers(for app: InstalledApp) async -> [(path: String, size: Int64)] {
        await Task.detached(priority: .userInitiated) { AppLeftovers.find(for: app) }.value
    }

    func uninstall(_ app: InstalledApp, leftovers: [String]) -> String? {
        if let bid = app.bundleID, !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty {
            return String(localized: "\(app.name) is open right now. Quit the app first.")
        }
        let fails = trash([app.path] + leftovers)
        if fails.contains(where: { $0.0 == app.path }) {
            return String(localized: "The app could not be moved: \(fails.first { $0.0 == app.path }?.1 ?? "")")
        }
        apps.removeAll { $0.path == app.path }
        onEvent?(.storage, String(localized: "\(app.name) removed"), String(localized: "Moved to the Trash together with \(leftovers.count) support files"), 1)
        return nil
    }
}

extension FileTree {
    func parentIndex(_ i: Int32) -> Int32 {
        let a = ancestors(i)
        return a.count >= 2 ? a[a.count - 2] : 0
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

// MARK: - AI triage (metadata only: paths, sizes, dates — never contents)

extension StorageModel {
    func triageInput(path: String, isDir: Bool, size: Int64, modified: Date?, accessed: Date?, hint: String? = nil) -> AIService.TriageInput {
        let folder = (path as NSString).lastPathComponent
        let owner = AppInventory.shared.owner(forFolderName: folder).app?.name
        return AIService.TriageInput(path: path, isDir: isDir, size: size, modified: modified, accessed: accessed, owner: owner, hint: hint)
    }

    func inputs(forTreeIndices idx: [Int32]) -> [AIService.TriageInput] {
        guard let tree else { return [] }
        return idx.map { i in triageInput(path: realPath(i), isDir: tree.isDir(i), size: tree.size[Int(i)], modified: tree.modified(i), accessed: tree.accessed(i)) }
    }

    func runAITriage(ai: AIService, items: [AIService.TriageInput], note: String?) async {
        guard !aiRunning, !items.isEmpty else { return }
        aiRunning = true
        aiError = nil
        defer { aiRunning = false }
        do {
            let r = try await ai.triage(items, note: note?.isEmpty == true ? nil : note)
            for (k, v) in r.verdicts { aiVerdicts[k] = v }
            aiSummary = r.summary
            onEvent?(.ai, String(localized: "AI scored \(r.verdicts.count) items"), note.flatMap { $0.isEmpty ? nil : "Not: \($0)" }, 0)
        } catch {
            aiError = error.localizedDescription
        }
    }
}
