import Foundation
import LighthouseKit
import Darwin

struct ProcStat: Identifiable, Sendable {
    enum Source: String, Sendable { case direct, helper, ps, none }
    var id: Int32 { pid }
    let pid: Int32
    var ppid: Int32
    var uid: uid_t
    var user: String
    var identity: ProcIdentity
    var startTime: Date
    var cpu: Double = 0
    var cpuTime: Double = 0
    var memory: UInt64 = 0
    var resident: UInt64 = 0
    var threads: Int = 0
    var diskReadRate: Double = 0
    var diskWriteRate: Double = 0
    var diskRead: UInt64 = 0
    var diskWrite: UInt64 = 0
    var power: Double = 0        // milliwatts (from the energy the kernel attributes to the process)
    var wakeups: Double = 0      // per second
    var gpu: Double = 0          // percent of GPU time
    var netInRate: Double = 0
    var netOutRate: Double = 0
    var isTranslated = false
    var isStopped = false
    var source: Source = .none

    var name: String { identity.displayName }
    var isRestricted: Bool { source == .none }
}

struct AppGroup: Identifiable, Sendable {
    let id: String
    var name: String
    var path: String?
    var bundleID: String?
    var pids: [Int32] = []
    var cpu: Double = 0
    var gpu: Double = 0
    var power: Double = 0
    var wakeups: Double = 0
    var memory: UInt64 = 0
    var threads = 0
    var diskReadRate: Double = 0
    var diskWriteRate: Double = 0
    var netInRate: Double = 0
    var netOutRate: Double = 0
    var isApple = false
    var isTranslated = false
    var restrictedCount = 0
    var startTime: Date?
    var processCount: Int { pids.count }
}

/// Computes per-process rates from cumulative counters. Use from a single serial queue.
final class ProcessSampler: @unchecked Sendable {
    private struct Prev { var counters: ProcCounters; var time: TimeInterval; var start: TimeInterval }
    private var prev: [Int32: Prev] = [:]
    private var prevPS: [Int32: (cpuSec: Double, time: TimeInterval)] = [:]
    private var prevGPU: [Int32: (UInt64, TimeInterval)] = [:]
    private var userNames: [uid_t: String] = [:]
    private let myUID = getuid()

    struct RawPass: Sendable {
        var entries: [KProcEntry]
        var direct: [Int32: ProcCounters]
        var restricted: [Int32]
    }

    /// Step 1: read everything that does not need privileges.
    func collect() -> RawPass {
        let entries = KProcEntry.all().filter { !$0.isZombie }
        var direct: [Int32: ProcCounters] = [:]
        var restricted: [Int32] = []
        for e in entries {
            if let c = ProcCounters.read(pid: e.pid) { direct[e.pid] = c } else { restricted.append(e.pid) }
        }
        return RawPass(entries: entries, direct: direct, restricted: restricted)
    }

