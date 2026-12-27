import Foundation
import Darwin
import LighthouseKit

/// One of Lighthouse's own processes.
struct SelfProcess: Identifiable, Sendable, Equatable {
    enum Kind: Int, Sendable { case app, service, tool }
    var id: Int32 { pid }
    let pid: Int32
    var name: String
    var feature: SelfFeature
    var kind: Kind
    var isRoot: Bool
    var measured = false
    var cpu: Double = 0           // % of one core
    var memory: UInt64 = 0
    var gpu: Double = 0
    var netIn: Double = 0
    var netOut: Double = 0
    var disk: Double = 0          // bytes/s read + write
    var power: Double = 0         // mW
    var threads = 0
}

/// What one feature (or all of Lighthouse) costs right now. nil = cannot be measured for it on its own.
struct SelfReading: Sendable, Equatable {
    var cpu: Double = 0
    var memory: UInt64?
    var gpu: Double?
    var netIn: Double = 0
    var netOut: Double = 0
    var disk: Double?
    var power: Double?
    /// Energy split from the app's total by CPU share (in-app features).
    var powerEstimated = false
    var pids: [Int32] = []

    init() {}
    init(process p: SelfProcess) { add(p) }

    mutating func add(_ p: SelfProcess) {
        cpu += p.cpu
        memory = (memory ?? 0) + p.memory
        gpu = min(100, (gpu ?? 0) + p.gpu)
        netIn += p.netIn
        netOut += p.netOut
        disk = (disk ?? 0) + p.disk
        power = (power ?? 0) + p.power
        pids.append(p.pid)
    }
}

struct SelfSnapshot: Sendable {
    var time = Date()
    var processes: [SelfProcess] = []
    var features: [SelfFeature: SelfReading] = [:]
    var total = SelfReading()
}

/// Inputs gathered on the main actor for one pass.
struct SelfSampleInput: Sendable {
    /// Traffic per pid (bytes/s in, out).
    var netByPid: [Int32: (Double, Double)] = [:]
    /// The app's own traffic split by feature (from the remote host of each flow).
    var appNet: [SelfFeature: (Double, Double)] = [:]
    /// Who uses fs_usage right now.
    var fsUsageOwner: SelfFeature = .helper
    var readGPU = true
}

/// Finds and measures Lighthouse's own processes and splits the app's CPU between its features. Use from one serial queue.
final class SelfSampler: @unchecked Sendable {
    /// `owner`: the process macOS holds responsible for it, when another one (e.g. the lab's virtual machine service).
    private struct Known { var start: TimeInterval; var feature: SelfFeature?; var name: String; var kind: SelfProcess.Kind; var owner: Int32? = nil }
    private var known: [Int32: Known] = [:]
    private var prev: [Int32: (ProcCounters, TimeInterval)] = [:]
    private var prevPS: [Int32: (Double, TimeInterval)] = [:]
    private var prevGPU: [Int32: (UInt64, TimeInterval)] = [:]
    private var prevThreads: [UInt64: UInt64] = [:]
    private var prevMeter: [String: UInt64] = [:]
    private var prevMeterMain: UInt64 = 0
    private var prevAppCPU: (UInt64, TimeInterval)?
    private var lastPS = Date.distantPast
    private var psCache: [Int32: (Double, UInt64)] = [:]
    private let me = getpid()
    private let bundle = Bundle.main.bundlePath

    struct Raw: Sendable {
        var procs: [(KProcEntry, SelfFeature, String, SelfProcess.Kind)]
        var direct: [Int32: ProcCounters]
        var restricted: [Int32]
        /// When `direct`, the app's threads and the meters were read (all at the same moment, so their windows match).
        var time: TimeInterval
        var threads: [OwnThreads.Sample]
        var meter: (totals: [String: UInt64], onMain: UInt64)
    }

