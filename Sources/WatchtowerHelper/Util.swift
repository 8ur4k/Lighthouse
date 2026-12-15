import Foundation
import Darwin
import WatchtowerKit

/// Append-only log at /Library/Logs/Watchtower/helper.log (rotated at 4 MB).
enum Log {
    private static let queue = DispatchQueue(label: "wt.helper.log")
    private static var handle: FileHandle?
    private static let interactive = isatty(2) != 0

    static func write(_ msg: String) {
        let now = Date()
        queue.async {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
            f.locale = Locale(identifier: "en_US_POSIX")
            let line = "\(f.string(from: now)) \(msg)\n"
            if interactive { FileHandle.standardError.write(Data(line.utf8)) }
            guard getuid() == 0 else { return }
            let path = WT.helperLogPath
            if handle == nil {
                try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue > 4_000_000 {
                    try? FileManager.default.removeItem(atPath: path + ".1")
                    try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
                }
                if !FileManager.default.fileExists(atPath: path) {
                    FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o644])
                }
                handle = FileHandle(forWritingAtPath: path)
                handle?.seekToEndOfFile()
            }
            handle?.write(Data(line.utf8))
        }
    }

    static func flush() { queue.sync {} }

    static func tail(lines: Int) -> String {
        flush()
        guard let text = try? String(contentsOfFile: WT.helperLogPath, encoding: .utf8) else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }
}

struct HelperFailure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

struct RunResult {
    var status: Int32
    var out: String
    var err: String
}

/// Runs a command synchronously with a timeout. Never uses a shell.
@discardableResult
func run(_ path: String, _ args: [String], input: String? = nil, timeout: Double = 30) -> RunResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    var inPipe: Pipe?
    if input != nil { inPipe = Pipe(); p.standardInput = inPipe } else { p.standardInput = FileHandle.nullDevice }
    var outData = Data(), errData = Data()
    let lock = NSLock()
    out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); outData.append(d); lock.unlock() }
    err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); errData.append(d); lock.unlock() }
    do { try p.run() } catch { return RunResult(status: -1, out: "", err: error.localizedDescription) }
    if let input, let inPipe {
        inPipe.fileHandleForWriting.write(Data(input.utf8))
        try? inPipe.fileHandleForWriting.close()
    }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(10_000) }
    if p.isRunning {
        p.terminate()
        usleep(300_000)
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }
    p.waitUntilExit()
    out.fileHandleForReading.readabilityHandler = nil
    err.fileHandleForReading.readabilityHandler = nil
    let restOut = out.fileHandleForReading.readDataToEndOfFile()
    let restErr = err.fileHandleForReading.readDataToEndOfFile()
    lock.lock()
    outData.append(restOut)
    errData.append(restErr)
    let result = RunResult(status: p.terminationStatus, out: String(decoding: outData, as: UTF8.self), err: String(decoding: errData, as: UTF8.self))
    lock.unlock()
    return result
}

enum Paths {
    /// Locations the helper refuses to delete or modify, whatever the client asks.
    static let protectedPrefixes = ["/System", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/libexec", "/usr/share", "/bin", "/sbin",
                                    "/private/var/db", "/private/etc", "/etc", "/dev", "/Library/Apple", "/private/var/vm",
                                    "/Library/PrivilegedHelperTools/io.watchtower.helper", "/Library/LaunchDaemons/io.watchtower.helper.plist",
                                    "/Library/Application Support/Watchtower Helper"]
    static let protectedExact: Set<String> = ["/", "/Users", "/Applications", "/Library", "/private", "/private/var", "/usr", "/Volumes", "/opt",
                                              "/cores", "/Library/LaunchDaemons", "/Library/LaunchAgents", "/Library/Application Support",
                                              "/Library/Preferences", "/Library/Extensions", "/Library/Frameworks", "/Users/Shared"]

    /// Absolute, `..`-free form; the Data-volume firmlink prefix is removed.
    static func normalize(_ p: String) -> String? {
        guard p.hasPrefix("/") else { return nil }
        let comps = p.split(separator: "/", omittingEmptySubsequences: true)
        if comps.contains("..") || comps.contains(".") { return nil }
        var s = "/" + comps.joined(separator: "/")
        if s == "/System/Volumes/Data" { return "/" }
        if s.hasPrefix("/System/Volumes/Data/") { s = String(s.dropFirst("/System/Volumes/Data".count)) }
        return s
    }

