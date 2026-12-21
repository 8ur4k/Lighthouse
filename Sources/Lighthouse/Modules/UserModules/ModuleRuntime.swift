import Foundation
import JavaScriptCore
import LighthouseKit

/// One node of a module's screen: what its `render()` returned, drawn with native controls (`ModuleNodeView`).
struct ModuleNode: Identifiable, Equatable {
    let id: String
    let type: String
    let props: [String: JSONValue]
    let children: [ModuleNode]

    init?(_ v: JSONValue, path: String = "0") {
        guard case .object(let o) = v, let t = o["type"]?.stringValue else { return nil }
        id = path
        type = t
        var p = o
        p["children"] = nil
        props = p
        if case .array(let kids)? = o["children"] {
            children = kids.enumerated().compactMap { ModuleNode($0.element, path: path + "." + String($0.offset)) }
        } else {
            children = []
        }
    }

    func string(_ k: String) -> String? { props[k]?.stringValue }
    func number(_ k: String) -> Double? { props[k]?.doubleValue }
    func bool(_ k: String) -> Bool? { props[k]?.boolValue }
}

struct ModuleLogLine: Identifiable, Equatable {
    let id = UUID()
    let time = Date()
    let level: String
    let text: String
}

/// Figures the host gives modules, refreshed on the main thread once a second while a module that may read them runs.
final class ModuleHostData: @unchecked Sendable {
    static let shared = ModuleHostData()
    private let lock = NSLock()
    private var _system = "{}"
    private var _processes = "[]"
    var system: String { lock.lock(); defer { lock.unlock() }; return _system }
    var processes: String { lock.lock(); defer { lock.unlock() }; return _processes }
    func set(system: String, processes: String?) {
        lock.lock()
        _system = system
        if let processes { _processes = processes }
        lock.unlock()
    }
}

/// A running script module: its own JavaScript machine on its own queue, so a slow or broken module never blocks the
/// window or another module. Every way out (screen, timers, storage, notifications, internet) goes through here and is
/// checked against the module's permissions. A call that runs longer than 2 s is stopped.
final class ModuleRuntime: @unchecked Sendable {
    enum Status: Equatable { case building, starting, running, failed(String), stopped }

    let manifest: ModuleManifest
    let folder: URL
    let dataDir: URL
    /// Called on the main thread.
    var onRender: ((ModuleNode?, ModuleNode?) -> Void)?
    var onLog: ((ModuleLogLine) -> Void)?
    var onStatus: ((Status) -> Void)?
    var onNotify: ((String, String) -> Void)?
    var onCounters: ((ModuleCounters) -> Void)?

    private let queue: DispatchQueue
    private var vm: JSVirtualMachine?
    private var ctx: JSContext?
    private var timers: [String: DispatchSourceTimer] = [:]
    private var renderPending = false
    private var stopped = false
    private var storage: [String: String] = [:]
    private var storageDirty = false
    private var lastNotify = Date.distantPast
    private var counters = ModuleCounters()
    private var session: URLSession?
    private let meterKey: String
    private let workerURL: URL?
    private var worker: ModuleWorkerProcess?
    private var usageTimer: DispatchSourceTimer?

    static let callLimit: Double = 2
    static let storageLimit = 5 * 1024 * 1024

    init(manifest: ModuleManifest, folder: URL, dataDir: URL, workerURL: URL? = nil) {
        self.workerURL = workerURL
        self.manifest = manifest
        self.folder = folder
        self.dataDir = dataDir
        queue = DispatchQueue(label: "lighthouse.module.\(manifest.id)", qos: .utility)
        meterKey = "module.\(manifest.id)"
    }

    // MARK: Life

    func start() {
        queue.async { self.boot() }
    }

    func stop() {
        queue.async {
            guard !self.stopped else { return }
            self.call("__lh.stop", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("stop", withArguments: []) }
            self.stopped = true
            for t in self.timers.values { t.cancel() }
            self.timers.removeAll()
            self.worker?.stop()
            self.usageTimer?.cancel()
            self.session?.invalidateAndCancel()
            self.saveStorage()
            self.ctx = nil
            self.vm = nil
            self.status(.stopped)
        }
    }

