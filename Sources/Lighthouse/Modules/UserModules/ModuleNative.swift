import Foundation
import CryptoKit
import Darwin

/// The native part of a module: `native/*.swift` (entry `native/main.swift`) built on this Mac with the Command Line
/// Tools' swiftc into `.build/lighthouse-worker`, together with Lighthouse's worker SDK (`WorkerSDK.source`). The
/// program talks to the module's JavaScript over stdin/stdout (newline JSON) and is started and stopped with it.
enum ModuleBuilder {
    static let sdkVersion = 1
    static func binary(_ folder: URL) -> URL { folder.appendingPathComponent(".build/lighthouse-worker") }
    private static func stamp(_ folder: URL) -> URL { folder.appendingPathComponent(".build/sources.sha256") }

    /// swiftc through xcrun, only when the Command Line Tools (or Xcode) are installed: a bare `/usr/bin/swiftc` would
    /// open the system's "install the tools?" dialog.
    static var compilerAvailable: Bool {
        Shell.runFull("/usr/bin/xcode-select", ["-p"], timeout: 5).status == 0
    }

    static func sources(_ folder: URL) -> [URL] {
        let dir = folder.appendingPathComponent("native", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.path < $1.path }
    }

    static func hash(_ folder: URL) -> String {
        var h = SHA256()
        h.update(data: Data("sdk \(sdkVersion)\n\(WorkerSDK.source)".utf8))
        for f in sources(folder) {
            h.update(data: Data(f.lastPathComponent.utf8))
            h.update(data: (try? Data(contentsOf: f)) ?? Data())
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// True when the binary was built from exactly these sources.
    static func isCurrent(_ folder: URL) -> Bool {
        FileManager.default.isExecutableFile(atPath: binary(folder).path)
            && (try? String(contentsOf: stamp(folder), encoding: .utf8)) == hash(folder)
    }

    enum Outcome {
        case built(URL, seconds: Double)
        case upToDate(URL)
        /// A binary that came with the module, used because this Mac cannot build (no Command Line Tools).
        case prebuilt(URL)
        case failed(String, lines: [String])
    }

    /// Builds when the sources changed. Runs swiftc for up to 5 minutes: call it off the main thread.
    static func ensure(_ folder: URL) -> Outcome {
        let bin = binary(folder)
        if isCurrent(folder) { return .upToDate(bin) }
        guard compilerAvailable else {
            if FileManager.default.isExecutableFile(atPath: bin.path) { return .prebuilt(bin) }
            return .failed(String(localized: "Building the native part needs Apple's Command Line Tools. Install them (Terminal: xcode-select --install), then reload the module."), lines: [])
        }
        let src = sources(folder)
        guard src.contains(where: { $0.lastPathComponent == "main.swift" }) else { return .failed(String(localized: "native/main.swift is missing."), lines: []) }
        let build = folder.appendingPathComponent(".build", isDirectory: true)
        try? FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let sdk = build.appendingPathComponent("LighthouseWorkerSDK.swift")
        try? WorkerSDK.source.write(to: sdk, atomically: true, encoding: .utf8)
        let tmp = build.appendingPathComponent("lighthouse-worker.new")
        let t0 = Date()
        let r = Shell.runFull("/usr/bin/xcrun", ["swiftc", "-O", "-swift-version", "5", "-module-name", "ModuleWorker",
                                                 "-o", tmp.path, sdk.path] + src.map(\.path), timeout: 300)
        let roots = [folder.resolvingSymlinksInPath().path, "/private" + folder.standardizedFileURL.path, folder.standardizedFileURL.path].map { $0 + "/" }.sorted { $0.count > $1.count }
        let lines = (r.err + "\n" + r.out).split(separator: "\n").map { l in roots.reduce(String(l)) { $0.replacingOccurrences(of: $1, with: "") } }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard r.status == 0, FileManager.default.isExecutableFile(atPath: tmp.path) else {
            let first = lines.first { $0.contains("error:") } ?? lines.first ?? String(localized: "swiftc stopped (\(String(r.status))).")
            return .failed(String(localized: "The native part did not build: \(first)"), lines: lines)
        }
        try? FileManager.default.removeItem(at: bin)
        try? FileManager.default.moveItem(at: tmp, to: bin)
        try? hash(folder).write(to: stamp(folder), atomically: true, encoding: .utf8)
        return .built(bin, seconds: Date().timeIntervalSince(t0))
    }
}

/// The worker's process, owned by a `ModuleRuntime` (all calls on the runtime's queue).
final class ModuleWorkerProcess {
    private let url: URL
    private let dataDir: URL
    private let moduleID: String
    private let queue: DispatchQueue
    private var process: Process?
    private var stdin: FileHandle?
    private var outBuffer = Data()
    private var errBuffer = Data()
    private var nextID = 1
    /// Call id → callback (ok, payload JSON or message).
    private var pending: [Int: (Bool, String) -> Void] = [:]
    private var starts: [Date] = []
    private var stopping = false

    var onEvent: ((String, String) -> Void)?
    var onLog: ((String, String) -> Void)?
    var onGaveUp: ((String) -> Void)?
    var pid: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }

    init(url: URL, dataDir: URL, moduleID: String, queue: DispatchQueue) {
        self.url = url
        self.dataDir = dataDir
        self.moduleID = moduleID
        self.queue = queue
    }

    func start() {
        guard !stopping else { return }
        starts = starts.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        guard starts.count <= 3 else {
            onGaveUp?(String(localized: "The native part stopped 3 times within a minute; it is not started again until the module reloads."))
            return
        }
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = url
        p.currentDirectoryURL = dataDir
        let env = ProcessInfo.processInfo.environment
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
                         "LANG": env["LANG"] ?? "en_US.UTF-8", "LIGHTHOUSE_MODULE_ID": moduleID, "LIGHTHOUSE_DATA": dataDir.path]
        let i = Pipe(), o = Pipe(), e = Pipe()
        p.standardInput = i
        p.standardOutput = o
        p.standardError = e
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.received(d, err: false) }
        }
        e.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.received(d, err: true) }
        }
        p.terminationHandler = { [weak self] proc in
            o.fileHandleForReading.readabilityHandler = nil
            e.fileHandleForReading.readabilityHandler = nil
            let code = proc.terminationStatus, reason = proc.terminationReason
            self?.queue.async { self?.ended(code: code, signal: reason == .uncaughtSignal) }
        }
        do {
            try p.run()
            process = p
            stdin = i.fileHandleForWriting
        } catch {
            onLog?("error", String(localized: "The native part could not start: \(error.localizedDescription)"))
        }
    }

    func stop() {
        stopping = true
        failPending(String(localized: "The module stopped."))
        try? stdin?.close()
        stdin = nil
        guard let p = process, p.isRunning else { return }
        let pid = p.processIdentifier
        queue.asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(pid, SIGTERM) } }
        queue.asyncAfter(deadline: .now() + 3) { if p.isRunning { kill(pid, SIGKILL) } }
    }

    func call(_ method: String, paramsJSON: String, done: @escaping (Bool, String) -> Void) {
        guard let stdin, process?.isRunning == true else { done(false, String(localized: "The native part is not running.")); return }
        let id = nextID
        nextID += 1
        let params = JSONValue.parse(paramsJSON) ?? .object([:])
        let msg: JSONValue = ["id": .number(Double(id)), "method": .string(method), "params": params]
        guard var d = try? JSONEncoder().encode(msg) else { done(false, "encode"); return }
        d.append(0x0a)
        pending[id] = done
        queue.asyncAfter(deadline: .now() + 30) { [weak self] in
            if let cb = self?.pending.removeValue(forKey: id) { cb(false, String(localized: "The native part did not answer \(method) within 30 seconds.")) }
        }
        do { try stdin.write(contentsOf: d) } catch { pending[id] = nil; done(false, error.localizedDescription) }
    }

    private func received(_ d: Data, err: Bool) {
        guard !d.isEmpty else { return }
        if err { errBuffer.append(d) } else { outBuffer.append(d) }
        var buf = err ? errBuffer : outBuffer
        while let nl = buf.firstIndex(of: 0x0a) {
            let line = buf[buf.startIndex..<nl]
            buf = Data(buf[(nl + 1)...])
            if err {
                if let s = String(data: line, encoding: .utf8), !s.isEmpty { onLog?("log", s) }
            } else {
                handle(Data(line))
            }
        }
        if buf.count > 4_000_000 { buf.removeAll(); onLog?("warn", "A line from the native part was longer than 4 MB and was dropped.") }
        if err { errBuffer = buf } else { outBuffer = buf }
    }

    private func handle(_ line: Data) {
        guard let msg = JSONValue.parse(line) else { return }
        if let id = msg["id"]?.intValue, let cb = pending.removeValue(forKey: id) {
            if let e = msg["error"], !e.isNull { cb(false, e.stringValue ?? e.compactString()) }
            else { cb(true, (msg["result"] ?? .null).compactString()) }
        } else if let ev = msg["event"]?.stringValue {
            onEvent?(ev, (msg["data"] ?? .null).compactString())
        } else if let text = msg["log"]?.stringValue {
            onLog?(msg["level"]?.stringValue ?? "info", text)
        }
    }

    private func ended(code: Int32, signal: Bool) {
        process = nil
        stdin = nil
        failPending(String(localized: "The native part ended."))
        guard !stopping else { return }
        onLog?("error", signal ? String(localized: "The native part crashed (signal \(String(code))); starting it again.")
                               : String(localized: "The native part exited (code \(String(code))); starting it again."))
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }

    private func failPending(_ why: String) {
        let p = pending
        pending.removeAll()
        for cb in p.values { cb(false, why) }
    }

    /// CPU time (ns) and memory footprint (bytes) of the running worker.
    func usage() -> (cpu: UInt64, memory: UInt64)? {
        guard let pid else { return nil }
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return nil }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ticks = info.ri_user_time + info.ri_system_time
        return (ticks * UInt64(tb.numer) / UInt64(max(1, tb.denom)), info.ri_phys_footprint)
    }
}

