import Foundation
import AppKit
import CoreServices
import UniformTypeIdentifiers
import CryptoKit

/// Everything Watchtower can learn about one file or folder: dates, origin, owner app, who has it open.
struct FileDetails: Sendable {
    var path: String
    var name: String
    var kind: String
    var isDirectory: Bool
    var allocatedSize: Int64
    var logicalSize: Int64
    var itemCount: Int?
    var created: Date?
    var modified: Date?
    var accessed: Date?
    var lastOpened: Date?
    var dateAdded: Date?
    var useCount: Int?
    var whereFrom: [String] = []
    var downloadedBy: String?
    var downloadedAt: Date?
    var creatorApp: String?
    var ownerApp: String?
    var ownerInstalled: Bool?
    var ownerReason: String?
    var posixOwner: String?
    var permissions: String?
    var tags: [String] = []
    var isHidden = false
    var isPackage = false
    var smartNote: String?
    var risk: CleanupRisk?

    static func load(path: String, treeSize: Int64?, itemCount: Int?) -> FileDetails {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
                                         .contentAccessDateKey, .addedToDirectoryDateKey, .localizedTypeDescriptionKey, .tagNamesKey, .isHiddenKey, .isPackageKey]
        let v = try? url.resourceValues(forKeys: keys)
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: path)
        var d = FileDetails(path: path, name: url.lastPathComponent, kind: v?.localizedTypeDescription ?? "Öğe",
                            isDirectory: v?.isDirectory ?? false,
                            allocatedSize: treeSize ?? Int64(v?.totalFileAllocatedSize ?? 0),
                            logicalSize: Int64(v?.fileSize ?? 0), itemCount: itemCount,
                            created: v?.creationDate, modified: v?.contentModificationDate, accessed: v?.contentAccessDate,
                            dateAdded: v?.addedToDirectoryDate)
        d.tags = v?.tagNames ?? []
        d.isHidden = v?.isHidden ?? false
        d.isPackage = v?.isPackage ?? false
        d.posixOwner = attrs?[.ownerAccountName] as? String
        if let perm = attrs?[.posixPermissions] as? NSNumber { d.permissions = String(perm.intValue, radix: 8) }

        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString) {
            d.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            d.useCount = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue
            d.whereFrom = (MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String]) ?? []
            d.creatorApp = MDItemCopyAttribute(item, kMDItemCreator) as? String
            if let downloaded = MDItemCopyAttribute(item, "kMDItemDownloadedDate" as CFString) as? [Date] { d.downloadedAt = downloaded.first }
        }
        if let q = quarantine(path) {
            d.downloadedBy = q.agent
            d.downloadedAt = d.downloadedAt ?? q.date
        }
        let owner = inferOwner(path)
        d.ownerApp = owner.name
        d.ownerInstalled = owner.installed
        d.ownerReason = owner.reason
        let note = smartNote(path: path, isDir: d.isDirectory, owner: owner)
        d.smartNote = note.0
        d.risk = note.1
        return d
    }

    static func quarantine(_ path: String) -> (agent: String?, date: Date?)? {
        let size = getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard getxattr(path, "com.apple.quarantine", &buf, size, 0, 0) > 0 else { return nil }
        let parts = String(decoding: buf, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        var date: Date?
        if parts.count > 1, let t = UInt64(parts[1], radix: 16) { date = Date(timeIntervalSince1970: TimeInterval(t)) }
        let agent = parts.count > 2 && !parts[2].isEmpty ? String(parts[2]) : nil
        return (agent, date)
    }

    /// Guesses which application owns a path from its location (~/Library/<area>/<bundle id or app name>/...).
    static func inferOwner(_ path: String) -> (name: String?, installed: Bool?, reason: String?) {
        if let app = ProcKit.outermostAppBundle(of: path) {
            return (FileManager.default.displayName(atPath: app).replacingOccurrences(of: ".app", with: ""), true, "Uygulama paketinin içinde")
        }
        let home = NSHomeDirectory()
        let areas = ["/Library/Application Support/", "/Library/Caches/", "/Library/Containers/", "/Library/Group Containers/",
                     "/Library/Preferences/", "/Library/Logs/", "/Library/Saved Application State/", "/Library/HTTPStorages/", "/Library/WebKit/",
                     "/Library/Application Scripts/", "/Library/Cookies/"]
        for area in areas {
            for base in [home + area, area] where path.hasPrefix(base) {
                let rest = path.dropFirst(base.count)
                guard let first = rest.split(separator: "/").first else { continue }
                let folder = String(first)
                if folder.lowercased().hasPrefix("com.apple.") { return ("macOS (\(folder))", true, "Apple sistem bileşeni") }
                let owner = AppInventory.shared.owner(forFolderName: folder)
                if let a = owner.app { return (a.name, true, "\(area.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) içindeki ‘\(folder)’ klasörü") }
                if owner.bundleLike { return (owner.guessedName, false, "‘\(folder)’ kimliğine sahip uygulama yüklü değil") }
                return (folder, nil, "Klasör adından tahmin edildi")
            }
        }
        if path.hasPrefix(home + "/Downloads/") { return (quarantine(path)?.agent ?? "İndirilenler", nil, "İndirilen dosya") }
        if path.hasPrefix(home + "/Library/Developer/") { return ("Xcode / geliştirici araçları", nil, nil) }
        if path.hasPrefix(home + "/.npm") || path.contains("/node_modules") { return ("Node.js / npm", nil, nil) }
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/bin") || path.hasPrefix("/sbin") { return ("macOS", true, "Sistem dosyası (salt okunur)") }
        if path.hasPrefix("/Library/") { return ("Sistem geneli (tüm kullanıcılar)", nil, nil) }
        if path.hasPrefix("/private/var/vm") { return ("macOS sanal bellek", true, "Takas (swap) / uyku görüntüsü") }
        return (nil, nil, nil)
    }

    static func smartNote(path: String, isDir: Bool, owner: (name: String?, installed: Bool?, reason: String?)) -> (String?, CleanupRisk?) {
        let p = path
        let home = NSHomeDirectory()
        if p.hasPrefix("/System/") { return ("macOS'in korumalı sistem dosyası. Silinemez ve silinmemelidir.", .caution) }
        if p.hasPrefix("/private/var/vm") { return ("macOS'in sanal bellek (swap) ve uyku dosyaları. Sistem otomatik yönetir; elle silmeyin.", .caution) }
        if p.hasPrefix(home + "/Library/Caches/") || p.contains("/Cache/") || p.hasSuffix("/Cache") || p.contains("/Code Cache") || p.contains("/GPUCache") {
            return ("Önbellek: uygulama gerektiğinde yeniden oluşturur. Silmek güvenlidir (uygulama kapalıyken tercih edin).", .safe)
        }
        if p.hasPrefix(home + "/Library/Logs/") { return ("Günlük dosyası: silmek güvenlidir.", .safe) }
        if p.contains("/Xcode/DerivedData") { return ("Xcode derleme ara dosyaları: güvenle silinebilir.", .safe) }
        if p.hasPrefix(home + "/.Trash/") { return ("Çöp Sepetindeki öğe.", .safe) }
        if p.hasPrefix(home + "/Library/Mobile Documents/") { return ("iCloud Drive dosyası. Silerseniz tüm cihazlarınızdan silinir.", .caution) }
        if p.hasPrefix(home + "/Library/Messages/") { return ("Mesajlar verisi — kişisel içerik.", .caution) }
        if p.hasPrefix(home + "/Library/Mail/") { return ("Mail veritabanı/e-postalar. Mail uygulamasından yönetin.", .caution) }
        if p.hasPrefix(home + "/Pictures/Photos Library.photoslibrary") || p.hasSuffix(".photoslibrary") { return ("Fotoğraflar kitaplığı. İçinden dosya silmeyin; Fotoğraflar uygulamasını kullanın.", .caution) }
        if p.hasPrefix(home + "/Library/Keychains") { return ("Anahtar zinciri — şifreleriniz. Kesinlikle silmeyin.", .caution) }
        if owner.installed == false { return ("Bu verinin sahibi olan uygulama (\(owner.name ?? "?")) artık yüklü değil; kalıntı olabilir.", .review) }
        if p.hasPrefix(home + "/Library/Application Support/") { return ("Uygulama verisi (ayarlar, veritabanları, oturumlar). Silerseniz \(owner.name ?? "uygulama") sıfırlanabilir.", .review) }
        if p.hasPrefix(home + "/Library/Containers/") || p.hasPrefix(home + "/Library/Group Containers/") { return ("Korumalı (sandbox) uygulama verisi. Uygulama kullanılıyorsa silmeyin.", .review) }
        if p.hasPrefix("/Applications/") && p.hasSuffix(".app") { return ("Uygulama. Kaldırmak için Uygulamalar sekmesini kullanın; destek dosyaları da temizlenir.", .review) }
        if p.contains("/node_modules") { return ("npm bağımlılıkları: `npm install` ile yeniden indirilebilir.", .safe) }
        if p.hasPrefix(home + "/Documents") || p.hasPrefix(home + "/Desktop") || p.hasPrefix(home + "/Pictures") || p.hasPrefix(home + "/Movies") || p.hasPrefix(home + "/Music") {
            return ("Kişisel dosyalarınızın bulunduğu konum.", .caution)
        }
        return (nil, nil)
    }

    /// Processes (of this user) that currently have the file, or something inside the folder, open.
    static func processesUsing(path: String) -> [(pid: Int32, name: String)] {
        var out: [(Int32, String)] = []
        let myUID = getuid()
        for pid in ProcKit.allPids() where pid > 0 {
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) <= 0 { continue }
            if bsd.pbi_uid != myUID { continue }
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            if size <= 0 { continue }
            let count = Int(size) / MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count + 8)
            let r = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            if r <= 0 { continue }
            let n = Int(r) / MemoryLayout<proc_fdinfo>.stride
            var hit = false
            for fd in fds.prefix(n) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var vi = vnode_fdinfowithpath()
                let rr = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vi, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
                guard rr > 0 else { continue }
                let p = withUnsafeBytes(of: &vi.pvip.vip_path) { raw -> String in
                    let b = raw.bindMemory(to: UInt8.self)
                    let len = b.firstIndex(of: 0) ?? b.count
                    return String(decoding: b.prefix(len), as: UTF8.self)
                }
                if p == path || p.hasPrefix(path + "/") { hit = true; break }
            }
            if hit {
                let name = IdentityCache.shared.identity(pid: pid).displayName
                out.append((pid, name))
            }
        }
        return out
    }
}

