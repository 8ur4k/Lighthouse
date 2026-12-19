import Foundation

/// Identifiers and well-known locations shared by the app, the privileged helper and the MCP bridge.
public enum WT {
    public static let appBundleID = "io.watchtower.app"
    public static let helperLabel = "io.watchtower.helper"
    public static let helperVersion = 7
    /// The helper's own build: raised when its code changes without a protocol change. A lower build is an optional
    /// update (no orange button, no forced password prompt); only a lower `helperVersion` makes an update required.
    public static let helperBuild = 5

    /// Installed helper locations (root owned).
    public static let helperInstallPath = "/Library/PrivilegedHelperTools/io.watchtower.helper"
    public static let helperPlistPath = "/Library/LaunchDaemons/io.watchtower.helper.plist"
    public static let helperSocketDir = "/var/run/io.watchtower.helper"
    public static let helperSocketPath = "/var/run/io.watchtower.helper/helper.sock"
    public static let helperStateDir = "/Library/Application Support/Watchtower Helper"
    public static let helperLogPath = "/Library/Logs/Watchtower/helper.log"

    /// pf anchor used for per-app firewall and bandwidth rules. Evaluated by the default
    /// macOS ruleset through `anchor "com.apple/*"` and `dummynet-anchor "com.apple/*"`.
    public static let pfAnchor = "com.apple/250.Watchtower"
    public static let hostsBeginMarker = "# >>> Watchtower managed block list (do not edit) >>>"
    public static let hostsEndMarker = "# <<< Watchtower managed block list <<<"

    /// Per-user data directory (~/Library/Application Support/Lighthouse).
    /// `--demo`: the app shows made-up data only (README media). Its data lives in a throwaway folder, so nothing the
    /// user has (rules, activity, usage history, AI key) is read or changed.
    public static let isDemo = CommandLine.arguments.contains("--demo")

    public static var userDataDir: URL {
        if isDemo { return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Lighthouse Demo", isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let current = base.appendingPathComponent("Lighthouse", isDirectory: true)
        // Up to 1.6.6 the app was called Watchtower and so was this folder. The app moves it at start
        // (`migrateLegacyDataDir`); until then, or if the move failed, the old folder is used as it is.
        if !FileManager.default.fileExists(atPath: current.path) {
            let legacy = base.appendingPathComponent("Watchtower", isDirectory: true)
            if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        }
        return current
    }

    /// Renames ~/Library/Application Support/Watchtower to …/Lighthouse once (same volume: instant, nothing copied).
    public static func migrateLegacyDataDir() {
        if isDemo { return }
        let fm = FileManager.default
        guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let current = base.appendingPathComponent("Lighthouse", isDirectory: true)
        let legacy = base.appendingPathComponent("Watchtower", isDirectory: true)
        guard !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) else { return }
        try? fm.moveItem(at: legacy, to: current)
    }

    /// Unix socket where the app serves the MCP protocol for the stdio bridge.
    public static var agentSocketPath: String { userDataDir.appendingPathComponent("agent.sock").path }

    /// The DeepSeek API key file. AI features stay completely hidden until it contains a key.
    public static var deepSeekKeyFile: URL { userDataDir.appendingPathComponent("deepseek-api-key.txt") }
}

/// Process-name helpers that work for any pid (libproc).
public enum ProcKit {
    public static func path(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * 1024)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    public static func shortName(of pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// Returns the enclosing .app bundle path for an executable path, outermost bundle first
    /// (so helpers nested in Frameworks/Helpers resolve to the main app).
    public static func outermostAppBundle(of executablePath: String) -> String? {
        let comps = executablePath.split(separator: "/", omittingEmptySubsequences: false)
        var acc: [Substring] = []
        for c in comps {
            acc.append(c)
            if c.hasSuffix(".app") { return acc.joined(separator: "/") }
        }
        return nil
    }

    public static func innermostAppBundle(of executablePath: String) -> String? {
        var url = URL(fileURLWithPath: executablePath)
        while url.path != "/" {
            if url.pathExtension == "app" { return url.path }
            url.deleteLastPathComponent()
        }
        return nil
    }

    /// All pids currently on the system.
    public static func allPids() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let n = pids.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<Int32>.size))
        }
        guard n > 0 else { return [] }
        return Array(pids.prefix(Int(n))).filter { $0 >= 0 }
    }
}

/// Bytes/time formatting shared across targets.
public enum Fmt {
    public static func bytes(_ v: Double, decimals: Int = 1) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var x = max(0, v)
        var i = 0
        while x >= 1000 && i < units.count - 1 { x /= 1000; i += 1 }
        if i == 0 { return "\(Int(x)) B" }
        let d = x >= 100 ? 0 : decimals
        return String(format: "%.\(d)f %@", x, units[i])
    }
    public static func bytes(_ v: Int64) -> String { bytes(Double(v)) }
    public static func bytes(_ v: UInt64) -> String { bytes(Double(v)) }

    /// Memory in binary units, the way Activity Monitor and "About This Mac" count it (16 GB of RAM, not 17.2 GB).
    public static func memory(_ v: Double, decimals: Int = 1) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var x = max(0, v)
        var i = 0
        while x >= 1024 && i < units.count - 1 { x /= 1024; i += 1 }
        if i == 0 { return "\(Int(x)) B" }
        let d = x >= 100 ? 0 : decimals
        return String(format: "%.\(d)f %@", x, units[i])
    }
    public static func memory(_ v: Int64, decimals: Int = 1) -> String { memory(Double(v), decimals: decimals) }
    public static func memory(_ v: UInt64, decimals: Int = 1) -> String { memory(Double(v), decimals: decimals) }

    /// Large counts in words: "580 bin", "313.8 milyon".
    public static func count<T: BinaryInteger>(_ n: T) -> String {
        let v = Double(n)
        if v >= 1e9 { return String(format: "%.1f milyar", v / 1e9) }
        if v >= 1e6 { return String(format: "%.1f milyon", v / 1e6) }
        if v >= 1e4 { return String(format: "%.0f bin", v / 1e3) }
        return String(n)
    }

    /// Power from milliwatts: "0.03 W", "1.4 W", "12 W".
    public static func power(milliwatts mw: Double) -> String {
        let w = max(0, mw) / 1000
        if w >= 10 { return String(format: "%.0f W", w) }
        if w >= 1 { return String(format: "%.1f W", w) }
        if w >= 0.005 { return String(format: "%.2f W", w) }
        return "0 W"
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1 { return "0 B/s" }
        return bytes(bytesPerSecond) + "/s"
    }

    public static func bits(_ bytesPerSecond: Double) -> String {
        let b = bytesPerSecond * 8
        if b >= 1_000_000_000 { return String(format: "%.2f Gbit/s", b / 1e9) }
        if b >= 1_000_000 { return String(format: "%.1f Mbit/s", b / 1e6) }
        if b >= 1_000 { return String(format: "%.0f Kbit/s", b / 1e3) }
        return String(format: "%.0f bit/s", b)
    }

    public static func percent(_ v: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f%%", v)
    }

    public static func duration(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return String(localized: "\(s) s") }
        if s < 3600 { return String(localized: "\(s / 60) min \(s % 60) s") }
        if s < 86400 { return String(localized: "\(s / 3600) h \((s % 3600) / 60) min") }
        return String(localized: "\(s / 86400) d \((s % 86400) / 3600) h")
    }
}
