import AppKit
import Foundation
import WatchtowerKit

/// Stable description of who a process is: executable, owning app bundle, grouping key and role.
struct ProcIdentity: Sendable, Hashable {
    let pid: Int32
    let path: String?
    let execName: String
    let displayName: String
    let appBundlePath: String?
    let appName: String?
    let bundleID: String?
    /// Key used to group processes into "apps" (helpers + XPC services fold into their app).
    let groupKey: String
    let groupName: String
    let groupPath: String?
    let isAppleSystem: Bool
    /// For Chromium/Electron helpers: renderer, GPU, network service, audio...
    let role: String?
    let args: [String]
}

/// Processes Watchtower starts itself (scutil, ps, system_profiler…). Their traffic and CPU belong to Watchtower,
/// so they are never reported as separate or "new" apps — even after they have exited and can no longer be inspected.
enum OwnChildren {
    private static let lock = NSLock()
    private static var started: [Int32: Date] = [:]

    static func add(_ pid: Int32) {
        guard pid > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        started[pid] = Date()
        if started.count > 512 {
            let cutoff = Date().addingTimeInterval(-600)
            started = started.filter { $0.value > cutoff }
        }
    }

    /// Only recent entries count: pids are eventually reused by unrelated processes.
    static func contains(_ pid: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let t = started[pid] else { return false }
        return Date().timeIntervalSince(t) < 600
    }
}

/// Thread-safe pid -> identity cache shared by the process and network monitors.
final class IdentityCache: @unchecked Sendable {
    static let shared = IdentityCache()

    private let lock = NSLock()
    private var cache: [Int32: (start: TimeInterval, id: ProcIdentity)] = [:]
    private var bundleInfo: [String: (name: String, id: String?)] = [:]

    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    private let responsibleFn: RespFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: RespFn.self)
    }()

    func responsiblePid(_ pid: Int32) -> Int32? {
        guard let fn = responsibleFn else { return nil }
        let r = fn(pid)
        return r > 0 ? r : nil
    }

    /// Demo mode (`--demo`): made-up processes; real ones are never looked up.
    nonisolated(unsafe) var demo: [Int32: ProcIdentity] = [:]

    func identity(pid: Int32, startTime: Date? = nil, comm: String? = nil) -> ProcIdentity {
        if WT.isDemo {
            return demo[pid] ?? ProcIdentity(pid: pid, path: nil, execName: "process", displayName: "process", appBundlePath: nil, appName: nil,
                                             bundleID: nil, groupKey: "demo-\(pid)", groupName: "process", groupPath: nil, isAppleSystem: true, role: nil, args: [])
        }
        let st = startTime?.timeIntervalSince1970 ?? 0
        lock.lock()
        if let c = cache[pid], startTime == nil || abs(c.start - st) < 1 {
            lock.unlock()
            return c.id
        }
        lock.unlock()
        let id = resolve(pid: pid, comm: comm)
        lock.lock()
        cache[pid] = (st, id)
        lock.unlock()
        return id
    }

    /// Drops cache entries for processes that no longer exist.
    func retain(pids: Set<Int32>) {
        lock.lock()
        cache = cache.filter { pids.contains($0.key) }
        lock.unlock()
    }

    func appInfo(bundlePath: String) -> (name: String, id: String?) {
        lock.lock()
        if let b = bundleInfo[bundlePath] { lock.unlock(); return b }
        lock.unlock()
        var name = (bundlePath as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        var bid: String?
        if let b = Bundle(path: bundlePath) {
            bid = b.bundleIdentifier
            if let n = (b.localizedInfoDictionary?["CFBundleDisplayName"] ?? b.infoDictionary?["CFBundleDisplayName"] ?? b.infoDictionary?["CFBundleName"]) as? String, !n.isEmpty {
                name = n
            }
        }
        let fmName = FileManager.default.displayName(atPath: bundlePath)
        if !fmName.isEmpty { name = fmName.replacingOccurrences(of: ".app", with: "") }
        lock.lock()
        bundleInfo[bundlePath] = (name, bid)
        lock.unlock()
        return (name, bid)
    }

    private func resolve(pid: Int32, comm: String?) -> ProcIdentity {
        let path = ProcKit.path(of: pid)
        let execName = path.map { ($0 as NSString).lastPathComponent } ?? ProcKit.shortName(of: pid) ?? comm ?? "pid \(pid)"
        let outer = path.flatMap { ProcKit.outermostAppBundle(of: $0) }
        let inner = path.flatMap { ProcKit.innermostAppBundle(of: $0) }
        var appName: String?
        var bundleID: String?
        if let outer {
            let info = appInfo(bundlePath: outer)
            appName = info.name
            bundleID = info.id
        }
        // /usr/local is where Homebrew and installers put their own tools (node, python...): not part of macOS.
        let isApple = path.map { p in
            (p.hasPrefix("/System/") || p.hasPrefix("/usr/") || p.hasPrefix("/sbin/") || p.hasPrefix("/bin/") || p.hasPrefix("/Library/Apple/"))
                && !p.hasPrefix("/usr/local/")
        } ?? (pid == 0)
        let args = ProcArgs.read(pid: pid) ?? []
        let role = Self.role(execName: execName, args: args)

        // Display name: main executable of an app shows the app name.
        var display = execName
        if let inner, let path, path.hasPrefix(inner + "/Contents/MacOS/") {
            let innerInfo = appInfo(bundlePath: inner)
            if inner == outer { display = innerInfo.name } else { display = execName }
        }
        if pid == 0 { display = "kernel_task" }

        // Grouping
        var groupKey: String
        var groupName: String
        var groupPath: String?
        if OwnChildren.contains(pid) {
            groupKey = Bundle.main.bundlePath
            groupName = "Watchtower"
            groupPath = Bundle.main.bundlePath
            bundleID = bundleID ?? Bundle.main.bundleIdentifier
        } else if let outer {
            groupKey = outer
            groupName = appName ?? execName
            groupPath = outer
        } else if let rp = responsiblePid(pid), rp != pid, let rpath = ProcKit.path(of: rp), let rApp = ProcKit.outermostAppBundle(of: rpath) {
            groupKey = rApp
            groupName = appInfo(bundlePath: rApp).name
            groupPath = rApp
            bundleID = bundleID ?? appInfo(bundlePath: rApp).id
        } else {
            // A process that exited before it could be inspected is grouped by name, so the same short-lived tool
            // is one app across runs instead of a new "app" for every pid.
            groupKey = path ?? "proc:\(execName)"
            groupName = KnownProcesses.friendlyName(execName) ?? execName
            groupPath = path
        }
        if pid == 0 { groupKey = "kernel_task"; groupName = String(localized: "kernel_task (kernel)"); groupPath = nil }

        return ProcIdentity(pid: pid, path: path, execName: execName, displayName: display, appBundlePath: outer,
                            appName: appName, bundleID: bundleID, groupKey: groupKey, groupName: groupName,
                            groupPath: groupPath, isAppleSystem: isApple, role: role, args: args)
    }

    /// Chromium / Electron helper roles ("--type=renderer", "--utility-sub-type=network.mojom.NetworkService").
    static func role(execName: String, args: [String]) -> String? {
        var type: String?
        var sub: String?
        for a in args {
            if a.hasPrefix("--type=") { type = String(a.dropFirst(7)) }
            if a.hasPrefix("--utility-sub-type=") { sub = String(a.dropFirst(19)) }
        }
        if let sub {
            let s = sub.lowercased()
            if s.contains("network") { return String(localized: "Network service") }
            if s.contains("audio") { return String(localized: "Audio service") }
            if s.contains("video_capture") || s.contains("videocapture") { return String(localized: "Camera service") }
            if s.contains("storage") { return String(localized: "Storage service") }
            if s.contains("unzip") || s.contains("patch") { return String(localized: "Update helper") }
            if s.contains("printing") { return String(localized: "Printing") }
            if s.contains("data_decoder") { return String(localized: "Data decoder") }
            return String(localized: "Helper service")
        }
        if let type {
            switch type {
            case "renderer": return String(localized: "Interface / tab (renderer)")
            case "gpu-process": return String(localized: "Graphics (GPU process)")
            case "utility": return String(localized: "Helper service")
            case "zygote": return String(localized: "Launcher")
            case "crashpad-handler": return String(localized: "Crash reporter")
            case "plugin", "ppapi": return String(localized: "Plug-in")
            default: return type
            }
        }
        let l = execName.lowercased()
        if l.contains("(renderer)") { return String(localized: "Interface / tab (renderer)") }
        if l.contains("(gpu)") { return String(localized: "Graphics (GPU process)") }
        if l.contains("(plugin)") { return String(localized: "Plug-in") }
        if l.contains("webcontent") { return String(localized: "Web page content") }
        if l.contains("networking") { return String(localized: "Network service") }
        if l.contains("crashpad") { return String(localized: "Crash reporter") }
        return nil
    }
}

