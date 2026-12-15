import AppKit
import Foundation
import WatchtowerKit

/// Keeping what an installation deleted, replaced or changed, so "Remove Without Leftovers" can put it back.
///
/// A recording starts with an APFS snapshot of the data volume (`tmutil localsnapshot`, no root, near instant: it only
/// pins the blocks that change afterwards). When the report is ready only the items the install deleted, replaced or
/// changed are copied out of it (the helper mounts it read-only: mounting needs root), then the snapshot is deleted.
/// Home folder items are copied by the app into the report's own folder; items in system places are kept by the helper
/// in its root-only store (`InstallBackups` in the helper). Deleting the report deletes both.
extension InstallDetective {
    nonisolated static let backupItemLimit: Int64 = 2_000_000_000
    nonisolated static let backupTotalLimit: Int64 = 4_000_000_000

    func backupFolder(_ id: UUID) -> URL { reportsFolder.appendingPathComponent(id.uuidString + ".backup", isDirectory: true) }

    var helperCanBackUp: Bool { app.helper.isConnected && (app.helper.helperBuild ?? 1) >= 3 }

    /// macOS lets no process mount a snapshot without Full Disk Access, root included: the helper needs it for undo copies.
    func checkFullDiskAccess() async {
        guard app.helper.isConnected, (app.helper.helperBuild ?? 1) >= 4,
              let res = try? await app.helper.request(HelperCmd.fullDiskAccess, [:], timeout: 10) else { return }
        let granted = res["granted"]?.boolValue
        if helperFullDiskAccess != granted { helperFullDiskAccess = granted }
    }