/// Compiled together with every module's `native/*.swift`. The module calls `Lighthouse.handle`, `emit`, `log` and
/// finally `Lighthouse.run()` at the end of main.swift.
enum WorkerSDK {
    static let source = #"""
// Lighthouse worker SDK 1. Lighthouse compiles this file together with native/*.swift; do not copy it into the module.
import Foundation

public enum Lighthouse {
    public typealias Params = [String: Any]

    /// The protocol's own copy of stdout; stdout itself is pointed at stderr, so print() lands in the module's Console.
    private static let out: FileHandle = {
        let fd = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        setvbuf(stdout, nil, _IOLBF, 0)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }()
    private static let lock = NSLock()
    private static var handlers: [String: (Params) async throws -> Any?] = [:]

    /// The module's private data folder (also the current directory).
    public static var dataFolder: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LIGHTHOUSE_DATA"] ?? FileManager.default.currentDirectoryPath) }

    /// Answers `lh.worker.call(method, params)` from the module's JavaScript. Return JSON-like values
    /// (String, numbers, Bool, arrays, dictionaries, nil) or throw.
    public static func handle(_ method: String, _ fn: @escaping (Params) async throws -> Any?) {
        _ = out
        lock.lock(); handlers[method] = fn; lock.unlock()
    }

    /// Sends an event to `lh.worker.on(event, fn)` in the JavaScript.
    public static func emit(_ event: String, _ data: Any? = nil) { send(["event": event, "data": plain(data)]) }

