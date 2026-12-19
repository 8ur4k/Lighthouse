import Foundation
import Darwin

/// High-speed parallel directory scanner built on getattrlistbulk(2) — one syscall returns the name,
/// type, dates and allocated size of many directory entries at once.
final class DiskScanner: @unchecked Sendable {
    struct Progress: Sendable {
        var files: Int = 0
        var directories: Int = 0
        var bytes: Int64 = 0
        var restricted: Int = 0
        var currentPath: String = ""
        var elapsed: TimeInterval = 0
        var done = false
        var cancelled = false
    }

    private let tree: FileTree
    private var queue: [(Int32, String)] = []
    private let cond = NSCondition()
    private var active = 0
    private var cancelled = false
    private var progress = Progress()
    private let progressLock = NSLock()
    private var seenInodes = Set<UInt64>()
    private let rootDev: Int32
    private let excluded: Set<String>
    private let start = Date()

    init(tree: FileTree, excluded: Set<String> = []) {
        self.tree = tree
        self.excluded = excluded
        var st = stat()
        rootDev = stat(tree.rootPath, &st) == 0 ? Int32(st.st_dev) : -1
    }

    var currentProgress: Progress {
        progressLock.lock(); defer { progressLock.unlock() }
        var p = progress
        p.elapsed = Date().timeIntervalSince(start)
        return p
    }

    func cancel() {
        cond.lock()
        cancelled = true
        cond.broadcast()
        cond.unlock()
    }

    /// Scans synchronously using `threads` workers. Returns when finished or cancelled.
    func run(threads: Int = 8) {
        cond.lock()
        queue.append((0, tree.rootPath))
        cond.unlock()
        let group = DispatchGroup()
        for _ in 0..<max(1, threads) {
            group.enter()
            Thread.detachNewThread { [self] in
                worker()
                group.leave()
            }
        }
        group.wait()
        if !cancelled {
            tree.lock.lock()
            tree.accumulate()
            tree.finishedAt = Date()
            tree.lock.unlock()
        }
        progressLock.lock()
        progress.done = true
        progress.cancelled = cancelled
        progressLock.unlock()
    }

