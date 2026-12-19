import Foundation
import Darwin
import LighthouseKit

/// Install Detective backups (helper build 3): copies of what an installation deleted, replaced or changed, so a clean
/// uninstall can put them back.
///
/// The app makes an APFS snapshot (Time Machine local snapshot, `tmutil localsnapshot`, no root needed) when a
/// recording starts. Mounting it needs root: the helper mounts it read-only at a fixed place, copies the items outside
/// the home folder into its own root-only store, and unmounts it. Home folder items are copied by the app itself from
/// the mount (the helper never writes into user folders).
///
/// Safety: the helper never takes content from the client. A restore only copies what the helper itself saved from a
/// snapshot, back to the same path, only where nothing is now, only inside the locations it may also delete in
/// (`DeletionCheck`), and never through a symbolic link. Ownership and permissions are kept as they were, so a restore
/// cannot make a file root-owned that was not root-owned before.
enum InstallBackups {
    static var storeDir: String { WT.helperStateDir + "/install-backups" }
    static var mountPoint: String { WT.helperSocketDir + "/snapshot" }
    static let maxItem: Int64 = 2_000_000_000
    static let maxCall: Int64 = 4_000_000_000
    static let maxStore: Int64 = 12_000_000_000

    /// A Time Machine local snapshot name, nothing else.
    static func validSnapshot(_ s: String) -> Bool {
        s.range(of: #"^com\.apple\.TimeMachine\.[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}\.local$"#, options: .regularExpression) != nil
    }

    static func validReport(_ s: String) -> Bool { UUID(uuidString: s) != nil && s.count == 36 }

    static func isMounted() -> Bool {
        var a = statfs(), b = statfs()
        guard statfs(mountPoint, &a) == 0, statfs((mountPoint as NSString).deletingLastPathComponent, &b) == 0 else { return false }
        return a.f_fsid.val.0 != b.f_fsid.val.0 || a.f_fsid.val.1 != b.f_fsid.val.1
    }

    static func mount(_ name: String) throws -> String {
        guard validSnapshot(name) else { throw HelperFailure("Invalid snapshot name") }
        if isMounted() { unmount() }
        ensureDir(WT.helperSocketDir, mode: 0o755)
        try? FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
        chmod(mountPoint, 0o755)
        chown(mountPoint, 0, 0)
        let r = run("/sbin/mount_apfs", ["-o", "rdonly,nobrowse,nosuid,nodev", "-s", name, "/System/Volumes/Data", mountPoint], timeout: 60)
        guard r.status == 0, isMounted() else {
            // macOS refuses snapshot mounts to processes without Full Disk Access, root included (measured 2026-12-16).
            if !hasFullDiskAccess() { throw HelperFailure("noFullDiskAccess") }
            throw HelperFailure("The snapshot could not be mounted: \(r.err.trimmed)")
        }
        Log.write("snapshot mounted: \(name)")
        return mountPoint
    }

    /// TCC's own database can only be opened with Full Disk Access, also by root.
    static func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    static func unmount() {
        guard isMounted() else { return }
        if run("/sbin/umount", [mountPoint], timeout: 60).status != 0 { run("/sbin/umount", ["-f", mountPoint], timeout: 60) }
        Log.write("snapshot unmounted")
    }

    /// Where a path may be backed up and put back by the helper: the deletion list, outside home folders.
    static func allowed(_ raw: String) -> String? {
        guard let p = Paths.normalize(raw), !Paths.isProtected(p) else { return nil }
        if p.hasPrefix("/Users/") && !p.hasPrefix("/Users/Shared/") { return nil }
        guard DeletionCheck.allowedRoots.contains(where: { p.hasPrefix($0) && p.count > $0.count }) else { return nil }
        if DeletionCheck.deniedPrefixes.contains(where: { p.hasPrefix($0) }) { return nil }
        return p
    }

    /// The path inside `root` with no symbolic link on the way (the last part may be a link: it is copied as a link).
    static func inside(_ root: String, _ p: String) -> String? {
        var cur = root
        let comps = p.split(separator: "/")
        for (i, c) in comps.enumerated() {
            cur += "/" + c
            var st = stat()
            guard lstat(cur, &st) == 0 else { return nil }
            if i < comps.count - 1 && (st.st_mode & S_IFMT) != S_IFDIR { return nil }
        }
        return cur
    }

    static func size(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return Int64(st.st_blocks) * 512 }
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(atPath: path) {
            for case let n as String in e {
                var s = stat()
                if lstat(path + "/" + n, &s) == 0, (s.st_mode & S_IFMT) != S_IFDIR { total += Int64(s.st_blocks) * 512 }
            }
        }
        return total
    }