    /// A line in the module's Console. print() works too.
    public static func log(_ text: String, level: String = "info") { send(["log": text, "level": level]) }

    /// Starts answering calls. Call it last in main.swift; it never returns (the process ends when the module stops).
    public static func run() -> Never {
        _ = out
        Thread.detachNewThread {
            while let line = readLine() {
                guard let d = line.data(using: .utf8),
                      let msg = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let id = msg["id"] else { continue }
                let method = msg["method"] as? String ?? ""
                let params = msg["params"] as? Params ?? [:]
                lock.lock(); let h = handlers[method]; lock.unlock()
                Task {
                    guard let h else { send(["id": id, "error": "No Lighthouse.handle(\"\(method)\") in the native part"]); return }
                    do { send(["id": id, "result": plain(try await h(params))]) }
                    catch { send(["id": id, "error": String(describing: error)]) }
                }
            }
            exit(0)   // Lighthouse closed the connection: the module stopped.
        }
        // The main run loop (not dispatchMain) so Timer, notifications and other run-loop sources work; it also
        // serves the main dispatch queue.
        RunLoop.main.add(Port(), forMode: .default)
        while true { RunLoop.main.run() }
    }

    private static func send(_ obj: [String: Any]) {
        _ = out
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]) else {
            if obj["log"] == nil { log("A value could not be sent as JSON", level: "error") }
            return
        }
        lock.lock()
        out.write(d + Data([0x0a]))
        lock.unlock()
    }

    /// Makes any value JSON-safe (nil → null, dates → ISO text, URLs → paths, other values → their description).
    private static func plain(_ v: Any?) -> Any {
        guard let v else { return NSNull() }
        switch v {
        case let s as String: return s
        case let b as Bool: return b
        case let i as Int: return i
        case let d as Double: return d.isFinite ? d : NSNull()
        case let f as Float: return Double(f).isFinite ? Double(f) : NSNull()
        case let n as NSNumber: return n
        case let a as [Any?]: return a.map(plain)
        case let a as [Any]: return a.map { plain($0) }
        case let o as [String: Any?]: return o.mapValues(plain)
        case let o as [String: Any]: return o.mapValues { plain($0) }
        case let d as Date: return ISO8601DateFormatter().string(from: d)
        case let u as URL: return u.isFileURL ? u.path : u.absoluteString
        case is NSNull: return NSNull()
        default:
            let m = Mirror(reflecting: v)
            if m.displayStyle == .optional { return m.children.first.map { plain($0.value) } ?? NSNull() }
            return String(describing: v)
        }
    }
}
"""#
}