    private func worker() {
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            cond.lock()
            while queue.isEmpty && active > 0 && !cancelled { cond.wait() }
            if cancelled || (queue.isEmpty && active == 0) {
                cond.broadcast()
                cond.unlock()
                return
            }
            let item = queue.removeLast()
            active += 1
            cond.unlock()

            let subdirs = SelfMeter.measure("storage") { scanDirectory(index: item.0, path: item.1, buffer: &buffer) }

            cond.lock()
            queue.append(contentsOf: subdirs)
            active -= 1
            cond.broadcast()
            cond.unlock()
        }
    }

    private struct Entry {
        var name: String
        var isDir: Bool
        var isLink: Bool
        var size: Int64
        var mtime: UInt32
        var atime: UInt32
        var btime: UInt32
        var hidden: Bool
        var dataless: Bool
        var dev: Int32
        var fileID: UInt64
        var links: UInt32
    }

    private func scanDirectory(index: Int32, path: String, buffer: inout [UInt8]) -> [(Int32, String)] {
        let fd = open(path, O_RDONLY | O_DIRECTORY)
        if fd < 0 {
            tree.lock.lock()
            tree.flags[Int(index)] |= FileTree.fRestricted
            tree.lock.unlock()
            progressLock.lock(); progress.restricted += 1; progressLock.unlock()
            return []
        }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        // RETURNED_ATTRS | NAME | DEVID | OBJTYPE | CRTIME | MODTIME | ACCTIME | FLAGS | FILEID | ERROR
        attrs.commonattr = 0x8000_0000 | 0x0000_0001 | 0x0000_0002 | 0x0000_0008 | 0x0000_0200 | 0x0000_0400 | 0x0000_1000 | 0x0004_0000 | 0x0200_0000 | 0x2000_0000
        // LINKCOUNT | ALLOCSIZE
        attrs.fileattr = 0x0000_0001 | 0x0000_0004

        var entries: [Entry] = []
        while true {
            let n = buffer.withUnsafeMutableBytes { raw in
                getattrlistbulk(fd, &attrs, raw.baseAddress, raw.count, 0)
            }
            if n <= 0 { break }
            buffer.withUnsafeBytes { raw in
                var off = 0
                for _ in 0..<Int(n) {
                    let entryStart = off
                    let length = Int(raw.loadUnaligned(fromByteOffset: off, as: UInt32.self))
                    if length == 0 { break }
                    var p = off + 4
                    let common = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self)
                    let fileAttrs = raw.loadUnaligned(fromByteOffset: p + 12, as: UInt32.self)
                    p += 20
                    var errorCode: UInt32 = 0
                    if common & 0x2000_0000 != 0 { errorCode = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self); p += 4 }
                    var name = ""
                    if common & 0x0000_0001 != 0 {
                        let dataOff = Int(raw.loadUnaligned(fromByteOffset: p, as: Int32.self))
                        let len = Int(raw.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self))
                        let start = p + dataOff
                        if len > 1, start >= 0, start + len <= raw.count {
                            name = String(decoding: UnsafeRawBufferPointer(rebasing: raw[start..<(start + len - 1)]), as: UTF8.self)
                        }
                        p += 8
                    }
                    var dev: Int32 = rootDev
                    if common & 0x0000_0002 != 0 { dev = raw.loadUnaligned(fromByteOffset: p, as: Int32.self); p += 4 }
                    var objType: UInt32 = 0
                    if common & 0x0000_0008 != 0 { objType = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self); p += 4 }
                    var bt: UInt32 = 0, mt: UInt32 = 0, at: UInt32 = 0
                    if common & 0x0000_0200 != 0 { bt = UInt32(clamping: max(0, raw.loadUnaligned(fromByteOffset: p, as: Int.self))); p += 16 }
                    if common & 0x0000_0400 != 0 { mt = UInt32(clamping: max(0, raw.loadUnaligned(fromByteOffset: p, as: Int.self))); p += 16 }
                    if common & 0x0000_1000 != 0 { at = UInt32(clamping: max(0, raw.loadUnaligned(fromByteOffset: p, as: Int.self))); p += 16 }
                    var bsdFlags: UInt32 = 0
                    if common & 0x0004_0000 != 0 { bsdFlags = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self); p += 4 }
                    var fileID: UInt64 = 0
                    if common & 0x0200_0000 != 0 { fileID = raw.loadUnaligned(fromByteOffset: p, as: UInt64.self); p += 8 }
                    var links: UInt32 = 1
                    var alloc: Int64 = 0
                    if fileAttrs & 0x0000_0001 != 0 { links = raw.loadUnaligned(fromByteOffset: p, as: UInt32.self); p += 4 }
                    if fileAttrs & 0x0000_0004 != 0 { alloc = raw.loadUnaligned(fromByteOffset: p, as: Int64.self); p += 8 }
                    off = entryStart + length
                    if errorCode != 0 || name.isEmpty { continue }
                    // VREG=1 VDIR=2 VLNK=5
                    let isDir = objType == 2
                    let isLink = objType == 5
                    entries.append(Entry(name: name, isDir: isDir, isLink: isLink, size: isDir ? 0 : max(0, alloc), mtime: mt, atime: at, btime: bt,
                                         hidden: name.hasPrefix(".") || (bsdFlags & 0x8000) != 0, dataless: (bsdFlags & 0x4000_0000) != 0,
                                         dev: dev, fileID: fileID, links: links))
                }
            }
        }

        var subdirs: [(Int32, String)] = []
        var addedBytes: Int64 = 0
        var addedFiles = 0, addedDirs = 0
        tree.lock.lock()
        for var e in entries {
            if !e.isDir && e.links > 1 {
                if seenInodes.contains(e.fileID) { e.size = 0 } else { seenInodes.insert(e.fileID) }
            }
            var f: UInt8 = 0
            if e.isDir { f |= FileTree.fDir }
            if e.isLink { f |= FileTree.fSymlink }
            if e.hidden { f |= FileTree.fHidden }
            if e.dataless { f |= FileTree.fDataless }
            let childPath = path == "/" ? "/" + e.name : path + "/" + e.name
            let crossesMount = e.isDir && e.dev != rootDev
            if crossesMount { f |= FileTree.fMount }
            if e.isDir && isPackageName(e.name) { f |= FileTree.fPackage }
            let idx = tree.append(name: e.name, parent: index, size: e.size, mtime: e.mtime, atime: e.atime, btime: e.btime, flags: f)
            if e.isDir {
                addedDirs += 1
                if !crossesMount && !excluded.contains(childPath) { subdirs.append((idx, childPath)) }
            } else {
                addedFiles += 1
                addedBytes += e.size
            }
        }
        tree.lock.unlock()

        progressLock.lock()
        progress.files += addedFiles
        progress.directories += addedDirs
        progress.bytes += addedBytes
        progress.currentPath = path
        progressLock.unlock()
        return subdirs
    }

    private func isPackageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["app", "bundle", "framework", "photoslibrary", "musiclibrary", "tvlibrary", "plugin", "kext", "xcarchive", "pkg", "mpkg",
                "rtfd", "pages", "numbers", "key", "sparsebundle", "vmwarevm", "pvm", "utm", "fcpbundle", "logicx", "imovielibrary",
                "photolibrary", "lrdata", "xcodeproj", "xcworkspace", "playground", "appex", "systemextension", "saver", "prefPane", "qlgenerator", "mdimporter"].contains(ext)
    }
}

/// Mounted volume information for the storage overview.
struct VolumeInfo: Identifiable, Sendable {
    var id: String { url.path }
    var url: URL
    var name: String
    var total: Int64
    var available: Int64
    var availableImportant: Int64
    var isInternal: Bool
    var isRoot: Bool
    var isRemovable: Bool
    var format: String
    var used: Int64 { total - available }
    var purgeable: Int64 { max(0, availableImportant - available) }

    static func all() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsRemovableKey, .volumeLocalizedFormatDescriptionKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.volumeIsBrowsable ?? true else { continue }
            let total = Int64(v.volumeTotalCapacity ?? 0)
            if total < 100_000_000 { continue }
            let isRoot = v.volumeIsRootFileSystem ?? (u.path == "/")
            out.append(VolumeInfo(url: u, name: v.volumeName ?? u.lastPathComponent, total: total,
                                  available: Int64(v.volumeAvailableCapacity ?? 0),
                                  availableImportant: v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0),
                                  isInternal: v.volumeIsInternal ?? false, isRoot: isRoot, isRemovable: v.volumeIsRemovable ?? false,
                                  format: v.volumeLocalizedFormatDescription ?? ""))
        }
        return out.sorted { ($0.isRoot ? 0 : 1, $0.name) < ($1.isRoot ? 0 : 1, $1.name) }
    }
}