    /// Copies the given paths from the mounted snapshot into the store of one report.
    static func save(_ args: JSONValue) throws -> JSONValue {
        guard let report = args["report"]?.stringValue, validReport(report) else { throw HelperFailure("Invalid report") }
        guard isMounted() else { throw HelperFailure("No snapshot is mounted") }
        ensureDir(WT.helperStateDir, mode: 0o755)
        ensureDir(storeDir, mode: 0o700)
        let dir = storeDir + "/" + report
        ensureDir(dir, mode: 0o700)
        var used = size(storeDir), callTotal: Int64 = 0
        var saved: [String: JSONValue] = [:], errors: [String: JSONValue] = [:]
        for raw in (args["paths"]?.arrayValue ?? []).prefix(500).compactMap(\.stringValue) {
            guard let p = allowed(raw) else { errors[raw] = "This location is not backed up"; continue }
            guard let src = inside(mountPoint, p) else { errors[raw] = "Not in the snapshot"; continue }
            let n = size(src)
            if n > maxItem { errors[raw] = .string("Too large to keep (\(n / 1_000_000) MB)"); continue }
            if callTotal + n > maxCall || used + n > maxStore { errors[raw] = "The backup space is full"; continue }
            let dst = dir + p
            try? FileManager.default.removeItem(atPath: dst)
            try? FileManager.default.createDirectory(atPath: (dst as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let r = run("/usr/bin/ditto", [src, dst], timeout: 900)
            guard r.status == 0 else {
                try? FileManager.default.removeItem(atPath: dst)
                errors[raw] = .string(r.err.trimmed.isEmpty ? "Copy failed" : r.err.trimmed)
                continue
            }
            saved[raw] = .num(n)
            used += n
            callTotal += n
            Log.write("install backup saved: \(p) (\(n) bytes)")
        }
        return ["saved": .object(saved), "errors": .object(errors)]
    }

    /// Puts saved items back where they were. Nothing is overwritten.
    static func restore(_ args: JSONValue) throws -> JSONValue {
        guard let report = args["report"]?.stringValue, validReport(report) else { throw HelperFailure("Invalid report") }
        let dir = storeDir + "/" + report
        var restored: [JSONValue] = [], errors: [String: JSONValue] = [:]
        for raw in (args["paths"]?.arrayValue ?? []).prefix(500).compactMap(\.stringValue) {
            guard let p = allowed(raw) else { errors[raw] = "This location can't be restored"; continue }
            let check = DeletionCheck.resolve(p)
            guard let target = check.path else { errors[raw] = .string(check.reason ?? "Refused"); continue }
            guard target == p else { errors[raw] = "A folder on the way is a link; not restored for safety"; continue }
            var st = stat()
            guard lstat(target, &st) != 0 else { errors[raw] = "Something is already at this place"; continue }
            guard let src = inside(dir, p) else { errors[raw] = "No backup of this item"; continue }
            let r = run("/usr/bin/ditto", [src, target], timeout: 900)
            guard r.status == 0 else { errors[raw] = .string(r.err.trimmed.isEmpty ? "Copy failed" : r.err.trimmed); continue }
            restored.append(.string(raw))
            Log.write("install backup restored: \(target)")
            // A launch plist that was put back starts again, as it did before the installation.
            if target.hasPrefix("/Library/LaunchDaemons/") && target.hasSuffix(".plist") {
                run("/bin/launchctl", ["bootstrap", "system", target], timeout: 20)
            }
        }
        return ["restored": .array(restored), "errors": .object(errors)]
    }

    /// Deletes the stores of the given reports, or every store not in `keep`.
    static func delete(_ args: JSONValue) -> JSONValue {
        let fm = FileManager.default
        var removed: [JSONValue] = []
        let names = (try? fm.contentsOfDirectory(atPath: storeDir)) ?? []
        if let keepList = args["keep"]?.arrayValue {
            let keep = Set(keepList.compactMap(\.stringValue))
            for n in names where validReport(n) && !keep.contains(n) {
                try? fm.removeItem(atPath: storeDir + "/" + n)
                removed.append(.string(n))
            }
        } else {
            for n in (args["reports"]?.arrayValue ?? []).compactMap(\.stringValue) where validReport(n) && names.contains(n) {
                try? fm.removeItem(atPath: storeDir + "/" + n)
                removed.append(.string(n))
            }
        }
        if !removed.isEmpty { Log.write("install backups deleted: \(removed.count)") }
        return ["removed": .array(removed)]
    }
}