/// Duplicate detection over a scanned tree: same size -> same 64 KB head -> same full SHA-256.
struct DuplicateGroup: Identifiable, Sendable {
    let id = UUID()
    var size: Int64
    var paths: [String]
    var wasted: Int64 { size * Int64(max(0, paths.count - 1)) }
}

enum DuplicateFinder {
    static func find(tree: FileTree, minSize: Int64 = 1_000_000, progress: @escaping @Sendable (Double) -> Void, cancelled: @escaping @Sendable () -> Bool) -> [DuplicateGroup] {
        tree.lock.lock()
        let files = tree.files(minSize: minSize)
        var bySize: [Int64: [String]] = [:]
        for i in files {
            let p = tree.path(i)
            if p.contains(".app/") || p.hasPrefix("/System/Volumes/Data/System") || p.contains("/.git/") || p.contains("/Library/Caches/") { continue }
            if tree.flags[Int(i)] & FileTree.fDataless != 0 { continue }
            bySize[tree.size[Int(i)], default: []].append(p)
        }
        tree.lock.unlock()
        let candidates = bySize.filter { $0.value.count > 1 }
        var result: [DuplicateGroup] = []
        var done = 0
        let total = max(1, candidates.count)
        var lastReport = Date()
        for (size, paths) in candidates.sorted(by: { $0.key > $1.key }) {
            if cancelled() { break }
            var byHead: [String: [String]] = [:]
            for p in paths { if let h = hash(p, limit: 65536) { byHead[h, default: []].append(p) } }
            for (_, same) in byHead where same.count > 1 {
                var byFull: [String: [String]] = [:]
                for p in same { if let h = hash(p, limit: nil) { byFull[h, default: []].append(p) } }
                for (_, dup) in byFull where dup.count > 1 { result.append(DuplicateGroup(size: size, paths: dup.sorted())) }
            }
            done += 1
            // The biggest files come first and take longest: report by time too, so the bar never looks stuck.
            if done % 20 == 0 || Date().timeIntervalSince(lastReport) > 0.3 {
                progress(Double(done) / Double(total)); lastReport = Date()
            }
        }
        progress(1)
        return result.sorted { $0.wasted > $1.wasted }
    }

