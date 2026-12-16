import Foundation

/// Reads a lab Mac's disk from the outside, after it has shut down: the raw disk image is attached (read only, not
/// shown in Finder) and its Data volume mounted in the lab folder. Nothing runs inside the lab Mac for this.
public enum LabDisk {
    public struct Mounted {
        public let wholeDisk: String
        public let root: URL
    }

    public enum Failure: LocalizedError {
        case attach(String), noData, mount(String)
        public var errorDescription: String? {
            switch self {
            case .attach(let s): return String(localized: "The lab Mac's disk could not be opened: \(s)")
            case .noData: return String(localized: "The lab Mac's disk has no readable data volume.")
            case .mount(let s): return String(localized: "The lab Mac's data volume could not be read: \(s)")
            }
        }
    }

    @discardableResult
    public static func run(_ tool: String, _ args: [String]) -> (Int32, Data, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return (-1, Data(), error.localizedDescription) }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, d, String(decoding: e, as: UTF8.self))
    }

    /// `writable`: for putting a file in before the lab Mac starts (never while it runs).
    public static func mount(_ image: URL, at mountPoint: URL, writable: Bool = false) throws -> Mounted {
        var args = ["attach", "-imagekey", "diskimage-class=CRawDiskImage", "-nomount", "-noverify", "-noautofsck", "-plist"]
        if !writable { args.append("-readonly") }
        let (st, out, err) = run("/usr/bin/hdiutil", args + [image.path])
        guard st == 0, let plist = try? PropertyListSerialization.propertyList(from: out, format: nil) as? [String: Any],
              let ents = plist["system-entities"] as? [[String: Any]] else { throw Failure.attach(err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let devs = ents.compactMap { $0["dev-entry"] as? String }
        guard let whole = devs.min(by: { $0.count < $1.count }) else { throw Failure.attach("no device") }
        let wholeName = (whole as NSString).lastPathComponent
        // The APFS container inside, and its Data volume.
        var dataDev: String?
        for _ in 0..<20 {
            let (_, list, _) = run("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
            if let p = try? PropertyListSerialization.propertyList(from: list, format: nil) as? [String: Any],
               let containers = p["Containers"] as? [[String: Any]] {
                for c in containers {
                    let stores = (c["PhysicalStores"] as? [[String: Any]])?.compactMap { $0["DeviceIdentifier"] as? String } ?? []
                    guard stores.contains(where: { $0.hasPrefix(wholeName + "s") }) else { continue }
                    for v in (c["Volumes"] as? [[String: Any]]) ?? [] {
                        let roles = v["Roles"] as? [String] ?? []
                        if roles.contains("Data") { dataDev = v["DeviceIdentifier"] as? String }
                    }
                }
            }
            if dataDev != nil { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        guard let dataDev else { detach(whole); throw Failure.noData }
        try? FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let (ms, _, merr) = run("/usr/sbin/diskutil", ["mount"] + (writable ? [] : ["readOnly"]) + ["-mountPoint", mountPoint.path, dataDev])
        guard ms == 0 else { detach(whole); throw Failure.mount(merr.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return Mounted(wholeDisk: whole, root: mountPoint)
    }

    public static func detach(_ whole: String) {
        if run("/usr/bin/hdiutil", ["detach", whole]).0 != 0 { run("/usr/bin/hdiutil", ["detach", "-force", whole]) }
    }

    public static func unmount(_ m: Mounted) { detach(m.wholeDisk) }

    // MARK: listing

    public struct Entry: Sendable {
        public var size: Int64
        public var modified: Double
        public var born: Double
        public var dir: Bool
        public init(size: Int64, modified: Double, born: Double, dir: Bool) { self.size = size; self.modified = modified; self.born = born; self.dir = dir }
    }

    /// Places on the lab Mac's Data volume that say nothing about what a program did (its own indexes and logs).
    public static let skipped: [String] = ["/.Spotlight-V100", "/.fseventsd", "/.DocumentRevisions-V100", "/.TemporaryItems", "/private/var/db/diagnostics",
                                    "/private/var/db/uuidtext", "/private/var/vm", "/private/var/db/Spotlight", "/System/Library/Caches",
                                    "/private/var/db/dyld", "/Library/Caches/com.apple.amsengagementd.classicdatavault"]

    /// Every file and folder of the mounted volume (paths from the volume root, e.g. "/Users/emre/Desktop").
    public static func list(_ root: URL) -> [String: Entry] {
        var out: [String: Entry] = [:]
        out.reserveCapacity(400_000)
        let base = root.path
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .creationDateKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) else { return out }
        for case let u as URL in e {
            let full = u.path
            guard full.hasPrefix(base) else { continue }
            let rel = String(full.dropFirst(base.count))
            if skipped.contains(where: { rel == $0 || rel.hasPrefix($0 + "/") }) { e.skipDescendants(); continue }
            let v = try? u.resourceValues(forKeys: keys)
            out[rel] = Entry(size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate?.timeIntervalSince1970 ?? 0,
                             born: v?.creationDate?.timeIntervalSince1970 ?? 0, dir: v?.isDirectory == true && v?.isSymbolicLink != true)
        }
        return out
    }

    public static func save(_ list: [String: Entry], to url: URL) throws {
        var s = ""
        s.reserveCapacity(list.count * 90)
        for (p, e) in list { s += "\(p)\t\(e.size)\t\(e.modified)\t\(e.born)\t\(e.dir ? 1 : 0)\n" }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    public static func load(_ url: URL) -> [String: Entry]? {
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var out: [String: Entry] = [:]
        out.reserveCapacity(400_000)
        for line in s.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 5 else { continue }
            out[String(f[0])] = Entry(size: Int64(f[1]) ?? 0, modified: Double(f[2]) ?? 0, born: Double(f[3]) ?? 0, dir: f[4] == "1")
        }
        return out
    }
}