    /// A control was used (button, toggle…): its callback runs, then the screen is drawn again.
    func invoke(_ id: String, _ arg: JSONValue = .null) {
        queue.async {
            guard !self.stopped else { return }
            self.call("callback", []) { ctx in
                let a: Any = Self.jsArg(arg)
                return ctx.objectForKeyedSubscript("__lh").invokeMethod("invoke", withArguments: [id, a])
            }
            self.renderSoon()
        }
    }

    private func boot() {
        loadStorage()
        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else { status(.failed("JavaScript could not start")); return }
        self.vm = vm
        self.ctx = ctx
        ctx.name = manifest.name
        ctx.exceptionHandler = { [weak self] _, exc in
            guard let self, let exc else { return }
            let msg = exc.toString() ?? "error"
            let line = exc.objectForKeyedSubscript("line")?.toString().flatMap { $0 == "undefined" ? nil : $0 }
            let stack = exc.objectForKeyedSubscript("stack")?.toString() ?? ""
            self.lastError = line.map { "\(msg) (line \($0))" } ?? msg
            self.log("error", stack.isEmpty || stack == "undefined" ? self.lastError! : "\(self.lastError!)\n\(stack)")
        }
        Self.limitTime(ctx)
        if let workerURL, manifest.perms.native == true { startWorker(workerURL) }
        ctx.setObject(makeHost(), forKeyedSubscript: "__host" as NSString)
        ctx.evaluateScript(ModulePrelude.source, withSourceURL: URL(string: "lighthouse://prelude.js"))
        if let e = takeError() { status(.failed("Lighthouse prelude: \(e)")); return }

        let mainURL = folder.appendingPathComponent(manifest.mainFile)
        guard let code = try? String(contentsOf: mainURL, encoding: .utf8) else { status(.failed(String(localized: "\(manifest.mainFile) cannot be read."))); return }
        SelfMeter.measure(meterKey) { _ = ctx.evaluateScript(code, withSourceURL: mainURL) }
        if let e = takeError() { status(.failed(e)); return }
        call("start", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("start", withArguments: []) }
        if let e = takeError() { status(.failed(e)); return }
        status(.running)
        renderNow()
    }

    // MARK: Calls into JavaScript (always on `queue`)

    private var lastError: String?
    private func takeError() -> String? { defer { lastError = nil }; return lastError }

    @discardableResult
    private func call(_ what: String, _ args: [Any], _ body: (JSContext) -> JSValue?) -> JSValue? {
        guard let ctx, !stopped else { return nil }
        let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let r = SelfMeter.measure(meterKey) { body(ctx) }
        counters.cpuNanos &+= clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- t0
        if let e = lastError, e.contains("JavaScript execution terminated") || e.contains("Execution timed out") {
            lastError = nil
            fail(String(localized: "Stopped: \(what) ran longer than \(String(Int(Self.callLimit))) seconds."))
        }
        return r
    }

    private func fail(_ message: String) {
        log("error", message)
        stopped = true
        for t in timers.values { t.cancel() }
        timers.removeAll()
        worker?.stop()
        usageTimer?.cancel()
        status(.failed(message))
    }

    private func renderSoon() {
        guard !renderPending else { return }
        renderPending = true
        queue.asyncAfter(deadline: .now() + 0.05) {
            self.renderPending = false
            self.renderNow()
        }
    }

    private func renderNow() {
        guard !stopped else { return }
        let main = call("render()", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("render", withArguments: ["main"]) }
        let mainError = takeError()
        let overviewJSON = call("overview()", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("render", withArguments: ["overview"]) }
        _ = takeError()
        var node = main?.toString().flatMap(JSONValue.parse).flatMap { ModuleNode($0) }
        if let mainError {
            node = ModuleNode(.object(["type": "error", "text": .string(mainError)]))
        }
        let overview = overviewJSON?.toString().flatMap(JSONValue.parse).flatMap { ModuleNode($0, path: "o") }
        let c = counters
        DispatchQueue.main.async {
            self.onRender?(node, overview)
            self.onCounters?(c)
        }
    }

    private func status(_ s: Status) {
        DispatchQueue.main.async { self.onStatus?(s) }
    }

