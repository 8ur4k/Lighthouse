import Foundation
import Darwin
import WatchtowerKit

/// Endpoint Security events through Apple's own `/usr/bin/eslogger` (helper build 5, install detective). eslogger holds
/// the Endpoint Security entitlement; it runs as a child of this root daemon, which needs Full Disk Access for it.
///
/// Unlike fs_usage every event names the exact process (pid, parent, original parent, responsible process, executable,
/// signing id, team id, Apple platform binary or not) and carries a global sequence number, so events the kernel
/// dropped are counted instead of silently missing. The process tree (fork/exec) lets the app prove which process
/// family did what.
///
/// Which events and paths are wanted comes from the app (event names only from `allowedEvents`), so tuning needs no new
/// helper. The reader uses the same bounded inbox as `FSWatcher`: it never falls behind or blocks a stop.
final class ESWatcher: @unchecked Sendable {
    struct Config: Equatable {
        var events: [String] = ESWatcher.defaultEvents
        var drop: [String] = []
        var focus: [String] = []
        var cap = 4000
    }

    /// File events whose paths matter, plus process lineage and login item registrations.
    static let allowedEvents: Set<String> = ["fork", "exec", "exit", "create", "rename", "unlink", "close", "truncate", "link", "clone",
                                             "copyfile", "exchangedata", "setmode", "setowner", "setextattr", "deleteextattr",
                                             "btm_launch_item_add", "btm_launch_item_remove", "mount", "unmount", "write", "utimes"]
    static let defaultEvents = ["fork", "exec", "create", "rename", "unlink", "close", "truncate", "link", "clone", "copyfile",
                                "exchangedata", "setmode", "setowner", "btm_launch_item_add", "btm_launch_item_remove"]
    /// Events that describe processes, not files: always sent.
    static let processEvents: Set<String> = ["fork", "exec", "exit", "btm_launch_item_add", "btm_launch_item_remove", "mount", "unmount"]

    private let queue = DispatchQueue(label: "wt.es", qos: .utility)
    private let lock = NSLock()
    // Guarded by `lock`
    private var process: Process?
    private var running = false
    private var generation = 0
    private var inbox = Data()
    private var drainScheduled = false
    private var droppedBytes = 0
    private var config = Config()
    private var stderrText = ""
    private(set) var lastError: String?
    private var samples: [String: [String]] = [:]

    // Used on `queue`
    private var buffer = Data()
    private var focused: [JSONValue] = []
    private var procs: [JSONValue] = []
    private var other: [JSONValue] = []
    private var lastSeq: Int64 = -1
    private var lost: Int64 = 0
    private var capped = 0
    private var parseFailures = 0
    private var timer: DispatchSourceTimer?

    private static let inboxLimit = 16_000_000

    var onEvents: ((JSONValue) -> Void)?
    /// Selftest: a stand-in for eslogger.
    var testCommand: (String, [String])?

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    func configure(_ c: Config) {
        lock.lock()
        let restart = running && c.events != config.events
        config = c
        lock.unlock()
        if restart { stop(); start() }
    }

