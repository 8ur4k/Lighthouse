import Foundation
import CoreServices

/// File-level FSEvents over the install places during a recording. Needs no root and loses nothing, but says nothing
/// about the process: the helper's fs_usage stream names it when it saw the same path (see `InstallDetective`).
/// fs_usage alone missed most writes: a write goes through a file descriptor (no path on the line) and the
/// path-bearing disk writes come from kernel_task.
final class InstallFSEvents {
    private var stream: FSEventStreamRef?
    private let handler: ([FSActivityEvent]) -> Void
    private let roots: [String]
    private let queue: DispatchQueue
    private let latency: CFTimeInterval

    static var watchedRoots: [String] {
        let h = InstallPaths.home
        return ["/Applications", h + "/Applications", "/Library", h + "/Library", "/usr/local", "/opt", "/private/etc", "/Users/Shared",
                h + "/.local"].filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// `handler` runs on `queue` (the main queue by default).
    init(roots: [String] = InstallFSEvents.watchedRoots, queue: DispatchQueue = .main, latency: CFTimeInterval = 0.3,
         handler: @escaping ([FSActivityEvent]) -> Void) {
        self.handler = handler
        self.roots = roots
        self.queue = queue
        self.latency = latency
    }

    func start() {
        guard stream == nil else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, pathsPtr, flagsPtr, _ in
            guard let info else { return }
            let me = Unmanaged<InstallFSEvents>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(pathsPtr, to: NSArray.self) as? [String] else { return }
            let now = Date()
            var out: [FSActivityEvent] = []
            for i in 0..<min(count, paths.count) {
                if let op = InstallFSEvents.op(for: flagsPtr[i], path: paths[i]) {
                    out.append(FSActivityEvent(time: now, pid: 0, process: "", op: op, path: paths[i], bytes: 0))
                }
            }
            if !out.isEmpty { SelfMeter.measure("installs") { me.handler(out) } }
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                           | kFSEventStreamCreateFlagWatchRoot)
        guard !roots.isEmpty, let s = FSEventStreamCreate(nil, callback, &ctx, roots as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }

    /// FSEvents coalesces flags; the state on disk now decides between "created" and "removed".
    static func op(for flags: FSEventStreamEventFlags, path: String) -> String? {
        func has(_ f: Int) -> Bool { flags & UInt32(f) != 0 }
        let isDir = has(kFSEventStreamEventFlagItemIsDir)
        let exists = InstallPaths.exists(path)
        if has(kFSEventStreamEventFlagItemRemoved) && !exists { return isDir ? "rmdir" : "unlink" }
        if has(kFSEventStreamEventFlagItemRenamed) { return exists ? (isDir ? "mkdir" : "rename") : "unlink" }
        if has(kFSEventStreamEventFlagItemCreated) && exists { return isDir ? "mkdir" : "creat" }
        if has(kFSEventStreamEventFlagItemModified) && exists { return "write" }
        if has(kFSEventStreamEventFlagItemChangeOwner) || has(kFSEventStreamEventFlagItemInodeMetaMod) { return exists ? "chmod" : nil }
        if has(kFSEventStreamEventFlagItemXattrMod) { return exists ? "setxattr" : nil }
        return nil
    }
}
