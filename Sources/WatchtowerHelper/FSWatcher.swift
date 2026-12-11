import Foundation
import Darwin
import WatchtowerKit

/// Streams file-system activity from `fs_usage` (root only). At most 400 events per second are sent,
/// changes (writes, renames, deletions) first.
final class FSWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "wt.fs", qos: .utility)
    private var process: Process?
    private var stdinPipe: Pipe?
    private var buffer = Data()
    private var important: [JSONValue] = []
    private var other: [JSONValue] = []
    private var pidByName: [String: Int32] = [:]
    private var namesAt = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var running = false
    private var dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970

    var onEvents: (([JSONValue]) -> Void)?

    var isRunning: Bool { queue.sync { running } }

    func start() {
        queue.async {
            guard !self.running else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/fs_usage")
            p.arguments = ["-w", "-f", "filesys", "-e", "\(getpid())"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            // A pipe that never delivers data (not /dev/null, which reads as "ready" forever) so a tool that polls
            // stdin for key presses stays idle.
            let input = Pipe()
            p.standardInput = input
            self.stdinPipe = input
            out.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                self?.queue.async { self?.consume(d) }
            }
            p.terminationHandler = { [weak self] ended in
                self?.queue.async {
                    guard let self, self.process === ended else { return }
                    self.process = nil
                    self.running = false
                    self.timer?.cancel()
                    self.timer = nil
                    Log.write("fs_usage exited (\(ended.terminationStatus))")
                }
            }
            do {
                try p.run()
            } catch {
                Log.write("fs_usage could not start: \(error)")
                return
            }
            self.process = p
            self.running = true
            self.dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1, repeating: 1)
            t.setEventHandler { [weak self] in self?.flush() }
            t.resume()
            self.timer = t
            Log.write("fs_usage started")
        }
    }

    func stop() {
        queue.sync {
            guard let p = process else { return }
            process = nil
            running = false
            timer?.cancel()
            timer = nil
            p.terminate()
            stdinPipe = nil
            buffer.removeAll()
            important.removeAll()
            other.removeAll()
            Log.write("fs_usage stopped")
        }
    }

    private func consume(_ d: Data) {
        guard running else { return }
        buffer.append(d)
        guard let nl = buffer.lastIndex(of: 0x0A) else {
            if buffer.count > 2_000_000 { buffer.removeAll() }
            return
        }
        let text = String(decoding: buffer[buffer.startIndex...nl], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex...nl)
        refreshNames()
        for line in text.split(separator: "\n") {
            guard let e = FSUsageParser.parse(line, dayStart: dayStart) else { continue }
            let pid = pidByName[e.process] ?? pidByName[String(e.process.prefix(16))] ?? 0
            let ev: JSONValue = [.num(e.time), .num(pid), .string(e.process), .string(e.op), .string(e.path), .num(Double(e.bytes))]
            if FSUsageParser.isImportant(e.op) {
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
        guard !important.isEmpty || !other.isEmpty else { return }
        var out = Array(important.prefix(400))
        if out.count < 400 { out.append(contentsOf: other.prefix(400 - out.count)) }
        important.removeAll(keepingCapacity: true)
        other.removeAll(keepingCapacity: true)
        out.sort { ($0[0]?.doubleValue ?? 0) < ($1[0]?.doubleValue ?? 0) }
        onEvents?(out)
    }
}