    /// Small tools the app starts, by the feature they work for.
    private static let toolFeature: [String: SelfFeature] = [
        "nettop": .network, "scutil": .network, "networksetup": .network, "ipconfig": .network, "route": .network,
        "ping": .network, "traceroute": .network, "dig": .network, "nslookup": .network, "curl": .network,
        "wdutil": .network, "airport": .network, "netstat": .network, "arp": .network, "ifconfig": .network,
        "ps": .processes, "taskpolicy": .processes, "renice": .processes, "eslogger": .installs,
        "system_profiler": .devices, "ioreg": .devices, "pmset": .system,
        "csrutil": .security, "spctl": .security, "fdesetup": .security, "profiles": .security, "codesign": .security,
        "sfltool": .installs, "pkgutil": .installs, "afplay": .mixer, "mdls": .storage, "mdfind": .storage, "tmutil": .installs,
        "ditto": .installs, "mount_apfs": .installs, "umount": .installs,
        "pfctl": .helper, "dnctl": .helper, "osascript": .helper,
    ]

    /// Step 1: which processes are ours, and the counters that need no privileges.
    func collect(fsUsageOwner: SelfFeature) -> Raw {
        let entries = KProcEntry.all().filter { !$0.isZombie }
        var mine: [Int32: (SelfFeature, String, SelfProcess.Kind)] = [:]
        var alive = Set<Int32>()
        for e in entries {
            alive.insert(e.pid)
            let start = e.startTime.timeIntervalSince1970
            if let k = known[e.pid], abs(k.start - start) < 1 {
                if let f = k.feature, k.kind != .tool { mine[e.pid] = (f, k.name, k.kind) }
                continue
            }
            var feature: SelfFeature?
            var name = e.comm
            var kind = SelfProcess.Kind.service
            if e.pid == me {
                feature = .interface; name = "Lighthouse"; kind = .app
            } else if let path = Self.path(e.pid) {
                if path == WT.helperInstallPath { feature = .helper; name = "io.lighthouse.helper" }
                else if path == DPI.installPath { feature = .dpi; name = "io.lighthouse.dpi" }
                else if path.contains("/Lighthouse Replay.app/") { feature = .replay; name = "Lighthouse Replay" }
                else if path.contains("/Lighthouse Connect.app/") { feature = .connect; name = "Lighthouse Connect" }
                else if path.hasSuffix("/lighthouse-mcp") { feature = .ai; name = "lighthouse-mcp" }
                else if path.contains("/Lighthouse Lab.app/") { feature = .lab; name = "Lighthouse Lab" }
                else if path.hasSuffix("/.build/lighthouse-worker"), e.ppid == me {
                    feature = .modules
                    name = ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent.components(separatedBy: "/").last ?? "module"
                }
                else { name = (path as NSString).lastPathComponent }   // comm is cut at 16 letters
            }
            // Fixed when the process starts, so asked once per process.
            let owner = feature == nil ? Self.responsible(e.pid).flatMap { $0 != e.pid && $0 > 1 ? $0 : nil } : nil
            known[e.pid] = Known(start: start, feature: feature, name: name, kind: kind, owner: owner)
            if let feature { mine[e.pid] = (feature, name, kind) }
        }
        // Tools started by any of ours (and what those start), two levels deep; also processes macOS starts on behalf
        // of ours (the lab's virtual machine runs in Apple's Virtualization service, a child of launchd).
        let byPid = Dictionary(entries.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        for _ in 0..<2 {
            for e in entries where mine[e.pid] == nil {
                guard let parent = mine[e.ppid] ?? known[e.pid]?.owner.flatMap({ mine[$0] }) else { continue }
                let f: SelfFeature
                if e.comm == "fs_usage" { f = fsUsageOwner }
                else if let t = Self.toolFeature[e.comm] { f = t }
                else { f = parent.2 == .app ? .other : parent.0 }
                let name = e.comm.hasPrefix("com.apple.Virtua") ? String(localized: "Virtual machine") : (known[e.pid]?.name ?? e.comm)
                mine[e.pid] = (f, name, .tool)
                known[e.pid] = Known(start: e.startTime.timeIntervalSince1970, feature: f, name: name, kind: .tool, owner: known[e.pid]?.owner)
            }
        }
        known = known.filter { alive.contains($0.key) }
        var procs: [(KProcEntry, SelfFeature, String, SelfProcess.Kind)] = []
        var direct: [Int32: ProcCounters] = [:]
        var restricted: [Int32] = []
        for (pid, m) in mine {
            guard let e = byPid[pid] else { continue }
            procs.append((e, m.0, m.1, m.2))
            if pid != me, let c = ProcCounters.read(pid: pid) { direct[pid] = c } else if pid != me { restricted.append(pid) }
        }
        // The app's own counters, threads and meters last and together.
        let time = Date().timeIntervalSince1970
        if let c = ProcCounters.read(pid: me) { direct[me] = c }
        let threads = OwnThreads.sample()
        let meter = SelfMeter.snapshot()
        return Raw(procs: procs, direct: direct, restricted: restricted, time: time, threads: threads, meter: meter)
    }

    private typealias RespFn = @convention(c) (Int32) -> Int32
    private static let respFn: RespFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: RespFn.self) }

    private static func responsible(_ pid: Int32) -> Int32? {
        guard let f = respFn else { return nil }
        let r = f(pid)
        return r > 0 ? r : nil
    }

    private static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    /// Step 2: rates, the app split between its features, and the sums.
    /// `helperAt`: when the helper's counters were read (they arrive a moment after `raw`).
    func compute(_ raw: Raw, helper: [Int32: ProcCounters]?, helperAt: TimeInterval, input: SelfSampleInput) -> SelfSnapshot {
        let now = raw.time
        if helper == nil, !raw.restricted.isEmpty, Date().timeIntervalSince(lastPS) > 5 {
            psCache = ProcessSampler.readPS()
            lastPS = Date()
        }
        let gpuTimes = input.readGPU ? SystemSampler.gpuTimeByPid() : [:]
        var out: [SelfProcess] = []
        var alive = Set<Int32>()
        var appProc: SelfProcess?
        for (e, feature, name, kind) in raw.procs {
            alive.insert(e.pid)
            var p = SelfProcess(pid: e.pid, name: name, feature: feature, kind: kind, isRoot: e.uid == 0)
            if let c = raw.direct[e.pid] ?? helper?[e.pid] {
                // Each counter's rate over the time between its own reads.
                let now = raw.direct[e.pid] != nil ? raw.time : helperAt
                p.measured = true
                p.memory = c.footprint
                p.threads = Int(c.threads)
                if let (o, t) = prev[e.pid], c.cpuNanos >= o.cpuNanos {
                    let dt = max(0.05, now - t)
                    p.cpu = Double(c.cpuNanos - o.cpuNanos) / 1e9 / dt * 100
                    let dr = c.diskRead >= o.diskRead ? c.diskRead - o.diskRead : 0
                    let dw = c.diskWrite >= o.diskWrite ? c.diskWrite - o.diskWrite : 0
                    p.disk = Double(dr + dw) / dt
                    p.power = c.energyNJ >= o.energyNJ ? Double(c.energyNJ - o.energyNJ) / dt / 1e6 : 0
                }
                prev[e.pid] = (c, now)
            } else if let ps = psCache[e.pid] {
                p.measured = true
                p.memory = ps.1
                if let (o, t) = prevPS[e.pid], ps.0 >= o, now - t > 0.5 { p.cpu = (ps.0 - o) / (now - t) * 100 }
                if prevPS[e.pid].map({ now - $0.1 > 4 }) ?? true { prevPS[e.pid] = (ps.0, now) }
            }
            if let g = gpuTimes[e.pid] {
                if let (o, t) = prevGPU[e.pid], g >= o { p.gpu = min(100, Double(g - o) / 1e9 / max(0.05, now - t) * 100) }
                prevGPU[e.pid] = (g, now)
            }
            // The DPI relay carries other apps' connections: that traffic is theirs, not Lighthouse's, and its own few
            // bytes (DoH, checks) cannot be told apart from it, so nothing of it is shown here.
            if feature != .dpi, let n = input.netByPid[e.pid] { p.netIn = n.0; p.netOut = n.1 }
            if kind == .app { appProc = p } else { out.append(p) }
        }
        prev = prev.filter { alive.contains($0.key) }
        prevPS = prevPS.filter { alive.contains($0.key) }
        prevGPU = prevGPU.filter { alive.contains($0.key) }

        var features: [SelfFeature: SelfReading] = [:]
        var total = SelfReading()
        for p in out {
            features[p.feature, default: SelfReading()].add(p)
            total.add(p)
        }
        if let app = appProc {
            total.add(app)
            splitApp(app, input: (input, raw.threads, raw.meter), into: &features, now: now)
            out.insert(app, at: 0)
        }
        out.sort { ($0.kind.rawValue, -$0.cpu) < ($1.kind.rawValue, -$1.cpu) }
        return SelfSnapshot(time: Date(), processes: out, features: features, total: total)
    }

    /// Splits the app process: main thread → interface, Core Audio threads → mixer, measured blocks → their feature,
    /// the rest → other. Memory and disk stay with the app as a whole (shared, cannot be split honestly).
    private func splitApp(_ app: SelfProcess, input all: (SelfSampleInput, [OwnThreads.Sample], (totals: [String: UInt64], onMain: UInt64)), into features: inout [SelfFeature: SelfReading], now: TimeInterval) {
        let (input, threads, meter) = all
        let dt: Double
        if let p = prevAppCPU { dt = max(0.05, now - p.1) } else { dt = 1 }
        let had = prevAppCPU != nil
        prevAppCPU = (0, now)
        var mainNS: UInt64 = 0, audioNS: UInt64 = 0
        var seen: [UInt64: UInt64] = [:]
        for t in threads {
            seen[t.id] = t.cpuNanos
            guard let o = prevThreads[t.id], t.cpuNanos >= o else { continue }
            let d = t.cpuNanos - o
            if t.isMain { mainNS += d }
            else if t.name.contains("com.apple.audio") || t.name.contains("IOThread") { audioNS += d }
        }
        prevThreads = seen
        var meterNS: [SelfFeature: UInt64] = [:]
        for (k, v) in meter.totals {
            let d = v &- (prevMeter[k] ?? 0)
            if let f = SelfFeature(rawValue: k) ?? (k.hasPrefix("module.") ? .modules : nil), d < UInt64(dt * 64e9) { meterNS[f, default: 0] += d }
        }
        let mainMeasured = meter.onMain &- prevMeterMain
        prevMeter = meter.totals
        prevMeterMain = meter.onMain
        guard had else { return }

        func pct(_ ns: UInt64) -> Double { Double(ns) / 1e9 / dt * 100 }
        var cpu: [SelfFeature: Double] = [:]
        for (f, ns) in meterNS { cpu[f, default: 0] += pct(ns) }
        cpu[.interface, default: 0] += pct(mainNS > mainMeasured ? mainNS - mainMeasured : 0)
        cpu[.mixer, default: 0] += pct(audioNS)
        let attributed = cpu.values.reduce(0, +)
        // Never more than the process really used (clock reads at slightly different moments).
        if attributed > app.cpu, attributed > 0 {
            let f = app.cpu / attributed
            for k in cpu.keys { cpu[k]! *= f }
        } else {
            cpu[.other, default: 0] += app.cpu - attributed
        }
        let appCPU = max(app.cpu, 0.0001)
        for (f, c) in cpu where c > 0 {
            var r = features[f] ?? SelfReading()
            r.cpu += c
            if app.power > 0 {
                r.power = (r.power ?? 0) + app.power * c / appCPU
                r.powerEstimated = r.memory == nil
            }
            if r.pids.isEmpty || !r.pids.contains(app.pid) { r.pids.append(app.pid) }
            features[f] = r
        }
        // The window is drawn with the GPU.
        if app.gpu > 0 { features[.interface, default: SelfReading()].gpu = (features[.interface]?.gpu ?? 0) + app.gpu }
        for (f, n) in input.appNet {
            var r = features[f] ?? SelfReading()
            r.netIn += n.0; r.netOut += n.1
            features[f] = r
        }
    }
}