    private func log(_ level: String, _ text: String) {
        let line = ModuleLogLine(level: level, text: String(text.prefix(4000)))
        DispatchQueue.main.async { self.onLog?(line) }
    }

    private static func jsArg(_ v: JSONValue) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(jsArg)
        case .object(let o): return o.mapValues(jsArg)
        }
    }

    // MARK: The host object (`__host`, hidden from the module by the prelude)

    private func makeHost() -> JSValue {
        let h = JSValue(newObjectIn: ctx)!
        let manifestJSON = (try? String(data: JSONEncoder().encode(manifest), encoding: .utf8)) ?? "{}"
        let permsJSON = (try? String(data: JSONEncoder().encode(manifest.perms), encoding: .utf8)) ?? "{}"
        let perms = manifest.perms

        func set(_ name: String, _ block: Any) { h.setObject(block, forKeyedSubscript: name as NSString) }

        set("manifest", { () -> String in manifestJSON } as @convention(block) () -> String)
        set("permissions", { () -> String in permsJSON } as @convention(block) () -> String)
        set("log", { [weak self] (level: String, text: String) in self?.log(level, text) } as @convention(block) (String, String) -> Void)
        set("render", { [weak self] in self?.renderSoon() } as @convention(block) () -> Void)
        set("codeRunBlocked", { [weak self] in
            guard let self else { return }
            self.counters.codeRunBlocked += 1
            let c = self.counters
            DispatchQueue.main.async { self.onCounters?(c) }
        } as @convention(block) () -> Void)
        set("formatBytes", { (n: Double) -> String in Fmt.bytes(Int64(n)) } as @convention(block) (Double) -> String)
        set("formatDuration", { (s: Double) -> String in Fmt.duration(s) } as @convention(block) (Double) -> String)
        set("timer", { [weak self] (id: String, seconds: Double, repeats: Bool) in self?.addTimer(id, seconds, repeats) } as @convention(block) (String, Double, Bool) -> Void)
        set("cancelTimer", { [weak self] (id: String) in self?.timers.removeValue(forKey: id)?.cancel() } as @convention(block) (String) -> Void)

        if perms.system == true {
            set("system", { () -> String in ModuleHostData.shared.system } as @convention(block) () -> String)
        }
        if perms.processes == true {
            set("processes", { () -> String in ModuleHostData.shared.processes } as @convention(block) () -> String)
        }
        if perms.notifications == true {
            set("notify", { [weak self] (title: String, body: String) in self?.notify(title, body) } as @convention(block) (String, String) -> Void)
        }
        if perms.storage == true {
            set("storageGet", { [weak self] (k: String) -> Any in self?.storage[k] ?? NSNull() } as @convention(block) (String) -> Any)
            set("storageSet", { [weak self] (k: String, v: String) -> Bool in self?.storageSet(k, v) ?? false } as @convention(block) (String, String) -> Bool)
            set("storageRemove", { [weak self] (k: String) in self?.storage[k] = nil; self?.markStorage() } as @convention(block) (String) -> Void)
            set("storageKeys", { [weak self] () -> String in
                let keys = self?.storage.keys.sorted() ?? []
                return (try? String(data: JSONEncoder().encode(keys), encoding: .utf8)) ?? "[]"
            } as @convention(block) () -> String)
        }
        if perms.native == true {
            set("workerCall", { [weak self] (method: String, params: String, id: String) in self?.workerCall(method, params, id) } as @convention(block) (String, String, String) -> Void)
            set("workerRunning", { [weak self] () -> Bool in self?.worker?.pid != nil } as @convention(block) () -> Bool)
        }
        if !(perms.network ?? []).isEmpty {
            set("fetch", { [weak self] (url: String, opts: String, id: String) in self?.fetch(url, opts, id) } as @convention(block) (String, String, String) -> Void)
        }
        return h
    }

    // MARK: Timers

    private func addTimer(_ id: String, _ seconds: Double, _ repeats: Bool) {
        guard timers.count < 50 else { log("warn", "More than 50 timers: lh.every/lh.after ignored."); return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + seconds, repeating: repeats ? seconds : .infinity, leeway: .milliseconds(repeats ? Int(seconds * 100) : 20))
        t.setEventHandler { [weak self] in
            guard let self, !self.stopped else { return }
            if !repeats { self.timers[id] = nil }
            self.call("timer", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("invoke", withArguments: [id, NSNull()]) }
        }
        timers[id]?.cancel()
        timers[id] = t
        t.resume()
    }

    // MARK: Notifications

    private func notify(_ title: String, _ body: String) {
        guard Date().timeIntervalSince(lastNotify) >= 10 else { log("warn", "lh.notify ignored: at most one notification every 10 seconds."); return }
        lastNotify = Date()
        counters.notifications += 1
        let t = String(title.prefix(120)), b = String(body.prefix(400))
        DispatchQueue.main.async { self.onNotify?(t, b) }
    }

    // MARK: Storage

    private var storageURL: URL { dataDir.appendingPathComponent("storage.json") }

    private func loadStorage() {
        guard manifest.perms.storage == true, let d = try? Data(contentsOf: storageURL),
              let o = try? JSONDecoder().decode([String: String].self, from: d) else { return }
        storage = o
        counters.storageBytes = Int64(o.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count })
    }

    private func storageSet(_ k: String, _ v: String) -> Bool {
        let size = storage.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count } - (storage[k]?.utf8.count ?? 0) + v.utf8.count
        guard size <= Self.storageLimit else { return false }
        storage[k] = v
        counters.storageBytes = Int64(size)
        markStorage()
        return true
    }

    private func markStorage() {
        guard !storageDirty else { return }
        storageDirty = true
        queue.asyncAfter(deadline: .now() + 1) { self.saveStorage() }
    }

    private func saveStorage() {
        guard storageDirty else { return }
        storageDirty = false
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(storage) { try? d.write(to: storageURL, options: .atomic) }
    }

    // MARK: Internet (only the declared hosts, HTTPS only)

    private func fetch(_ urlString: String, _ optsJSON: String, _ id: String) {
        func settle(_ ok: Bool, _ payload: String) {
            queue.async {
                self.call("fetch result", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("settle", withArguments: [id, ok, payload]) }
                self.renderSoon()
            }
        }
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https", let host = url.host else {
            settle(false, "lh.fetch: only https:// addresses are allowed (\(urlString))"); return
        }
        guard manifest.perms.allowsHost(host) else {
            counters.blocked += 1
            counters.hostStats[host.lowercased(), default: HostStat()].blocked += 1
            log("warn", "Blocked: \(host) is not in permissions.network.")
            settle(false, "lh.fetch: \(host) is not in permissions.network of module.json"); return
        }
        let opts = JSONValue.parse(optsJSON) ?? .object([:])
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let method = (opts["method"]?.stringValue ?? "GET").uppercased()
        guard ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"].contains(method) else { settle(false, "lh.fetch: method \(method) is not allowed"); return }
        req.httpMethod = method
        if case .object(let hs)? = opts["headers"] { for (k, v) in hs { if let s = v.stringValue { req.setValue(s, forHTTPHeaderField: k) } } }
        if let body = opts["body"]?.stringValue {
            guard body.utf8.count <= 1_000_000 else { settle(false, "lh.fetch: the body is larger than 1 MB"); return }
            req.httpBody = Data(body.utf8)
        }
        // Everything the module chose to send counts as sent: the address (a query can carry data), headers, body.
        let sent = Int64(url.absoluteString.utf8.count + (req.httpBody?.count ?? 0)
                         + (req.allHTTPHeaderFields ?? [:]).reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count })
        let hk = host.lowercased()
        counters.bytesOut += sent
        counters.requests += 1
        counters.hosts.insert(hk)
        counters.hostStats[hk, default: HostStat()].requests += 1
        counters.hostStats[hk, default: HostStat()].bytesOut += sent
        counters.hostStats[hk, default: HostStat()].last = Date()
        if session == nil {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            session = URLSession(configuration: cfg, delegate: RedirectGuard(perms: manifest.perms), delegateQueue: nil)
        }
        session?.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            if let err { settle(false, "lh.fetch: \(err.localizedDescription)"); return }
            let http = resp as? HTTPURLResponse
            let d = data ?? Data()
            self.queue.async {
                self.counters.bytesIn += Int64(d.count)
                self.counters.hostStats[hk, default: HostStat()].bytesIn += Int64(d.count)
            }
            guard d.count <= 5_000_000 else { settle(false, "lh.fetch: the answer is larger than 5 MB"); return }
            var headers: [String: JSONValue] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers[String(describing: k).lowercased()] = .string(String(describing: v)) }
            let body = String(data: d, encoding: .utf8) ?? d.base64EncodedString()
            let payload: JSONValue = ["status": .number(Double(http?.statusCode ?? 0)), "headers": .object(headers),
                                      "url": .string(http?.url?.absoluteString ?? urlString), "body": .string(body)]
            settle(true, (try? String(data: JSONEncoder().encode(payload), encoding: .utf8)) ?? "{}")
        }.resume()
    }

    // MARK: Native part

    /// Self-test only: calls the worker without JavaScript.
    func invokeWorkerForTest(_ method: String) {
        queue.async { self.worker?.call(method, paramsJSON: "{}") { _, _ in } }
    }

    private func startWorker(_ url: URL) {
        let w = ModuleWorkerProcess(url: url, dataDir: dataDir, moduleID: manifest.id, queue: queue)
        w.onLog = { [weak self] level, text in self?.log(level, text) }
        w.onGaveUp = { [weak self] msg in self?.log("error", msg) }
        w.onEvent = { [weak self] name, payload in
            guard let self, !self.stopped else { return }
            self.call("worker event", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("event", withArguments: [name, payload]) }
            self.renderSoon()
        }
        worker = w
        w.start()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 2, leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in
            guard let self, let u = self.worker?.usage() else { return }
            self.counters.workerCPUNanos = u.cpu
            self.counters.workerMemory = u.memory
            self.counters.workerPeakMemory = max(self.counters.workerPeakMemory, u.memory)
            self.counters.workerPID = self.worker?.pid
            let c = self.counters
            DispatchQueue.main.async { self.onCounters?(c) }
        }
        usageTimer = t
        t.resume()
    }

    private func workerCall(_ method: String, _ params: String, _ id: String) {
        guard let worker else {
            settleLater(id, false, "lh.worker: the native part is not running")
            return
        }
        worker.call(method, paramsJSON: params) { [weak self] ok, payload in self?.settleLater(id, ok, payload) }
    }

    private func settleLater(_ id: String, _ ok: Bool, _ payload: String) {
        queue.async {
            self.call("worker answer", []) { $0.objectForKeyedSubscript("__lh").invokeMethod("settle", withArguments: [id, ok, payload]) }
            self.renderSoon()
        }
    }

    // MARK: Time limit

    /// JavaScriptCore's watchdog (exported, not in the public headers): a single call into the module that runs longer
    /// than `callLimit` is terminated (an endless loop never freezes its queue for good).
    private static func limitTime(_ ctx: JSContext) {
        typealias Terminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
        typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, Terminate?, UnsafeMutableRawPointer?) -> Void
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return }
        let setLimit = unsafeBitCast(sym, to: SetLimit.self)
        let group = JSContextGetGroup(ctx.jsGlobalContextRef)
        setLimit(group, callLimit, { _, _ in true }, nil)
    }
}

/// What a module did, counted by the host (the start of its "trust card").
struct ModuleCounters: Equatable {
    var cpuNanos: UInt64 = 0
    var requests = 0
    var blocked = 0
    var bytesOut: Int64 = 0
    var bytesIn: Int64 = 0
    var hosts: Set<String> = []
    var workerCPUNanos: UInt64 = 0
    var workerMemory: UInt64 = 0
    var workerPID: Int32?
    var workerPeakMemory: UInt64 = 0
    var notifications = 0
    var storageBytes: Int64 = 0
    /// eval / new Function attempts (blocked).
    var codeRunBlocked = 0
    var hostStats: [String: HostStat] = [:]
}

struct HostStat: Codable, Equatable {
    var requests = 0
    var blocked = 0
    var bytesOut: Int64 = 0
    var bytesIn: Int64 = 0
    var last: Date?
}

/// Redirects are followed only to hosts the module declared.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    let perms: ModulePermissions
    init(perms: ModulePermissions) { self.perms = perms }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        if let u = request.url, u.scheme?.lowercased() == "https", let h = u.host, perms.allowsHost(h) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
