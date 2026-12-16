import Foundation
import Darwin
import WatchtowerKit

/// One Endpoint Security event from the helper (build 5, `HelperEvent.es`): the exact process and what it did.
struct ESEvent: Sendable {
    var time: Date
    var pid: Int32, ppid: Int32, originalPpid: Int32, responsiblePid: Int32
    var exe: String, signingID: String, teamID: String, platform: Bool
    var op: String, path: String, path2: String
    var uid: Int

    init(time: Date, pid: Int32, ppid: Int32 = 1, originalPpid: Int32 = 0, responsiblePid: Int32 = 0, exe: String, signingID: String = "",
         teamID: String = "", platform: Bool, op: String, path: String = "", path2: String = "", uid: Int = 501) {
        self.time = time; self.pid = pid; self.ppid = ppid; self.originalPpid = originalPpid; self.responsiblePid = responsiblePid
        self.exe = exe; self.signingID = signingID; self.teamID = teamID; self.platform = platform
        self.op = op; self.path = path; self.path2 = path2; self.uid = uid
    }

    init?(_ a: [JSONValue]) {
        guard a.count >= 12 else { return nil }
        func i(_ n: Int) -> Int32 { Int32(truncatingIfNeeded: a[n].intValue ?? 0) }
        self.init(time: Date(timeIntervalSince1970: a[0].doubleValue ?? 0), pid: i(1), ppid: i(2), originalPpid: i(3), responsiblePid: i(4),
                  exe: a[5].stringValue ?? "", signingID: a[6].stringValue ?? "", teamID: a[7].stringValue ?? "", platform: a[8].boolValue ?? false,
                  op: a[9].stringValue ?? "", path: a[10].stringValue ?? "", path2: a[11].stringValue ?? "", uid: a.count > 12 ? (a[12].intValue ?? 0) : 0)
    }

    /// The op names the rest of Install Detective uses (fs_usage's).
    var fsOp: String {
        switch op {
        case "create": return "creat"
        case "setmode": return "chmod"
        case "setowner": return "chown"
        case "setextattr", "deleteextattr": return "setxattr"
        default: return op
        }
    }
}

/// Who did a write: the program, and who signed it.
struct InstallWriter: Codable, Hashable, Sendable {
    var name: String
    var path: String
    var team: String?
    var signer: String?
    var apple: Bool?

    init(name: String, path: String, team: String? = nil, signer: String? = nil, apple: Bool? = nil) {
        self.name = name; self.path = path; self.team = team; self.signer = signer; self.apple = apple
    }

    init(_ p: ProcessLineage.Entry) {
        let program = p.script.isEmpty ? p.exe : p.script
        self.init(name: (program as NSString).lastPathComponent, path: program, team: p.team.isEmpty ? nil : p.team,
                  signer: p.signingID.isEmpty ? nil : p.signingID, apple: p.platform)
    }

    /// "GoogleUpdater (Google, EQHXZ8M8AV)" style text for the report.
    var display: String {
        if let app = ProcKit.outermostAppBundle(of: path) {
            let appName = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
            return appName == name ? name : "\(name) — \(appName)"
        }
        return name
    }
}

/// A change made during a recording by software that was already installed and has nothing to do with the install
/// (another app updating itself, a sync tool…): proven by its process tree, kept out of the report and shown apart.
struct InstallUnrelated: Codable, Hashable, Sendable, Identifiable {
    var id: String { path + "|" + owner.path }
    var path: String
    var writer: InstallWriter
    /// The installed program the writer belongs to (itself, or the parent that started it).
    var owner: InstallWriter
    var count: Int
    var first: Date
    /// The last write deleted it.
    var deleted: Bool?
}

/// Where a write came from, decided from the writer's process tree.
enum InstallOrigin: String, Codable, Sendable {
    /// The installation itself: the installer, the new app, a program it put down or started, or their children.
    case install
    /// Only Apple's own programs (Finder, cp, cfprefsd, a shell…): the usual rules about install places decide.
    case system
    /// Software that was installed before the recording (and is not what is being recorded) or its children.
    case other
}

/// The process tree as Endpoint Security reports it (fork/exec and the process of every event).
final class ProcessLineage {
    struct Entry: Hashable {
        var exe: String
        var signingID: String = ""
        var team: String = ""
        var platform: Bool
        var ppid: Int32 = 0
        var originalPpid: Int32 = 0
        var responsiblePid: Int32 = 0
        /// The script a shell or interpreter runs (an app whose executable is a script runs as /bin/bash).
        var script: String = ""