    static func hash(_ path: String, limit: Int?) -> String? { FileHash.sha256(path, limit: limit) }
}

/// Finds an application's support files across ~/Library for a complete uninstall.
enum AppLeftovers {
    static func find(for app: InstalledApp) -> [(path: String, size: Int64)] {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var hits: [String] = []
        let bid = app.bundleID?.lowercased()
        let nameKey = AppInventory.normalize(app.name)
        let areas = ["/Library/Application Support", "/Library/Caches", "/Library/Containers", "/Library/Group Containers", "/Library/Preferences",
                     "/Library/Saved Application State", "/Library/HTTPStorages", "/Library/WebKit", "/Library/Logs", "/Library/Application Scripts",
                     "/Library/LaunchAgents", "/Library/Cookies"]
        for area in areas {
            let dir = home + area
            for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let l = item.lowercased()
                var match = false
                if let bid, l.hasPrefix(bid) || l.contains("." + bid) || l == bid + ".plist" { match = true }
                if !match, AppInventory.normalize(item) == nameKey, nameKey.count >= 4 { match = true }
                if match { hits.append(dir + "/" + item) }
            }
        }
        return hits.map { ($0, PathSize.measure($0).size) }.sorted { $0.size > $1.size }
    }
}

/// SHA-256 of a file (or of its first `limit` bytes) with constant memory.
/// FileHandle.readData returns autoreleased chunks that a long background loop never frees: hashing duplicate
/// candidates that way held 14 GB and filled the disk with swap. Read into one reused buffer instead, and keep the
/// one-off reads out of the file cache (F_NOCACHE) so a big scan does not push other apps' memory out.
enum FileHash {
    static func sha256(_ path: String, limit: Int? = nil) -> String? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let capacity = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var hasher = SHA256()
        var remaining = limit ?? Int.max
        while remaining > 0 {
            let n = read(fd, buffer, min(capacity, remaining))
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            remaining -= n
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
