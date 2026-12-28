import Foundation
import Darwin
import LighthouseKit

/// The privileged helper's command server. Only the user who installed it (or root) can open the socket, and
/// only code signed with the same certificate as the helper (the Lighthouse app) is accepted.
final class HelperServer: @unchecked Sendable {
    let allowedUID: uid_t
    let socketPath: String
    let privileged: Bool
    let leafHash: String?
    let enforcer = Enforcer()
    let capture = CaptureEngine()
    let fs = FSWatcher()
    let es = ESWatcher()
    let fans: FanKeeper
    /// The connection that asked for the fans; without it macOS gets them back.
    private var fanClient: ObjectIdentifier?

    private var server: UnixSocketServer?
    private let lock = NSLock()
    private var clients: [ObjectIdentifier: Client] = [:]
    private var statusTimer: DispatchSourceTimer?
    private var lastStatusText = ""
    private var lastStatusTime = Date.distantPast
    private let work = DispatchQueue(label: "wt.helper.work", qos: .userInitiated, attributes: .concurrent)
    private let statusQueue = DispatchQueue(label: "wt.helper.status", qos: .utility)

    var captureDir: String { WT.helperStateDir + "/captures" }
    var quarantineDir: String { WT.helperStateDir + "/Quarantine" }

    final class Client {
        let conn: LineConnection
        let pid: pid_t
        var topics: Set<String> = []
        init(conn: LineConnection, pid: pid_t) {
            self.conn = conn
            self.pid = pid
        }
    }

    init(allowedUID: uid_t, socketPath: String, privileged: Bool) {
        self.allowedUID = allowedUID
        self.socketPath = socketPath
        self.privileged = privileged
        self.leafHash = CodeSign.ownLeafCertificateHash()
        self.fans = FanKeeper(mark: privileged ? WT.helperStateDir + "/fans-held" : nil)
    }

    // MARK: Lifecycle