        var programs: [String] { script.isEmpty ? [exe] : [exe, script] }
    }

    private(set) var table: [Int32: Entry] = [:]
    private var lookedUp: Set<Int32> = []

    func note(_ e: ESEvent) {
        guard e.pid > 0, !e.exe.isEmpty else { return }
        var script = ""
        switch e.op {
        case "exec": script = e.path2
        case "fork": if let parent = table[e.ppid], parent.exe == e.exe { script = parent.script }
        default: if let old = table[e.pid], old.exe == e.exe { script = old.script }
        }
        table[e.pid] = Entry(exe: e.exe, signingID: e.signingID, team: e.teamID, platform: e.platform,
                             ppid: e.ppid, originalPpid: e.originalPpid, responsiblePid: e.responsiblePid, script: script)
        if table.count > 40_000 { table.removeAll(keepingCapacity: true); lookedUp.removeAll() }
    }

    func reset() { table.removeAll(); lookedUp.removeAll() }

    /// The process, its ancestors (the original parent when the real one has gone) and its responsible process.
    func chain(_ pid: Int32) -> [Entry] {
        var out: [Entry] = []
        var seen: Set<Int32> = []
        var p = pid
        while p > 1, out.count < 12, !seen.contains(p), let e = entry(p) {
            seen.insert(p)
            out.append(e)
            let parent = e.ppid > 1 ? e.ppid : e.originalPpid
            if out.count == 1, e.responsiblePid > 1, e.responsiblePid != pid, let r = entry(e.responsiblePid) {
                seen.insert(e.responsiblePid)
                out.append(r)
            }
            p = parent
        }
        return out
    }

    /// A process that started before the recording (Finder, an updater running for a while): read from the system.
    private func entry(_ pid: Int32) -> Entry? {
        if let e = table[pid] { return e }
        guard !lookedUp.contains(pid) else { return nil }
        lookedUp.insert(pid)
        guard let path = ProcKit.path(of: pid) else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let ppid: Int32 = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? Int32(info.pbi_ppid) : 0
        let e = Entry(exe: path, platform: Self.looksLikeSystem(path), ppid: ppid)
        table[pid] = e
        return e
    }

    static func looksLikeSystem(_ path: String) -> Bool {
        ["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// Apple's installer processes: what they write is part of an install.
    static let installerExecutables: Set<String> = ["installer", "Installer", "installd", "system_installd", "package_script_service",
                                                    "shove", "Installer Progress", "PackageKit", "DiskImageMounter", "storedownloadd",
                                                    "appstoreagent", "App Store"]

    /// Places where installed software lives: a program there that was installed before the recording is not the install.
    static func isInstalledSoftwarePlace(_ path: String, home: String) -> Bool {
        ["/Applications/", home + "/Applications/", "/Library/", home + "/Library/", "/usr/local/", "/opt/", "/Users/Shared/"].contains { path.hasPrefix($0) }
    }

    /// Decides the origin of a write from the writer's chain. `isSeed` says whether a program belongs to what is being
    /// recorded (the new app, the opened file, the disk image, an item the install added); `existedBefore` whether a
    /// program file was there before the recording started.
    static func origin(_ chain: [Entry], home: String, isSeed: (String) -> Bool, existedBefore: (String) -> Bool) -> (InstallOrigin, Entry?) {
        if let hit = chain.first(where: { $0.programs.contains(where: isSeed) || ($0.platform && installerExecutables.contains(($0.exe as NSString).lastPathComponent)) }) {
            return (.install, hit)
        }
        // What the user runs in a terminal (brew, a vendor's install script) is theirs: the place rules decide.
        if chain.contains(where: { isTerminal($0.exe) }) { return (.system, nil) }
        if let other = chain.first(where: { e in
            e.programs.contains { p in !looksLikeSystem(p) && isInstalledSoftwarePlace(p, home: home) && existedBefore(p) } && !(e.platform && e.script.isEmpty)
        }) {
            return (.other, other)
        }
        return (.system, nil)
    }

    static let terminalApps = ["/Terminal.app/", "/iTerm.app/", "/Warp.app/", "/Ghostty.app/", "/Alacritty.app/", "/kitty.app/", "/WezTerm.app/",
                               "/Hyper.app/", "/Tabby.app/"]
    static func isTerminal(_ exe: String) -> Bool { terminalApps.contains { exe.contains($0) } }
}