    static func isProtected(_ raw: String) -> Bool {
        guard let p = normalize(raw) else { return true }
        if protectedExact.contains(p) { return true }
        let comps = p.split(separator: "/")
        if comps.first == "Users" && comps.count <= 2 { return true }          // a home folder itself
        if comps.first == "Volumes" && comps.count <= 2 { return true }        // a volume root
        return protectedPrefixes.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
}

/// Which paths the root helper will delete. The app only sends items it could not remove itself, which are app
/// leftovers in system folders. Everything else is refused, even when the request is properly authenticated:
///   • only known leftover locations (caches, logs, Application Support, launch items, plug-ins, apps…),
///   • never macOS components or the protected system folders,
///   • symbolic links in the parent folders are resolved first, and every folder on the way must belong to root and be
///     impossible for other users to swap, so a link planted by another process cannot redirect the deletion.
enum DeletionCheck {
    static let allowedRoots = [
        "/Library/Caches/", "/Library/Logs/", "/Library/Application Support/", "/Library/Preferences/",
        "/Library/LaunchAgents/", "/Library/LaunchDaemons/", "/Library/PrivilegedHelperTools/",
        "/Library/Internet Plug-Ins/", "/Library/Audio/Plug-Ins/", "/Library/Input Methods/", "/Library/Screen Savers/",
        "/Library/Spotlight/", "/Library/QuickLook/", "/Library/Extensions/", "/Library/Frameworks/", "/Library/Fonts/",
        "/Library/Receipts/", "/Library/ColorPickers/", "/Library/PreferencePanes/", "/Library/Services/",
        "/Library/Widgets/", "/Library/Components/", "/Library/Address Book Plug-Ins/", "/Library/Contextual Menu Items/",
        "/Applications/", "/Users/Shared/", "/private/var/log/", "/private/var/tmp/", "/private/tmp/", "/usr/local/", "/opt/",
    ]
    static let deniedPrefixes = [
        "/Library/Application Support/Apple", "/Library/Application Support/com.apple.", "/Library/Preferences/com.apple.",
        "/Library/Preferences/SystemConfiguration", "/Library/LaunchDaemons/com.apple.", "/Library/LaunchAgents/com.apple.",
        "/Library/Application Support/Watchtower Helper", "/Library/PrivilegedHelperTools/io.watchtower.",
        "/Library/LaunchDaemons/io.watchtower.",
    ]

    /// The path to delete (parent folders resolved) or the reason it is refused.
    static func resolve(_ raw: String) -> (path: String?, reason: String?) {
        guard let p = Paths.normalize(raw), p != "/" else { return (nil, "Invalid path") }
        let name = (p as NSString).lastPathComponent
        let parent = (p as NSString).deletingLastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return (nil, "Invalid path") }
        guard let rp = realpath(parent, nil) else { return (nil, "Folder not found") }
        let realParent = Paths.normalize(String(cString: rp)) ?? String(cString: rp)
        free(rp)
        let target = (realParent == "/" ? "" : realParent) + "/" + name
        if Paths.isProtected(target) { return (nil, "Protected system location; not deleted") }
        guard allowedRoots.contains(where: { target.hasPrefix($0) && target.count > $0.count }) else {
            return (nil, "This location is not one that may be deleted with administrator rights; not deleted")
        }
        if deniedPrefixes.contains(where: { target.hasPrefix($0) }) { return (nil, "A macOS or Watchtower component; not deleted") }
        if let why = unsafeFolder(on: realParent) { return (nil, why) }
        return (target, nil)
    }

    /// Every folder that is walked through must be owned by root; all but the last must also be unwritable by other
    /// users (or sticky, so they cannot rename root's entries).
    static func unsafeFolder(on dir: String) -> String? {
        var chain = ["/"]
        var path = ""
        for c in dir.split(separator: "/") { path += "/" + c; chain.append(path) }
        for (i, d) in chain.enumerated() {
            var st = stat()
            guard lstat(d, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return "Folder not found" }
            guard st.st_uid == 0 else { return "A protected item inside a user folder; not deleted for safety" }
            let walkedThrough = i < chain.count - 1
            if walkedThrough, (st.st_mode & 0o022) != 0, (st.st_mode & S_ISVTX) == 0 {
                return "The folder permissions are not safe; not deleted"
            }
        }
        return nil
    }
}

/// System processes the helper never stops, pauses or slows down (the login session, security and core daemons).
enum CriticalProcesses {
    static let names: Set<String> = [
        "launchd", "kernel_task", "loginwindow", "WindowServer", "securityd", "trustd", "opendirectoryd", "syspolicyd",
        "endpointsecurityd", "logd", "configd", "notifyd", "kernelmanagerd", "watchdogd", "tccd", "diskarbitrationd",
        "coreservicesd", "launchservicesd", "UserEventAgent", "authd", "powerd", "fseventsd",
    ]

    static func contains(path: String) -> Bool {
        let system = path.hasPrefix("/System/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/")
            || (path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/"))
        return system && names.contains((path as NSString).lastPathComponent)
    }
}

/// A plausible DNS hostname (letters required, so bare IP addresses are rejected).
/// A plain IPv4 / IPv6 address (no ports, masks or names).
func validIPLiteral(_ s: String) -> Bool {
    var v4 = in_addr(), v6 = in6_addr()
    return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
}

func validHostname(_ s: String) -> Bool {
    guard (3...253).contains(s.utf8.count), s.contains("."), !s.hasPrefix("."), !s.hasSuffix("."), !s.hasPrefix("-") else { return false }
    var hasLetter = false
    for c in s.utf8 {
        switch c {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"): hasLetter = true
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"): break
        default: return false
        }
    }
    return hasLetter
}

/// Owner of the console (the logged-in user), used when no --uid was given.
func consoleUID() -> uid_t {
    var st = stat()
    return stat("/dev/console", &st) == 0 ? st.st_uid : 0
}

func ensureDir(_ path: String, mode: mode_t) {
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    chmod(path, mode)
    if getuid() == 0 { chown(path, 0, 0) }
}

func errnoMessage() -> String { String(cString: strerror(errno)) }

func flushDNSCache() {
    run("/usr/bin/dscacheutil", ["-flushcache"], timeout: 10)
    run("/usr/bin/killall", ["-HUP", "mDNSResponder"], timeout: 10)
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