    func start() -> Bool {
        if privileged {
            ensureDir(WT.helperSocketDir, mode: 0o755)
            ensureDir(WT.helperStateDir, mode: 0o755)
            ensureDir(captureDir, mode: 0o711)
            cleanupCaptures(olderThan: 0)
            InstallBackups.unmount()   // left over from a crash
        }
        enforcer.hostLookup = { [weak self] ip in self?.capture.host(for: ip) }
        enforcer.onChange = { [weak self] in self?.pushStatus() }
        capture.onEvent = { [weak self] topic, data in self?.broadcast(topic, data) }
        capture.onQueryName = { [weak self] name in self?.enforcer.noteQueried(name) }
        fs.onEvents = { [weak self] events in self?.broadcast(HelperEvent.fs, ["e": .array(events)]) }
        es.onEvents = { [weak self] data in self?.broadcast(HelperEvent.es, data) }
        if privileged {
            enforcer.start()
            capture.start()
            fans.start()
        }
        let s = UnixSocketServer(path: socketPath, mode: 0o600, owner: allowedUID)
        s.onAccept = { [weak self] conn in self?.accept(conn) }
        guard s.start() else {
            Log.write("cannot listen on \(socketPath): \(errnoMessage())")
            return false
        }
        server = s
        let t = DispatchSource.makeTimerSource(queue: statusQueue)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.pushStatus() }
        t.resume()
        statusTimer = t
        Log.write("Lighthouse helper v\(WT.helperVersion) (build \(WT.helperBuild)) started — pid \(getpid()), uid \(allowedUID), signed: \(leafHash != nil), privileged: \(privileged)")
        return true
    }

    func shutdown() {
        statusTimer?.cancel()
        capture.stop()
        fs.stop()
        es.stop()
        fans.shutdown()
        if privileged { enforcer.shutdown() }
        server?.stop()
        Log.write("helper stopped")
        Log.flush()
    }

    // MARK: Connections

    private func accept(_ conn: LineConnection) {
        let uid = conn.peerUID
        let pid = conn.peerPID
        let path = ProcKit.path(of: pid) ?? "?"
        guard uid == allowedUID || uid == 0 else {
            Log.write("rejected connection from uid \(uid) (\(path))")
            conn.close()
            return
        }
        if let leaf = leafHash {
            // Only the Lighthouse app itself (not the MCP bridge or any other tool signed with the same certificate).
            guard let token = conn.peerAuditToken, CodeSign.validate(auditToken: token, leafHash: leaf, identifier: WT.appBundleID) else {
                Log.write("rejected unsigned/foreign client pid \(pid) (\(path))")
                conn.close()
                return
            }
        } else if privileged {
            guard path.hasSuffix("/Contents/MacOS/Lighthouse") else {
                Log.write("rejected client pid \(pid) (\(path)) — helper is unsigned, only Lighthouse is allowed")
                conn.close()
                return
            }
        }
        let c = Client(conn: conn, pid: pid)
        let key = ObjectIdentifier(c)
        lock.lock()
        clients[key] = c
        lock.unlock()
        conn.onLine = { [weak self, weak c] data in
            guard let self, let c, let msg = JSONValue.parse(data) else { return }
            self.handle(c, msg)
        }
        conn.onClose = { [weak self] in self?.removeClient(key) }
        conn.start()
        Log.write("client connected: pid \(pid) (\((path as NSString).lastPathComponent))")
    }

    private func removeClient(_ key: ObjectIdentifier) {
        lock.lock()
        clients.removeValue(forKey: key)
        let empty = clients.isEmpty
        let heldFans = fanClient == key
        if heldFans { fanClient = nil }
        lock.unlock()
        if heldFans {
            work.async {
                // the app may be back already with a wish of its own
                self.lock.lock()
                let free = self.fanClient == nil
                self.lock.unlock()
                if free { _ = try? self.fans.set(.automatic) }
            }
        }
        if empty {
            capture.setWatch([])
            fs.stop()
            es.stop()
        }
    }

    func broadcast(_ topic: String, _ data: JSONValue) {
        lock.lock()
        let targets = clients.values.filter { $0.topics.contains(topic) }
        lock.unlock()
        guard !targets.isEmpty else { return }
        let line = Data((["event": .string(topic), "data": data] as JSONValue).compactString().utf8)
        for c in targets { c.conn.send(line) }
    }

    func pushStatus() {
        statusQueue.async {
            let s = self.statusJSON()
            let text = s.compactString(sorted: true)
            let now = Date()
            guard text != self.lastStatusText || now.timeIntervalSince(self.lastStatusTime) > 10 else { return }
            self.lastStatusText = text
            self.lastStatusTime = now
            self.broadcast(HelperEvent.enforcement, s)
        }
    }

    private func statusJSON() -> JSONValue {
        let e = enforcer.snapshot()
        let cap = capture.status()
        return ["blocked": .num(e.blocked), "limited": .num(e.limited), "rules": .num(e.rules), "domains": .num(e.domains),
                "learnedDomains": .num(e.learned), "lastError": .str(e.error), "capture": .bool(cap.running),
                "captureError": .str(cap.error), "fs": .bool(fs.isRunning)]
    }

    private func sendInitialState(to c: Client) {
        c.conn.send(json: ["event": .string(HelperEvent.enforcement), "data": statusJSON()])
        lock.lock()
        let wantsHosts = c.topics.contains(HelperEvent.hosts)
        lock.unlock()
        guard wantsHosts else { return }
        let snap = capture.snapshot(limit: 10_000)
        if !snap.isEmpty { c.conn.send(json: ["event": .string(HelperEvent.hosts), "data": ["map": .array(snap)]]) }
    }

    // MARK: Commands

    private func respond(_ c: Client, _ id: JSONValue, background: Bool = false, _ body: @escaping () throws -> JSONValue) {
        let exec = {
            let reply: JSONValue
            do {
                let result = try body()
                reply = ["id": id, "ok": true, "result": result]
            } catch let f as HelperFailure {
                reply = ["id": id, "ok": false, "error": .string(f.message)]
            } catch {
                reply = ["id": id, "ok": false, "error": .string(error.localizedDescription)]
            }
            c.conn.send(json: reply)
        }
        if background { work.async(execute: exec) } else { exec() }
    }

    private func handle(_ c: Client, _ msg: JSONValue) {
        guard let cmd = msg["cmd"]?.stringValue else { return }
        let id = msg["id"] ?? .null
        let args = msg["args"] ?? [:]
        switch cmd {
        case HelperCmd.hello:
            respond(c, id) { self.helloInfo() }
        case HelperCmd.subscribe:
            let topics = Set((args["topics"]?.arrayValue ?? []).compactMap(\.stringValue))
            lock.lock()
            c.topics = topics
            lock.unlock()
            respond(c, id) { ["topics": .array(topics.sorted().map { .string($0) })] }
            work.async { self.sendInitialState(to: c) }
        case HelperCmd.setPolicy:
            respond(c, id) {
                try self.requireRoot()
                guard let p = args["policy"]?.decode(NetPolicy.self) else { throw HelperFailure("The rule list could not be read") }
                self.enforcer.setPolicy(p)
                return ["rules": .num(p.rules.count), "domains": .num(p.blockedDomains.count)]
            }
        case HelperCmd.signal:
            respond(c, id) { try self.sendSignal(args) }
        case HelperCmd.setPriority:
            respond(c, id) { try self.setPriority(args) }
        case HelperCmd.setBackground:
            respond(c, id) { try self.setBackground(args) }
        case HelperCmd.procStats:
            respond(c, id) { self.procStats(args) }
        case HelperCmd.purge:
            respond(c, id, background: true) {
                try self.requireRoot()
                let r = run("/usr/sbin/purge", [], timeout: 180)
                guard r.status == 0 else { throw HelperFailure("purge failed: \(r.err.trimmed)") }
                return ["ok": true]
            }
        case HelperCmd.flushDNS:
            respond(c, id, background: true) {
                try self.requireRoot()
                flushDNSCache()
                return ["ok": true]
            }
        case HelperCmd.power:
            respond(c, id, background: true) { self.power(args) }
        case HelperCmd.btm:
            respond(c, id, background: true) {
                try self.requireRoot()
                let r = run("/usr/bin/sfltool", ["dumpbtm"], timeout: 60)
                return ["output": .string(r.out), "status": .num(r.status)]
            }
        case HelperCmd.deletePaths:
            respond(c, id, background: true) { try self.deletePaths(args) }
        case HelperCmd.captureFile:
            respond(c, id, background: true) { try self.captureFile(args) }
        case HelperCmd.watchPackets:
            respond(c, id) {
                // "pids": every process of an app (Chrome helpers, …); "pid" kept for older apps.
                var pids = Set((args["pids"]?.arrayValue ?? []).compactMap(\.int32Value).filter { $0 > 0 })
                if let pid = args["pid"]?.int32Value, pid > 0 { pids.insert(pid) }
                self.capture.setWatch(Set(pids.prefix(64)))
                return ["watching": .array(pids.sorted().map { .num($0) })]
            }
        case HelperCmd.fsUsage:
            respond(c, id) {
                try self.requireRoot()
                if args["enabled"]?.boolValue == true {
                    // Helper 7: an optional focus for the install detective (see FSWatcher.Focus).
                    if let f = args["focus"], f.objectValue != nil {
                        func list(_ k: String, _ maxCount: Int) -> [String] {
                            (f[k]?.arrayValue ?? []).prefix(maxCount).compactMap(\.stringValue).filter { $0.hasPrefix("/") && $0.count < 512 }
                        }
                        let names = (f["exclude"]?.arrayValue ?? []).prefix(60).compactMap(\.stringValue).filter { FSWatcher.excludable.contains($0) }
                        self.fs.configure(FSWatcher.Focus(exclude: names, drop: list("drop", 300), focus: list("prefixes", 300),
                                                          cap: f["cap"]?.intValue ?? 400))
                    } else {
                        self.fs.configure(nil)
                    }
                    self.fs.start()
                } else {
                    self.fs.stop()
                    self.fs.configure(nil)
                }
                return ["enabled": .bool(args["enabled"]?.boolValue == true)]
            }
        case HelperCmd.esWatch:
            respond(c, id) {
                try self.requireRoot()
                if args["enabled"]?.boolValue == true {
                    func list(_ k: String, _ maxCount: Int) -> [String] {
                        (args[k]?.arrayValue ?? []).prefix(maxCount).compactMap(\.stringValue).filter { $0.hasPrefix("/") && $0.count < 512 }
                    }
                    var cfg = ESWatcher.Config()
                    let events = (args["events"]?.arrayValue ?? []).compactMap(\.stringValue).filter { ESWatcher.allowedEvents.contains($0) }
                    if !events.isEmpty { cfg.events = Array(Set(events)).sorted() }
                    cfg.drop = list("drop", 300)
                    cfg.focus = list("prefixes", 300)
                    cfg.cap = args["cap"]?.intValue ?? 4000
                    self.es.configure(cfg)
                    self.es.start()
                    // eslogger refuses at once without the Endpoint Security permission (Full Disk Access).
                    Thread.sleep(forTimeInterval: 0.4)
                    return ["enabled": .bool(self.es.isRunning), "error": self.es.lastError.map { .string($0) } ?? .null]
                }
                self.es.stop()
                return ["enabled": false]
            }
        case HelperCmd.fans:
            // Without a wish: who steers them now.
            respond(c, id, background: true) {
                guard args["mode"] != nil else { return self.fans.current() }
                try self.requireRoot()
                guard let wish = FanWish(json: args) else { throw HelperFailure("The wish for the fans could not be read") }
                let state = try self.fans.set(wish)
                let key = ObjectIdentifier(c)
                self.lock.lock()
                let gone = self.clients[key] == nil
                self.fanClient = wish == .automatic || gone ? nil : key
                self.lock.unlock()
                if gone { _ = try? self.fans.set(.automatic) }
                return state
            }
        case HelperCmd.esSample:
            respond(c, id) { self.es.sample() }
        case HelperCmd.disableLaunchItem:
            respond(c, id, background: true) { try self.launchItem(args) }
        case HelperCmd.uninstall:
            respond(c, id, background: true) { try self.uninstall() }
        case HelperCmd.snapshotMount:
            respond(c, id, background: true) {
                try self.requireRoot()
                return ["path": .string(try InstallBackups.mount(args["name"]?.stringValue ?? ""))]
            }
        case HelperCmd.snapshotUnmount:
            respond(c, id, background: true) {
                try self.requireRoot()
                InstallBackups.unmount()
                return ["ok": true]
            }
        case HelperCmd.installBackupSave:
            respond(c, id, background: true) { try self.requireRoot(); return try InstallBackups.save(args) }
        case HelperCmd.installBackupRestore:
            respond(c, id, background: true) { try self.requireRoot(); return try InstallBackups.restore(args) }
        case HelperCmd.fullDiskAccess:
            respond(c, id) { ["granted": .bool(InstallBackups.hasFullDiskAccess())] }
        case HelperCmd.installBackupDelete:
            respond(c, id, background: true) { try self.requireRoot(); return InstallBackups.delete(args) }
        case HelperCmd.runDiagnostics:
            respond(c, id, background: true) { self.diagnostics() }
        default:
            respond(c, id) { throw HelperFailure("Unknown command: \(cmd)") }
        }
    }

    private func requireRoot() throws {
        guard privileged else { throw HelperFailure("The administrator service must be installed for this action") }
    }

    private func helloInfo() -> JSONValue {
        let cap = capture.status()
        return ["version": .num(WT.helperVersion), "build": .num(WT.helperBuild), "pid": .num(getpid()), "uid": .num(allowedUID), "signed": .bool(leafHash != nil),
                "privileged": .bool(privileged), "capture": ["running": .bool(cap.running), "error": .str(cap.error)],
                "fs": .bool(fs.isRunning)]
    }

    private func targetPid(_ args: JSONValue) throws -> Int32 {
        let pid = args["pid"]?.int32Value ?? 0
        guard pid > 1, pid != getpid() else { throw HelperFailure("This process can't be changed") }
        return pid
    }

    /// Processes macOS cannot run without (the session, security and logging daemons) are never stopped or slowed.
    private func refuseCritical(_ pid: Int32) throws {
        if let path = ProcKit.path(of: pid), CriticalProcesses.contains(path: path) {
            throw HelperFailure("This system process is needed for macOS to run; it can't be changed")
        }
    }

    private func sendSignal(_ args: JSONValue) throws -> JSONValue {
        let pid = try targetPid(args)
        let sig = args["signal"]?.int32Value ?? SIGTERM
        let allowed: Set<Int32> = [SIGTERM, SIGKILL, SIGSTOP, SIGCONT, SIGINT, SIGHUP, SIGQUIT]
        guard allowed.contains(sig) else { throw HelperFailure("This signal is not allowed") }
        if sig != SIGCONT { try refuseCritical(pid) }
        guard kill(pid, sig) == 0 else { throw HelperFailure(errnoMessage()) }
        Log.write("signal \(sig) → pid \(pid) (\(ProcKit.path(of: pid) ?? "?"))")
        return ["pid": .num(pid)]
    }

    private func setPriority(_ args: JSONValue) throws -> JSONValue {
        let pid = try targetPid(args)
        try refuseCritical(pid)
        let nice = max(-20, min(20, args["nice"]?.intValue ?? 0))
        guard setpriority(PRIO_PROCESS, id_t(pid), Int32(nice)) == 0 else { throw HelperFailure(errnoMessage()) }
        return ["pid": .num(pid), "nice": .num(nice)]
    }

    private func setBackground(_ args: JSONValue) throws -> JSONValue {
        let pid = try targetPid(args)
        let on = args["on"]?.boolValue ?? true
        if on { try refuseCritical(pid) }
        // PRIO_DARWIN_PROCESS (4) with PRIO_DARWIN_BG (0x1000): efficiency cores, throttled disk and network.
        guard setpriority(4, id_t(pid), on ? 0x1000 : 0) == 0 else { throw HelperFailure(errnoMessage()) }
        return ["pid": .num(pid), "background": .bool(on)]
    }

    private func procStats(_ args: JSONValue) -> JSONValue {
        let pids = (args["pids"]?.arrayValue ?? []).prefix(5000).compactMap(\.int32Value)
        return .array(pids.compactMap { pid -> JSONValue? in ProcCounters.read(pid: pid).map { .array($0.asArray) } })
    }

    private func power(_ args: JSONValue) -> JSONValue {
        switch args["action"]?.stringValue ?? "info" {
        case "sleep":
            run("/usr/bin/pmset", ["sleepnow"], timeout: 10)
            return ["ok": true]
        case "displaySleep":
            run("/usr/bin/pmset", ["displaysleepnow"], timeout: 10)
            return ["ok": true]
        default:
            return ["assertions": .string(run("/usr/bin/pmset", ["-g", "assertions"], timeout: 10).out),
                    "settings": .string(run("/usr/bin/pmset", ["-g"], timeout: 10).out)]
        }
    }

    private func deletePaths(_ args: JSONValue) throws -> JSONValue {
        try requireRoot()
        var errors: [String: JSONValue] = [:]
        var deleted: [JSONValue] = []
        for raw in (args["paths"]?.arrayValue ?? []).prefix(10_000).compactMap(\.stringValue) {
            let check = DeletionCheck.resolve(raw)
            guard let p = check.path else {
                errors[raw] = .string(check.reason ?? "Not deleted")
                continue
            }
            do {
                try FileManager.default.removeItem(atPath: p)
                deleted.append(.string(raw))
                Log.write("deleted \(p)")
            } catch {
                errors[raw] = .string((error as NSError).localizedDescription)
            }
        }
        return ["deleted": .array(deleted), "errors": .object(errors)]
    }

    private func captureFile(_ args: JSONValue) throws -> JSONValue {
        try requireRoot()
        let seconds = max(3, min(120, args["seconds"]?.intValue ?? 30))
        let pid = args["pid"]?.int32Value
        cleanupCaptures(olderThan: 600)
        let path = captureDir + "/capture-\(UUID().uuidString).pcap"
        let stats = try capture.captureToFile(path: path, pid: pid, seconds: seconds)
        chown(path, allowedUID, 20)
        chmod(path, 0o600)
        Log.write("capture file: \(stats.packets) packets, \(stats.bytes) bytes, pid \(pid.map(String.init) ?? "all")")
        return ["tempPath": .string(path), "packets": .num(stats.packets), "bytes": .num(stats.bytes)]
    }

    private func cleanupCaptures(olderThan age: TimeInterval) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: captureDir) else { return }
        for n in names {
            let p = captureDir + "/" + n
            let mod = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date ?? .distantPast
            if Date().timeIntervalSince(mod) >= age { try? fm.removeItem(atPath: p) }
        }
    }

    private static func isLaunchPlist(_ p: String) -> Bool {
        for dir in ["/Library/LaunchDaemons/", "/Library/LaunchAgents/"] where p.hasPrefix(dir) {
            let name = p.dropFirst(dir.count)
            return name.hasSuffix(".plist") && !name.contains("/") && name.count > 6
        }
        return false
    }

    private func launchItem(_ args: JSONValue) throws -> JSONValue {
        try requireRoot()
        let fm = FileManager.default
        if let stored = args["restore"]?.stringValue {
            guard let s = Paths.normalize(stored), s.hasPrefix(quarantineDir + "/"),
                  let dest = args["path"]?.stringValue.flatMap(Paths.normalize), Self.isLaunchPlist(dest) else {
                throw HelperFailure("Invalid restore path")
            }
            guard !fm.fileExists(atPath: dest) else { throw HelperFailure("A file already exists at the destination") }
            try fm.moveItem(atPath: s, toPath: dest)
            chown(dest, 0, 0)
            chmod(dest, 0o644)
            let domain = dest.hasPrefix("/Library/LaunchDaemons/") ? "system" : "gui/\(allowedUID)"
            run("/bin/launchctl", ["bootstrap", domain, dest], timeout: 20)
            Log.write("restored launch item \(dest)")
            return ["restored": .string(dest)]
        }
        guard let p = args["path"]?.stringValue.flatMap(Paths.normalize), Self.isLaunchPlist(p) else {
            throw HelperFailure("Only items in /Library/LaunchDaemons and /Library/LaunchAgents can be disabled")
        }
        guard p != WT.helperPlistPath else { throw HelperFailure("Lighthouse's own service can't be disabled this way") }
        var st = stat()
        guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw HelperFailure("File not found") }
        let label = args["label"]?.stringValue ?? ""
        let daemon = p.hasPrefix("/Library/LaunchDaemons/")
        if !label.isEmpty, label.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil {
            run("/bin/launchctl", ["bootout", daemon ? "system/\(label)" : "gui/\(allowedUID)/\(label)"], timeout: 20)
        }
        ensureDir(quarantineDir, mode: 0o700)
        let dest = quarantineDir + "/" + String(UUID().uuidString.prefix(8)) + "-" + (p as NSString).lastPathComponent
        try fm.moveItem(atPath: p, toPath: dest)
        Log.write("disabled launch item \(p) → \(dest)")
        return ["storedPath": .string(dest)]
    }

    private func uninstall() throws -> JSONValue {
        try requireRoot()
        enforcer.clearAll()
        capture.stop()
        fs.stop()
        es.stop()
        let fm = FileManager.default
        try? fm.removeItem(atPath: WT.helperPlistPath)
        try? fm.removeItem(atPath: WT.helperInstallPath)
        try? fm.removeItem(atPath: WT.helperStateDir)
        Log.write("uninstalled")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) {
            self.server?.stop()
            Log.flush()
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["bootout", "system/\(WT.helperLabel)"]
            try? p.run()
            sleep(5)
            exit(0)
        }
        return ["ok": true]
    }

    private func diagnostics() -> JSONValue {
        let cap = capture.status()
        let e = enforcer.snapshot()
        var o: [String: JSONValue] = [:]
        o["version"] = .num(WT.helperVersion)
        o["pfInfo"] = .string(run("/sbin/pfctl", ["-s", "info"], timeout: 10).out.split(separator: "\n").prefix(4).joined(separator: "\n"))
        o["anchorRules"] = .string(run("/sbin/pfctl", ["-a", WT.pfAnchor, "-s", "rules"], timeout: 10).out)
        o["anchorDummynet"] = .string(run("/sbin/pfctl", ["-a", WT.pfAnchor, "-s", "dummynet"], timeout: 10).out)
        o["pipes"] = .string(run("/usr/sbin/dnctl", ["show"], timeout: 10).out)
        o["capture"] = ["running": .bool(cap.running), "error": .str(cap.error)]
        o["enforcement"] = ["blocked": .num(e.blocked), "limited": .num(e.limited), "rules": .num(e.rules), "error": .str(e.error)]
        o["log"] = .string(Log.tail(lines: 80))
        return .object(o)
    }
}
