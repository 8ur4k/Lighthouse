import Foundation
import Darwin
import LighthouseKit

/// Streams file-system activity from `fs_usage` (root only). At most 400 events per second are sent (more in focused
/// mode), changes (writes, renames, deletions) first.
///
/// fs_usage can print far more than can be parsed (unfocused it traces every process of the Mac). The reader therefore
/// never queues work per chunk: chunks collect in one bounded inbox (at most 4 MB; older text is dropped) and one drain
/// runs at a time. Stopping does not wait behind that work. Helper 6 queued a parse per chunk; it fell minutes behind,
/// grew to 600 MB and a "stop" waited in the same queue, so fs_usage kept running after the app turned it off.
final class FSWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "wt.fs", qos: .utility)
    private let lock = NSLock()
    // Guarded by `lock`
    private var process: Process?
    private var stdinPipe: Pipe?
    private var running = false
    private var generation = 0
    private var inbox = Data()
    private var drainScheduled = false
    private var droppedBytes = 0
    private var config = Focus()

    // Used on `queue`
    private var buffer = Data()
    private var important: [JSONValue] = []
    private var other: [JSONValue] = []
    private var focused: [JSONValue] = []
    private var pidByName: [String: Int32] = [:]
    private var namesAt = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970

    private static let inboxLimit = 4_000_000

    /// Focused mode (install detective, helper 7): noisy system processes are left out of the trace itself, paths
    /// under `drop` are discarded and paths under `focus` are sent first with a higher cap, so an installer's writes
    /// are not lost among thousands of kernel/Spotlight writes a second.
    struct Focus: Equatable {
        var exclude: [String] = []
        var drop: [String] = []
        var focus: [String] = []
        var cap = 400
    }

    /// Processes that can be left out of a focused trace (names only from this list, never from the client).
    static let excludable: Set<String> = ["kernel_task", "mds", "mds_stores", "mdworker", "mdworker_shared", "fseventsd", "corespotlightd",
                                          "Spotlight", "logd", "powerlogHelperd", "spindump", "WindowServer", "bird", "cloudd",
                                          "photoanalysisd", "mediaanalysisd", "suggestd", "knowledge-agent", "biomesyncd", "BiomeAgent",
                                          "duetexpertd", "triald", "searchpartyd", "symptomsd", "trustd", "syspolicyd", "XProtect",
                                          "XprotectService", "analyticsd", "coreduetd", "contextstored", "parsecd", "remindd", "dasd", "lsd"]

    var onEvents: (([JSONValue]) -> Void)?
    /// Selftest: a stand-in for fs_usage (a command that floods sample lines).
    var testCommand: (String, [String])?

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Applies a focus (nil = the plain full stream); restarts fs_usage when the excluded processes change.
    func configure(_ f: Focus?) {
        let next = f ?? Focus()
        lock.lock()
        let restart = running && next.exclude != config.exclude
        config = next
        lock.unlock()
        if restart { stop(); start() }
    }

    func start() {
        if testCommand == nil { Self.killStrays() }
        lock.lock()
        guard !running else { lock.unlock(); return }
        generation += 1
        let gen = generation
        let exclude = config.exclude.filter { Self.excludable.contains($0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: testCommand?.0 ?? "/usr/bin/fs_usage")
        p.arguments = testCommand?.1 ?? (["-w", "-f", "filesys", "-e", "\(getpid())"] + exclude)
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        // A pipe that never delivers data (not /dev/null, which reads as "ready" forever) so a tool that polls
        // stdin for key presses stays idle.
        let input = Pipe()
        p.standardInput = input
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.receive(d, gen: gen)
        }
        p.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.lock.lock()
            let current = self.process === ended
            if current { self.process = nil; self.running = false; self.stdinPipe = nil }
            self.lock.unlock()
            if current {
                self.queue.async { self.timer?.cancel(); self.timer = nil }
                Log.write("fs_usage exited (\(ended.terminationStatus))")
            }
        }
        do {
            try p.run()
        } catch {
            lock.unlock()
            Log.write("fs_usage could not start: \(error)")
            return
        }
        process = p
        stdinPipe = input
        running = true
        inbox.removeAll()
        droppedBytes = 0
        lock.unlock()
        queue.async {
            self.buffer.removeAll()
            self.important.removeAll()
            self.other.removeAll()
            self.focused.removeAll()
            self.dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
            self.timer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.flush() }
            t.resume()
            self.timer = t
        }
        Log.write("fs_usage started" + (exclude.isEmpty ? "" : " (focused, \(exclude.count) processes left out)"))
    }

    /// Stops at once (never waits for the parser).
    func stop() {
        lock.lock()
        guard let p = process else { lock.unlock(); return }
        process = nil
        running = false
        generation += 1
        stdinPipe = nil
        inbox.removeAll()
        let dropped = droppedBytes
        lock.unlock()
        // Keep reading (and dropping) until it is gone: with nobody reading, fs_usage blocks on a full pipe and never
        // gets to its SIGTERM handler. Helper 7 (build 3) left one running like that for good: it kept the kernel trace
        // busy, so every later fs_usage exited at once (status 1) and recordings had no process names.
        let reader = (p.standardOutput as? Pipe)?.fileHandleForReading
        reader?.readabilityHandler = { h in if h.availableData.isEmpty { h.readabilityHandler = nil } }
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if p.isRunning {
                kill(pid, SIGKILL)
                Log.write("fs_usage did not stop; killed")
            }
        }
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.buffer.removeAll()
            self.important.removeAll()
            self.other.removeAll()
            self.focused.removeAll()
        }
        Log.write("fs_usage stopped" + (dropped > 0 ? " (\(dropped / 1_000_000) MB of output skipped while busy)" : ""))
    }

    /// fs_usage processes this helper started earlier and lost track of (they hold the kernel trace).
    static func killStrays() {
        let me = getpid()
        for pid in ProcKit.allPids() where pid > 1 && pid != me {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid == UInt32(me),
                  ProcKit.path(of: pid) == "/usr/bin/fs_usage" else { continue }
            kill(pid, SIGKILL)
            Log.write("killed a leftover fs_usage (\(pid))")
        }
    }

    /// Reader thread: collect into the bounded inbox; one drain at a time.
    private func receive(_ d: Data, gen: Int) {
        lock.lock()
        guard running, gen == generation else { lock.unlock(); return }
        if inbox.count + d.count > Self.inboxLimit {
            droppedBytes += inbox.count
            inbox.removeAll(keepingCapacity: true)
            inbox.append(0x0A)   // the next text starts mid-line: the drain skips to its first newline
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

    private func consume(_ d: Data, _ cfg: Focus) {
        buffer.append(d)
        guard let nl = buffer.lastIndex(of: 0x0A) else {
            if buffer.count > 2_000_000 { buffer.removeAll() }
            return
        }
        let chunk = buffer[buffer.startIndex...nl]
        // Focused: only changes count, and most of the text is reads, stats and closes. Picking the change lines from
        // the bytes first keeps up with fs_usage (10+ MB/s during an install); decoding all of it dropped hundreds of MB.
        let lines: [Substring] = cfg.focus.isEmpty
            ? String(decoding: chunk, as: UTF8.self).split(separator: "\n")
            : FSUsageParser.changeLines(chunk).map { Substring($0) }
        buffer.removeSubrange(buffer.startIndex...nl)
        refreshNames()
        for line in lines {
            guard let e = FSUsageParser.parse(line, dayStart: dayStart) else { continue }
            let changes = FSUsageParser.isImportant(e.op)
            if !cfg.focus.isEmpty && !changes { continue }   // focused: only changes matter
            if !cfg.drop.isEmpty && cfg.drop.contains(where: { e.path.hasPrefix($0) }) { continue }
            let pid = pidByName[e.process] ?? pidByName[String(e.process.prefix(16))] ?? 0
            let ev: JSONValue = [.num(e.time), .num(pid), .string(e.process), .string(e.op), .string(e.path), .num(Double(e.bytes))]
            if !cfg.focus.isEmpty && cfg.focus.contains(where: { e.path.hasPrefix($0) }) {
                if focused.count < 6000 { focused.append(ev) }
            } else if changes {
                if important.count < 800 { important.append(ev) }
            } else if other.count < 800 {
                other.append(ev)
            }
        }
    }

    private func refreshNames() {
        guard Date().timeIntervalSince(namesAt) > 5 else { return }
        namesAt = Date()
        dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        var map: [String: Int32] = [:]
        for pid in ProcKit.allPids() where pid > 0 {
            guard let name = ProcKit.shortName(of: pid), !name.isEmpty else { continue }
            map[name] = pid
            let short = String(name.prefix(16))
            if map[short] == nil { map[short] = pid }
        }
        pidByName = map
    }

    private func flush() {
        guard !important.isEmpty || !other.isEmpty || !focused.isEmpty else { return }
        lock.lock()
        let cfg = config
        lock.unlock()
        let cap = max(400, min(cfg.cap, 5000))
        var out = Array(focused.prefix(cap))
        if out.count < cap { out.append(contentsOf: important.prefix(min(400, cap - out.count))) }
        if out.count < cap && cfg.focus.isEmpty { out.append(contentsOf: other.prefix(min(400, cap - out.count))) }
        focused.removeAll(keepingCapacity: true)
        important.removeAll(keepingCapacity: true)
        other.removeAll(keepingCapacity: true)
        out.sort { ($0[0]?.doubleValue ?? 0) < ($1[0]?.doubleValue ?? 0) }
        onEvents?(out)
    }
}
