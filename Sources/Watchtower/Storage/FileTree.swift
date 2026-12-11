import Foundation

/// Compact in-memory tree of a scanned volume/folder (struct-of-arrays, ~45 bytes per item).
final class FileTree: @unchecked Sendable {
    static let fDir: UInt8 = 1, fPackage: UInt8 = 2, fSymlink: UInt8 = 4, fHidden: UInt8 = 8
    static let fMount: UInt8 = 16, fRestricted: UInt8 = 32, fDataless: UInt8 = 64, fDeleted: UInt8 = 128

    let rootPath: String
    let rootDisplayName: String
    private(set) var nameBytes: [UInt8] = []
    private(set) var nameOffset: [UInt32] = []
    private(set) var nameLength: [UInt16] = []
    private(set) var parent: [Int32] = []
    private(set) var firstChild: [Int32] = []
    private(set) var nextSibling: [Int32] = []
    var size: [Int64] = []
    private(set) var mtime: [UInt32] = []
    private(set) var atime: [UInt32] = []
    private(set) var btime: [UInt32] = []
    var flags: [UInt8] = []
    var fileCount: [Int32] = []
    let lock = NSLock()
    var finishedAt: Date?

    init(rootPath: String, displayName: String) {
        self.rootPath = rootPath
        self.rootDisplayName = displayName
        reserve(1 << 16)
        _ = append(name: displayName, parent: -1, size: 0, mtime: 0, atime: 0, btime: 0, flags: FileTree.fDir)
    }

    var count: Int { parent.count }

    private func reserve(_ n: Int) {
        nameOffset.reserveCapacity(n); nameLength.reserveCapacity(n); parent.reserveCapacity(n)
        firstChild.reserveCapacity(n); nextSibling.reserveCapacity(n); size.reserveCapacity(n)
        mtime.reserveCapacity(n); atime.reserveCapacity(n); btime.reserveCapacity(n); flags.reserveCapacity(n); fileCount.reserveCapacity(n)
    }

    /// Appends a node and links it under `parent`. Caller must hold `lock` during a scan.
    @discardableResult
    func append(name: String, parent p: Int32, size s: Int64, mtime m: UInt32, atime a: UInt32, btime b: UInt32, flags f: UInt8) -> Int32 {
        let idx = Int32(parent.count)
        let bytes = Array(name.utf8.prefix(Int(UInt16.max)))
        nameOffset.append(UInt32(nameBytes.count))
        nameLength.append(UInt16(bytes.count))
        nameBytes.append(contentsOf: bytes)
        parent.append(p)
        firstChild.append(-1)
        size.append(s)
        mtime.append(m); atime.append(a); btime.append(b)
        flags.append(f)
        fileCount.append(f & FileTree.fDir != 0 ? 0 : 1)
        if p >= 0 {
            nextSibling.append(firstChild[Int(p)])
            firstChild[Int(p)] = idx
        } else {
            nextSibling.append(-1)
        }
        return idx
    }

    func name(_ i: Int32) -> String {
        let ii = Int(i)
        let off = Int(nameOffset[ii]), len = Int(nameLength[ii])
        return String(decoding: nameBytes[off..<(off + len)], as: UTF8.self)
    }

    func path(_ i: Int32) -> String {
        if i == 0 { return rootPath }
        var comps: [String] = []
        var cur = i
        while cur > 0 {
            comps.append(name(cur))
            cur = parent[Int(cur)]
        }
        let suffix = comps.reversed().joined(separator: "/")
        return rootPath == "/" ? "/" + suffix : rootPath + "/" + suffix
    }

    func isDir(_ i: Int32) -> Bool { flags[Int(i)] & FileTree.fDir != 0 }
    func isPackage(_ i: Int32) -> Bool { flags[Int(i)] & FileTree.fPackage != 0 }
    func isDeleted(_ i: Int32) -> Bool { flags[Int(i)] & FileTree.fDeleted != 0 }

    func children(_ i: Int32) -> [Int32] {
        var out: [Int32] = []
        var c = firstChild[Int(i)]
        while c >= 0 {
            if flags[Int(c)] & FileTree.fDeleted == 0 { out.append(c) }
            c = nextSibling[Int(c)]
        }
        return out
    }

    func sortedChildren(_ i: Int32) -> [Int32] {
        children(i).sorted { size[Int($0)] > size[Int($1)] }
    }

    func date(_ v: UInt32) -> Date? { v == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(v)) }
    func modified(_ i: Int32) -> Date? { date(mtime[Int(i)]) }
    func accessed(_ i: Int32) -> Date? { date(atime[Int(i)]) }
    func created(_ i: Int32) -> Date? { date(btime[Int(i)]) }

    func ancestors(_ i: Int32) -> [Int32] {
        var out: [Int32] = []
        var cur = i
        while cur >= 0 { out.append(cur); cur = cur == 0 ? -1 : parent[Int(cur)] }
        return out.reversed()
    }

    /// Bottom-up size and file-count accumulation (children always have larger indices than parents).
    func accumulate() {
        var i = count - 1
        while i > 0 {
            let p = Int(parent[i])
            if p >= 0 {
                size[p] += size[i]
                fileCount[p] += fileCount[i]
            }
            i -= 1
        }
    }

    /// Marks a node deleted and subtracts its size from all ancestors.
    func markDeleted(_ i: Int32) {
        let s = size[Int(i)], c = fileCount[Int(i)]
        flags[Int(i)] |= FileTree.fDeleted
        var p = parent[Int(i)]
        while p >= 0 {
            size[Int(p)] -= s
            fileCount[Int(p)] -= c
            p = p == 0 ? -1 : parent[Int(p)]
        }
    }

    /// Finds the node index for an absolute path (walks from the root).
    func index(of path: String) -> Int32? {
        guard path.hasPrefix(rootPath) else { return nil }
        if path == rootPath { return 0 }
        var rel = String(path.dropFirst(rootPath.count))
        if rel.hasPrefix("/") { rel.removeFirst() }
        var cur: Int32 = 0
        for comp in rel.split(separator: "/") {
            var found: Int32?
            var c = firstChild[Int(cur)]
            while c >= 0 {
                if name(c) == comp { found = c; break }
                c = nextSibling[Int(c)]
            }
            guard let f = found else { return nil }
            cur = f
        }
        return cur
    }

    /// All file indices (not directories) above a size, for large-file and duplicate analyses.
    func files(minSize: Int64) -> [Int32] {
        var out: [Int32] = []
        for i in 1..<count where flags[i] & (FileTree.fDir | FileTree.fDeleted) == 0 && size[i] >= minSize {
            out.append(Int32(i))
        }
        return out
    }
}