    func start() {
        if testCommand == nil { Self.killStrays() }
        lock.lock()
        guard !running else { lock.unlock(); return }
        generation += 1
        let gen = generation
        let events = config.events.filter { Self.allowedEvents.contains($0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: testCommand?.0 ?? "/usr/bin/eslogger")
        p.arguments = testCommand?.1 ?? events
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d, gen: gen)
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.lock()
            self.stderrText = String((self.stderrText + String(decoding: d, as: UTF8.self)).suffix(600))
            self.lock.unlock()
        }
        p.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.lock.lock()
            let current = self.process === ended
            if current {
                self.process = nil
                self.running = false
                if ended.terminationStatus != 0 {
                    let text = self.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.lastError = text.isEmpty ? "eslogger exited (\(ended.terminationStatus))" : text
                }
            }
            let error = self.lastError
            self.lock.unlock()
            if current {
                self.queue.async {
                    self.flush()
                    self.timer?.cancel()
                    self.timer = nil
                    self.onEvents?(["e": [], "stopped": true, "error": error.map { .string($0) } ?? .null])
                }
                Log.write("eslogger exited (\(ended.terminationStatus))" + (error.map { ": \($0)" } ?? ""))
            }
        }
        do {
            try p.run()
        } catch {
            lastError = "eslogger could not start: \(error)"
            lock.unlock()
            Log.write(lastError ?? "")
            return
        }
        process = p
        running = true
        inbox.removeAll()
        droppedBytes = 0
        stderrText = ""
        lastError = nil
        samples = [:]
        lock.unlock()
        queue.async {
            self.buffer.removeAll()
            self.focused.removeAll()
            self.procs.removeAll()
            self.other.removeAll()
            self.lastSeq = -1
            self.lost = 0
            self.capped = 0
            self.parseFailures = 0
            self.timer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 0.5, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.flush() }
            t.resume()
            self.timer = t
        }
        Log.write("eslogger started (\(events.joined(separator: " ")))")
    }

    func stop() {
        lock.lock()
        guard let p = process else { lock.unlock(); return }
        process = nil
        running = false
        generation += 1
        inbox.removeAll()
        let dropped = droppedBytes
        lock.unlock()
        // Keep draining until it is gone (a tool blocked on a full pipe never handles SIGTERM; see FSWatcher.stop).
        (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = { h in if h.availableData.isEmpty { h.readabilityHandler = nil } }
        (p.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = { h in if h.availableData.isEmpty { h.readabilityHandler = nil } }
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if p.isRunning {
                kill(pid, SIGKILL)
                Log.write("eslogger did not stop; killed")
            }
        }
        queue.async {
            self.flush()
            let lost = self.lost, capped = self.capped, failures = self.parseFailures
            self.timer?.cancel()
            self.timer = nil
            self.buffer.removeAll()
            Log.write("eslogger stopped (lost by the kernel: \(lost), over the cap: \(capped), unreadable: \(failures)"
                      + (dropped > 0 ? ", \(dropped / 1_000_000) MB skipped while busy" : "") + ")")
        }
    }

    /// Up to two raw lines per event type from the current run (to check the format).
    func sample() -> JSONValue {
        lock.lock(); defer { lock.unlock() }
        var o: [String: JSONValue] = [:]
        for (k, v) in samples { o[k] = .array(v.map { .string($0) }) }
        return .object(o)
    }

    static func killStrays() {
        let me = getpid()
        for pid in ProcKit.allPids() where pid > 1 && pid != me {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid == UInt32(me),
                  ProcKit.path(of: pid) == "/usr/bin/eslogger" else { continue }
            kill(pid, SIGKILL)
            Log.write("killed a leftover eslogger (\(pid))")
        }
    }

    private func receive(_ d: Data, gen: Int) {
        lock.lock()
        guard running, gen == generation else { lock.unlock(); return }
        if inbox.count + d.count > Self.inboxLimit {
            droppedBytes += inbox.count
            inbox.removeAll(keepingCapacity: true)
            inbox.append(0x0A)
        }
        inbox.append(d)
        let schedule = !drainScheduled
        drainScheduled = true
        lock.unlock()
        if schedule { queue.async { self.drain(gen: gen) } }
    }

    private func drain(gen: Int) {
        lock.lock()
        let data = inbox
        inbox.removeAll(keepingCapacity: true)
        drainScheduled = false
        let ok = running && gen == generation
        let cfg = config
        lock.unlock()
        guard ok, !data.isEmpty else { return }
        consume(data, cfg)
    }

    private func consume(_ d: Data, _ cfg: Config) {
        buffer.append(d)
        guard let nl = buffer.lastIndex(of: 0x0A) else {
            if buffer.count > 8_000_000 { buffer.removeAll() }
            return
        }
        let chunk = Data(buffer[buffer.startIndex...nl])
        buffer.removeSubrange(buffer.startIndex...nl)
        chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start = 0
            for i in 0..<bytes.count where bytes[i] == 0x0A {
                if i > start { line(UnsafeBufferPointer(rebasing: bytes[start..<i]), cfg) }
                start = i + 1
            }
        }
    }

    private func line(_ b: UnsafeBufferPointer<UInt8>, _ cfg: Config) {
        if let seq = Self.number(after: Self.seqKey, in: b) {
            if lastSeq >= 0 && seq > lastSeq + 1 { lost += seq - lastSeq - 1 }
            if seq > lastSeq { lastSeq = seq }
        }
        guard let type = Self.eventType(b) else { return }
        // Closes are most of the stream; only those of a file written to matter.
        if type == "close" && !Self.contains(b, Self.modifiedTrue) && !Self.contains(b, Self.modifiedTrueSpaced) { return }
        noteSample(type, b)
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(buffer: b))) as? [String: Any] else {
            parseFailures += 1
            return
        }
        guard let ev = Self.compact(obj, type: type, now: Date().timeIntervalSince1970) else { return }
        if Self.processEvents.contains(type) {
            if procs.count < 6000 { procs.append(ev.json) } else { capped += 1 }
            return
        }
        if ev.pid == Int(getpid()) { return }
        let paths = [ev.path, ev.path2].filter { !$0.isEmpty }
        if !cfg.drop.isEmpty && paths.allSatisfy({ p in cfg.drop.contains(where: { p.hasPrefix($0) }) }) { return }
        if paths.contains(where: { p in cfg.focus.contains(where: { p.hasPrefix($0) }) }) {
            if focused.count < max(cfg.cap, 500) * 2 { focused.append(ev.json) } else { capped += 1 }
        } else {
            if other.count < 3000 { other.append(ev.json) } else { capped += 1 }
        }
    }

    private func noteSample(_ type: String, _ b: UnsafeBufferPointer<UInt8>) {
        lock.lock()
        if samples[type, default: []].count < 2 {
            samples[type, default: []].append(String(decoding: UnsafeBufferPointer(rebasing: b.prefix(8000)), as: UTF8.self))
        }
        lock.unlock()
    }

    private func flush() {
        lock.lock()
        let cap = max(500, min(config.cap, 20_000))
        lock.unlock()
        guard !focused.isEmpty || !procs.isEmpty || !other.isEmpty || lost > 0 else { return }
        var out = procs
        out.append(contentsOf: focused.prefix(cap))
        if focused.count > cap { capped += focused.count - cap }
        let room = max(0, cap - min(focused.count, cap))
        out.append(contentsOf: other.prefix(min(1500, room)))
        if other.count > min(1500, room) { capped += other.count - min(1500, room) }
        procs.removeAll(keepingCapacity: true)
        focused.removeAll(keepingCapacity: true)
        other.removeAll(keepingCapacity: true)
        onEvents?(["e": .array(out), "lost": .num(Double(lost)), "capped": .num(Double(capped)), "unreadable": .num(Double(parseFailures))])
    }

    // MARK: Parsing (static, checked by --selftest)

    struct Event {
        var time: Double
        var pid: Int, ppid: Int, originalPpid: Int, responsiblePid: Int
        var exe: String, signingID: String, teamID: String, platform: Bool
        var op: String, path: String, path2: String
        var uid: Int

        /// [time, pid, ppid, original ppid, responsible pid, executable, signing id, team id, platform, op, path, path2, euid]
        var json: JSONValue {
            [.num(time), .num(Double(pid)), .num(Double(ppid)), .num(Double(originalPpid)), .num(Double(responsiblePid)),
             .string(exe), .string(signingID), .string(teamID), .bool(platform), .string(op), .string(path), .string(path2), .num(Double(uid))]
        }
    }

    static let seqKey = Array("\"global_seq_num\":".utf8)
    static let eventKey = Array("\"event\":{\"".utf8)
    static let modifiedTrue = Array("\"modified\":true".utf8)
    static let modifiedTrueSpaced = Array("\"modified\": true".utf8)

    static func find(_ b: UnsafeBufferPointer<UInt8>, _ needle: [UInt8], from: Int = 0) -> Int? {
        guard needle.count <= b.count, let first = needle.first else { return nil }
        var i = from
        let last = b.count - needle.count
        while i <= last {
            if b[i] == first {
                var j = 1
                while j < needle.count && b[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }

    static func contains(_ b: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool { find(b, needle) != nil }

    static func number(after key: [UInt8], in b: UnsafeBufferPointer<UInt8>) -> Int64? {
        guard var i = find(b, key) else { return nil }
        i += key.count
        while i < b.count && b[i] == 0x20 { i += 1 }
        var v: Int64 = 0, any = false
        while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { v = v * 10 + Int64(b[i] - 0x30); i += 1; any = true }
        return any ? v : nil
    }

    /// The event's name: the only key of the "event" object (e.g. "create").
    static func eventType(_ b: UnsafeBufferPointer<UInt8>) -> String? {
        guard let i = find(b, eventKey) else { return nil }
        var j = i + eventKey.count
        let s = j
        while j < b.count && b[j] != 0x22 { j += 1 }
        guard j < b.count, j > s, j - s < 40 else { return nil }
        return String(decoding: UnsafeBufferPointer(rebasing: b[s..<j]), as: UTF8.self)
    }

    static func eventType(_ line: String) -> String? {
        var a = Array(line.utf8)
        return a.withUnsafeMutableBufferPointer { eventType(UnsafeBufferPointer($0)) }
    }

    static func compact(line: String, now: Double = 0) -> Event? {
        guard let type = eventType(line), let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        return compact(obj, type: type, now: now)
    }

    static func compact(_ obj: [String: Any], type: String, now: Double) -> Event? {
        guard let event = (obj["event"] as? [String: Any])?[type] as? [String: Any] else { return nil }
        var proc = obj["process"] as? [String: Any] ?? [:]
        var op = type, path = "", path2 = ""
        func file(_ v: Any?) -> String { ((v as? [String: Any])?["path"] as? String) ?? "" }
        func dest(_ e: [String: Any]) -> String {
            guard let d = e["destination"] as? [String: Any] else { return "" }
            if let ex = d["existing_file"] { return file(ex) }
            if let np = d["new_path"] as? [String: Any] {
                let dir = file(np["dir"]), name = np["filename"] as? String ?? ""
                return dir.isEmpty || name.isEmpty ? "" : (dir.hasSuffix("/") ? dir + name : dir + "/" + name)
            }
            return ""
        }
        func join(_ dir: Any?, _ name: Any?) -> String {
            let d = file(dir), n = name as? String ?? ""
            return d.isEmpty || n.isEmpty ? "" : (d.hasSuffix("/") ? d + n : d + "/" + n)
        }
        switch type {
        case "create": op = "create"; path = dest(event)
        case "rename": path = dest(event); path2 = file(event["source"])
        case "unlink": path = file(event["target"])
        case "close": op = "write"; path = file(event["target"])
        case "write", "truncate", "setmode", "setowner", "setextattr", "deleteextattr", "utimes": path = file(event["target"])
        case "link": path = join(event["target_dir"], event["target_filename"]); path2 = file(event["source"])
        case "clone": op = "clonefile"; path = join(event["target_dir"], event["target_name"]); path2 = file(event["source"])
        case "copyfile":
            path = file(event["target_file"])
            if path.isEmpty { path = join(event["target_dir"], event["target_name"]) }
            path2 = file(event["source"])
        case "exchangedata": path = file(event["file1"]); path2 = file(event["file2"])
        case "fork":
            guard let child = event["child"] as? [String: Any] else { return nil }
            proc = child
        case "exec":
            if let target = event["target"] as? [String: Any] { proc = target }
            path = file(proc["executable"])
            path2 = file(event["script"])
        case "exit": break
        case "btm_launch_item_add", "btm_launch_item_remove":
            op = type == "btm_launch_item_add" ? "btm_add" : "btm_remove"
            if let inst = event["instigator"] as? [String: Any] { proc = inst }
            let item = event["item"] as? [String: Any] ?? [:]
            let url = item["item_url"] as? String ?? ""
            path = url.hasPrefix("file://") ? (URL(string: url)?.path ?? url) : url
            path2 = event["executable_path"] as? String ?? ""
        case "mount", "unmount":
            let st = event["statfs"] as? [String: Any] ?? [:]
            path = st["f_mntonname"] as? String ?? ""
            path2 = st["f_mntfromname"] as? String ?? ""
        default: return nil
        }
        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        let token = proc["audit_token"] as? [String: Any] ?? [:]
        let resp = proc["responsible_audit_token"] as? [String: Any] ?? [:]
        return Event(time: now, pid: int(token["pid"]), ppid: int(proc["ppid"]), originalPpid: int(proc["original_ppid"]),
                     responsiblePid: int(resp["pid"]), exe: file(proc["executable"]), signingID: proc["signing_id"] as? String ?? "",
                     teamID: proc["team_id"] as? String ?? "", platform: (proc["is_platform_binary"] as? NSNumber)?.boolValue ?? false,
                     op: op, path: path, path2: path2, uid: int(token["euid"]))
    }
}