/// Reads a process' argument vector via sysctl(KERN_PROCARGS2). Works for same-user processes.
enum ProcArgs {
    static func read(pid: Int32) -> [String]? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        // skip exec path
        while i < size && buf[i] != 0 { i += 1 }
        while i < size && buf[i] == 0 { i += 1 }
        var args: [String] = []
        var start = i
        while i < size && args.count < Int(argc) {
            if buf[i] == 0 {
                args.append(String(decoding: buf[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        return args
    }
}

/// Main-thread icon cache.
@MainActor
final class IconCache {
    static let shared = IconCache()
    private var icons: [String: NSImage] = [:]
    private let generic: NSImage = NSWorkspace.shared.icon(for: .unixExecutable)

    func icon(forPath path: String?) -> NSImage {
        guard let path, !path.isEmpty else { return generic }
        if let i = icons[path] { return i }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 64, height: 64)
        icons[path] = img
        return img
    }
}

/// Background, cached code-signature lookups per executable path.
final class SignatureCache: @unchecked Sendable {
    static let shared = SignatureCache()
    private let lock = NSLock()
    private var cache: [String: SigningInfo] = [:]
    private var inFlight: Set<String> = []
    private let queue = DispatchQueue(label: "wt.signatures", qos: .utility, attributes: .concurrent)

    func cached(_ path: String) -> SigningInfo? {
        lock.lock(); defer { lock.unlock() }
        return cache[path]
    }

    /// Returns cached info or schedules a lookup (result delivered via `completion` on the main queue).
    func lookup(_ path: String, completion: (@Sendable (SigningInfo) -> Void)? = nil) -> SigningInfo? {
        lock.lock()
        if let c = cache[path] { lock.unlock(); return c }
        if inFlight.contains(path) { lock.unlock(); return nil }
        inFlight.insert(path)
        lock.unlock()
        queue.async { [weak self] in
            let info = CodeSign.info(path: path)
            guard let self else { return }
            self.lock.lock()
            self.cache[path] = info
            self.inFlight.remove(path)
            self.lock.unlock()
            if let completion { DispatchQueue.main.async { completion(info) } }
        }
        return nil
    }

    func lookupSync(_ path: String) -> SigningInfo {
        if let c = cached(path) { return c }
        let info = CodeSign.info(path: path)
        lock.lock(); cache[path] = info; lock.unlock()
        return info
    }
}