    /// Opens System Settings at Full Disk Access and shows the helper in Finder, ready to be dragged into the list.
    func openFullDiskAccessSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: WT.helperInstallPath)])
        }
    }

    // MARK: Snapshots

    /// Creates a local snapshot; returns its date ("2026-12-16-002404") or nil.
    nonisolated static func createSnapshot() -> String? {
        let out = runTool("/usr/bin/tmutil", ["localsnapshot"])
        guard let r = out.range(of: #"[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}"#, options: .regularExpression) else { return nil }
        let date = String(out[r])
        var pending = UserDefaults.standard.stringArray(forKey: "installSnapshots") ?? []
        if !pending.contains(date) { pending.append(date) }
        UserDefaults.standard.set(pending, forKey: "installSnapshots")
        return date
    }

    nonisolated static func deleteSnapshot(_ date: String) {
        guard date.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}$"#, options: .regularExpression) != nil else { return }
        _ = runTool("/usr/bin/tmutil", ["deletelocalsnapshots", date])
        var pending = UserDefaults.standard.stringArray(forKey: "installSnapshots") ?? []
        pending.removeAll { $0 == date }
        UserDefaults.standard.set(pending, forKey: "installSnapshots")
    }

    nonisolated static func snapshotName(_ date: String) -> String { "com.apple.TimeMachine.\(date).local" }

    /// Snapshots left by a crash or a quit during a recording.
    func cleanUpSnapshots() {
        let pending = UserDefaults.standard.stringArray(forKey: "installSnapshots") ?? []
        guard !pending.isEmpty, live == nil else { return }
        Task.detached(priority: .utility) { for d in pending { InstallDetective.deleteSnapshot(d) } }
    }

    nonisolated static func runTool(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        OwnChildren.add(p.processIdentifier)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Backups

    /// Items whose earlier state is worth keeping: deleted, replaced or changed by the install, in app places.
    nonisolated static func backupCandidates(_ r: InstallReport) -> [InstallItem] {
        r.items.filter { it in
            guard it.backup == nil, it.backupNote == nil, it.later != true, it.path.hasPrefix("/") else { return false }
            switch it.category {
            case .temp, .cache, .logs, .receipt, .shell, .other, .container, .userAccount: return false
            default: break
            }
            guard it.existedBefore else { return false }
            // Deleted or replaced: the earlier version is gone, always keep it. Only changed: keep it when the install
            // itself (a known writer) changed it, or when it is small. A 1.7 GB Chrome.app that updated itself during a
            // recording (no writer known) was copied whole (2026-12-16).
            if it.status == .deleted || it.replaced == true { return true }
            let byInstall = it.processes.contains { InstallDetective.installerNames.contains($0) } || !it.processes.isEmpty && it.category != .app
            return byInstall || it.size <= modifiedCopyLimit
        }
    }

    /// Largest changed (not deleted or replaced) item copied without a known writer.
    nonisolated static let modifiedCopyLimit: Int64 = 100_000_000

    /// Kept by the app (home folder, or a folder the user owns) rather than the helper.
    nonisolated static func keptByApp(_ path: String) -> Bool {
        if path.hasPrefix(InstallPaths.home + "/") { return true }
        var st = stat()
        let parent = (path as NSString).deletingLastPathComponent
        return lstat(parent, &st) == 0 && st.st_uid == getuid() && st.st_uid != 0
    }

    /// Copies the earlier state of the report's deleted / replaced / changed items out of the snapshot made when the
    /// recording started, then deletes the snapshot. Runs after the report is shown.
    func backUp(_ id: UUID, snapshot: Task<String?, Never>?) async {
        guard let snapshot else { return }
        let date = await snapshot.value
        defer { if let date { Task.detached(priority: .utility) { InstallDetective.deleteSnapshot(date) } } }
        guard let idx = reports.firstIndex(where: { $0.id == id }) else { return }
        let cands = Self.backupCandidates(reports[idx])
        guard !cands.isEmpty else { return }
        guard let date else {
            setBackupNote(id, String(localized: "No copy of the deleted or replaced items could be kept: macOS did not make a snapshot."))
            return
        }
        guard helperCanBackUp else {
            setBackupNote(id, String(localized: "No copy of the deleted or replaced items could be kept: the helper service needs an update for this."))
            return
        }
        backingUp.insert(id)
        defer { backingUp.remove(id) }
        let mount: String
        do {
            let res = try await app.helper.request(HelperCmd.snapshotMount, ["name": .string(Self.snapshotName(date))], timeout: 90)
            guard let m = res["path"]?.stringValue else { throw HelperClient.HelperError(message: String(localized: "The snapshot could not be mounted")) }
            mount = m
        } catch {
            if error.localizedDescription.contains("noFullDiskAccess") {
                helperFullDiskAccess = false
                setBackupNote(id, String(localized: "No copy of the deleted or replaced items could be kept: the helper service needs Full Disk Access to open the snapshot (System Settings › Privacy & Security › Full Disk Access)."))
                return
            }
            setBackupNote(id, String(localized: "No copy of the deleted or replaced items could be kept: the snapshot could not be opened (\(error.localizedDescription))."))
            return
        }
        let mine = cands.filter { Self.keptByApp($0.path) }.map(\.path)
        let helperPaths = cands.filter { !Self.keptByApp($0.path) }.map(\.path)
        let dir = backupFolder(id)
        var saved: [String: (Int64, Bool)] = [:]
        var errors: [String: String] = [:]
        let own = await Task.detached(priority: .utility) { Self.copyOut(mine, from: mount, to: dir.path) }.value
        for (p, n) in own.saved { saved[p] = (n, false) }
        errors.merge(own.errors) { a, _ in a }
        if !helperPaths.isEmpty {
            do {
                let res = try await app.helper.request(HelperCmd.installBackupSave, ["report": .string(id.uuidString), "paths": .array(helperPaths.map { .string($0) })], timeout: 1800)
                for (p, v) in res["saved"]?.objectValue ?? [:] { saved[p] = (Int64(v.doubleValue ?? 0), true) }
                for (p, v) in res["errors"]?.objectValue ?? [:] { errors[p] = v.stringValue ?? "" }
            } catch {
                for p in helperPaths { errors[p] = error.localizedDescription }
            }
        }
        _ = try? await app.helper.request(HelperCmd.snapshotUnmount, [:], timeout: 60)
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        var r = reports[i]
        let now = Date()
        for j in r.items.indices {
            let p = r.items[j].path
            if let (n, byHelper) = saved[p] { r.items[j].backup = InstallBackup(size: n, byHelper: byHelper, savedAt: now) }
            else if let e = errors[p] { r.items[j].backupNote = e.isEmpty ? String(localized: "Could not be copied") : e }
        }
        reports[i] = r
        save(r)
    }

    private func setBackupNote(_ id: UUID, _ note: String) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].backupNote = note
        save(reports[i])
    }

    /// The app's own copies (home folder items). Same limits as the helper's.
    nonisolated static func copyOut(_ paths: [String], from mount: String, to dir: String) -> (saved: [String: Int64], errors: [String: String]) {
        var saved: [String: Int64] = [:], errors: [String: String] = [:]
        var total: Int64 = 0
        let fm = FileManager.default
        for p in paths {
            let src = mount + p
            guard InstallPaths.exists(src) else { errors[p] = String(localized: "Not in the snapshot"); continue }
            let n = InstallPaths.size(of: src)
            if n > backupItemLimit { errors[p] = String(localized: "Too large to keep (\(Fmt.bytes(n)))"); continue }
            if total + n > backupTotalLimit { errors[p] = String(localized: "The backup space for this report is full"); continue }
            let dst = dir + p
            try? fm.removeItem(atPath: dst)
            try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let out = runTool("/usr/bin/ditto", [src, dst])
            if InstallPaths.exists(dst) {
                saved[p] = n
                total += n
            } else {
                errors[p] = out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Could not be copied") : out
            }
        }
        return (saved, errors)
    }

    /// Puts the earlier versions back. The current item at the place (a replaced or changed one) goes first: to the
    /// Trash when it is the user's, through the helper when it is administrator-owned.
    func restoreBackups(_ id: UUID, items: [InstallItem], result: inout UninstallResult) async {
        guard !items.isEmpty else { return }
        let dir = backupFolder(id)
        var helperPaths: [String] = []
        for it in items {
            guard let b = it.backup, b.restoredAt == nil else { continue }
            if InstallPaths.exists(it.path) {
                if b.byHelper && !FileManager.default.isWritableFile(atPath: (it.path as NSString).deletingLastPathComponent) {
                    let res = try? await app.helper.request(HelperCmd.deletePaths, ["paths": [.string(it.path)]], timeout: 120)
                    if !(res?["deleted"]?.arrayValue ?? []).contains(.string(it.path)) {
                        result.failed.append((it.path, String(localized: "The current version could not be removed, so the earlier one was not put back")))
                        continue
                    }
                } else {
                    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: it.path), resultingItemURL: nil) }
                    catch {
                        result.failed.append((it.path, String(localized: "The current version could not be moved to the Trash, so the earlier one was not put back")))
                        continue
                    }
                }
            }
            if b.byHelper {
                helperPaths.append(it.path)
            } else {
                let src = dir.path + it.path
                let out = await Task.detached { Self.runTool("/usr/bin/ditto", [src, it.path]) }.value
                if InstallPaths.exists(it.path) {
                    result.restored.append(it.path)
                    if it.category == .launchAgent, it.path.hasPrefix(InstallPaths.home), it.path.hasSuffix(".plist") {
                        _ = await Task.detached { Self.runTool("/bin/launchctl", ["bootstrap", "gui/\(getuid())", it.path]) }.value
                    }
                } else {
                    result.failed.append((it.path, out.isEmpty ? String(localized: "Could not be put back") : out))
                }
            }
        }
        if !helperPaths.isEmpty {
            if helperCanBackUp, let res = try? await app.helper.request(HelperCmd.installBackupRestore,
                                                                       ["report": .string(id.uuidString), "paths": .array(helperPaths.map { .string($0) })], timeout: 1800) {
                let done = Set((res["restored"]?.arrayValue ?? []).compactMap(\.stringValue))
                let errs = res["errors"]?.objectValue ?? [:]
                for p in helperPaths {
                    if done.contains(p) { result.restored.append(p) } else { result.failed.append((p, errs[p]?.stringValue ?? String(localized: "Could not be put back"))) }
                }
            } else {
                for p in helperPaths { result.failed.append((p, String(localized: "Administrator permission needed (helper service not installed or outdated)"))) }
            }
        }
    }

    /// Deletes a report's copies (the app's folder and the helper's store).
    func deleteBackups(_ id: UUID, hadHelperCopies: Bool) {
        try? FileManager.default.removeItem(at: backupFolder(id))
        guard hadHelperCopies, helperCanBackUp else { return }
        Task { _ = try? await app.helper.request(HelperCmd.installBackupDelete, ["reports": [.string(id.uuidString)]], timeout: 120) }
    }

    /// The helper's copies of reports that no longer exist (deleted while the helper was away).
    func pruneHelperBackups() {
        guard helperCanBackUp else { return }
        var keep = reports.map { JSONValue.string($0.id.uuidString) }
        if let l = live { keep.append(.string(l.id.uuidString)) }
        for b in backingUp { keep.append(.string(b.uuidString)) }
        Task { _ = try? await app.helper.request(HelperCmd.installBackupDelete, ["keep": .array(keep)], timeout: 120) }
    }
}