    /// Step 2: combine with helper counters (root processes) or `ps` as a fallback.
    func compute(_ raw: RawPass, helperCounters: [Int32: ProcCounters]?) -> [ProcStat] {
        let now = Date().timeIntervalSince1970
        var psData: [Int32: (Double, UInt64)] = [:]
        let needPS = helperCounters == nil && !raw.restricted.isEmpty
        if needPS { psData = ProcessSampler.readPS() }
        let gpuTimes = SystemSampler.gpuTimeByPid()

        var out: [ProcStat] = []
        out.reserveCapacity(raw.entries.count)
        var alive = Set<Int32>()
        for e in raw.entries {
            alive.insert(e.pid)
            let identity = IdentityCache.shared.identity(pid: e.pid, startTime: e.startTime, comm: e.comm)
            var st = ProcStat(pid: e.pid, ppid: e.ppid, uid: e.uid, user: userName(e.uid), identity: identity, startTime: e.startTime)
            st.isTranslated = e.isTranslated
            st.isStopped = e.isStopped
            let startKey = e.startTime.timeIntervalSince1970
            if let c = raw.direct[e.pid] ?? helperCounters?[e.pid] {
                st.source = raw.direct[e.pid] != nil ? .direct : .helper
                st.memory = c.footprint
                st.resident = c.resident
                st.threads = Int(c.threads)
                st.diskRead = c.diskRead
                st.diskWrite = c.diskWrite
                st.cpuTime = Double(c.cpuNanos) / 1e9
                if let p = prev[e.pid], abs(p.start - startKey) < 1 {
                    let dt = max(0.05, now - p.time)
                    st.cpu = max(0, Double(c.cpuNanos &- p.counters.cpuNanos) / 1e9 / dt * 100)
                    if c.cpuNanos < p.counters.cpuNanos { st.cpu = 0 }
                    st.diskReadRate = c.diskRead >= p.counters.diskRead ? Double(c.diskRead - p.counters.diskRead) / dt : 0
                    st.diskWriteRate = c.diskWrite >= p.counters.diskWrite ? Double(c.diskWrite - p.counters.diskWrite) / dt : 0
                    st.power = c.energyNJ >= p.counters.energyNJ ? Double(c.energyNJ - p.counters.energyNJ) / dt / 1e6 : 0
                    st.wakeups = c.wakeups >= p.counters.wakeups ? Double(c.wakeups - p.counters.wakeups) / dt : 0
                }
                prev[e.pid] = Prev(counters: c, time: now, start: startKey)
            } else if let ps = psData[e.pid] {
                st.source = .ps
                st.resident = ps.1
                st.memory = ps.1
                st.cpuTime = ps.0
                if let p = prevPS[e.pid] {
                    let dt = max(0.05, now - p.time)
                    st.cpu = max(0, (ps.0 - p.cpuSec) / dt * 100)
                }
                prevPS[e.pid] = (ps.0, now)
            }
            if let g = gpuTimes[e.pid] {
                if let p = prevGPU[e.pid], g >= p.0 {
                    let dt = max(0.05, now - p.1)
                    st.gpu = min(100, Double(g - p.0) / 1e9 / dt * 100)
                }
                prevGPU[e.pid] = (g, now)
            }
            out.append(st)
        }
        prev = prev.filter { alive.contains($0.key) }
        prevPS = prevPS.filter { alive.contains($0.key) }
        prevGPU = prevGPU.filter { alive.contains($0.key) }
        IdentityCache.shared.retain(pids: alive)
        return out
    }

    private func userName(_ uid: uid_t) -> String {
        if let n = userNames[uid] { return n }
        var name = "\(uid)"
        if let pw = getpwuid(uid) { name = String(cString: pw.pointee.pw_name) }
        userNames[uid] = name
        return name
    }

    /// `ps` can read CPU time and RSS of every process (it carries a system entitlement).
    static func readPS() -> [Int32: (Double, UInt64)] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,time=,rss="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [:] }
        OwnChildren.add(p.processIdentifier)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var out: [Int32: (Double, UInt64)] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, let pid = Int32(f[0]) else { continue }
            out[pid] = (parseCPUTime(String(f[1])), (UInt64(f[2]) ?? 0) * 1024)
        }
        return out
    }

    /// Parses ps TIME values: "1:02.33", "12:03:04", "2-01:02:03".
    static func parseCPUTime(_ s: String) -> Double {
        var days = 0.0
        var rest = s
        if let dash = s.firstIndex(of: "-") {
            days = Double(s[..<dash]) ?? 0
            rest = String(s[s.index(after: dash)...])
        }
        let parts = rest.split(separator: ":").map { Double($0) ?? 0 }
        var secs = 0.0
        for p in parts { secs = secs * 60 + p }
        return days * 86400 + secs
    }

    /// Groups processes into apps (helpers and XPC services fold into their app bundle).
    static func group(_ procs: [ProcStat]) -> [AppGroup] {
        var groups: [String: AppGroup] = [:]
        for p in procs {
            let key = p.identity.groupKey
            let isNew = groups[key] == nil
            var g = groups[key] ?? AppGroup(id: key, name: p.identity.groupName, path: p.identity.groupPath, bundleID: p.identity.bundleID)
            g.pids.append(p.pid)
            g.cpu += p.cpu
            // Each process's GPU time is a share of the one GPU: an app's processes together cannot pass 100 %.
            g.gpu = min(100, g.gpu + p.gpu)
            g.power += p.power
            g.wakeups += p.wakeups
            g.memory += p.memory
            g.threads += p.threads
            g.diskReadRate += p.diskReadRate
            g.diskWriteRate += p.diskWriteRate
            g.netInRate += p.netInRate
            g.netOutRate += p.netOutRate
            // Apple's only when every process is: an app's group also holds the system helpers it starts (nettop,
            // video decoders...), and one of those must not turn Discord into an Apple component.
            g.isApple = isNew ? p.identity.isAppleSystem : (g.isApple && p.identity.isAppleSystem)
            g.isTranslated = g.isTranslated || p.isTranslated
            if p.isRestricted { g.restrictedCount += 1 }
            if g.startTime == nil || p.startTime < g.startTime! { g.startTime = p.startTime }
            groups[key] = g
        }
        return Array(groups.values)
    }
}
