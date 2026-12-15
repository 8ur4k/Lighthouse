import Foundation
import Observation

struct SeriesPoint: Identifiable, Sendable {
    var id: Date { time }
    var time: Date
    var a: Double
    var b: Double = 0
    var c: Double = 0
}

@MainActor
@Observable
final class SystemMonitor {
    var snapshot = SystemSnapshot()
    var cpuHistory: [SeriesPoint] = []
    var memHistory: [SeriesPoint] = []
    var gpuHistory: [SeriesPoint] = []
    var diskHistory: [SeriesPoint] = []
    var coreHistory: [[Double]] = []
    let chipName: String
    let modelID: String

    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "wt.system-sampler", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let maxPoints = 300
    /// Seconds between samples (Self Control mode; 1 = normal).
    @ObservationIgnored private(set) var interval: TimeInterval = 1
    private(set) var isRunning = false

    init() {
        chipName = sampler.chipName
        modelID = sampler.modelID
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tick()
        schedule()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    func setInterval(_ s: TimeInterval) {
        guard s != interval else { return }
        interval = s
        if isRunning { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = interval * 0.1
    }

    private func tick() {
        let sampler = self.sampler
        queue.async { [weak self] in
            let s = SelfMeter.measure("system") { sampler.sample() }
            DispatchQueue.main.async { UIBeat.shared.post { self?.apply(s) } }
        }
    }

    private func apply(_ s: SystemSnapshot) {
        snapshot = s
        let t = s.time
        func push(_ arr: inout [SeriesPoint], _ p: SeriesPoint) {
            arr.append(p)
            if arr.count > maxPoints { arr.removeFirst(arr.count - maxPoints) }
        }
        push(&cpuHistory, SeriesPoint(time: t, a: s.cpuUser, b: s.cpuSystem))
        let total = Double(max(1, s.memory.total))
        push(&memHistory, SeriesPoint(time: t, a: Double(s.memory.used) / total * 100, b: Double(s.memory.compressed) / total * 100, c: Double(s.memory.swapUsed)))
        push(&gpuHistory, SeriesPoint(time: t, a: s.gpu.utilization))
        push(&diskHistory, SeriesPoint(time: t, a: s.diskReadRate, b: s.diskWriteRate))
        if coreHistory.count != s.cores.count { coreHistory = Array(repeating: [], count: s.cores.count) }
        for (i, c) in s.cores.enumerated() {
            coreHistory[i].append(c.total)
            if coreHistory[i].count > 60 { coreHistory[i].removeFirst() }
        }
    }

    var memoryPressureText: String {
        switch snapshot.memory.pressureLevel {
        case 4: return String(localized: "Critical")
        case 2: return String(localized: "High")
        default: return "Normal"
        }
    }

    var thermalText: String {
        switch snapshot.thermal {
        case .nominal: return "Normal"
        case .fair: return String(localized: "Warm")
        case .serious: return String(localized: "Hot (may be throttled)")
        case .critical: return String(localized: "Critical")
        @unknown default: return "—"
        }
    }
}

@MainActor
@Observable
final class ProcessMonitor {
    var processes: [ProcStat] = []
    var groups: [AppGroup] = []
    var lastUpdate = Date.distantPast
    var restrictedCount = 0
    /// Threads of every process Watchtower can read (root processes need the helper).
    var threadCount = 0
    var groupHistory: [String: [Double]] = [:]
    var groupMemHistory: [String: [Double]] = [:]
    private(set) var interval: TimeInterval = 2
    private(set) var isRunning = false

    @ObservationIgnored private let sampler = ProcessSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "wt.process-sampler", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var busy = false
    @ObservationIgnored weak var helper: HelperClient?
    @ObservationIgnored var netRates: [Int32: (Double, Double)] = [:]
    @ObservationIgnored var onSample: (([ProcStat], [AppGroup]) -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        Task { await tick() }
        schedule()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    /// Seconds between passes (Self Control mode; 2 = normal).
    func setInterval(_ s: TimeInterval) {
        guard s != interval else { return }
        interval = s
        if isRunning { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.busy else { return }
                Task { await self.tick() }
            }
        }
        timer?.tolerance = interval * 0.1
    }

    func tick() async {
        busy = true
        defer { busy = false }
        let sampler = self.sampler
        let queue = self.queue
        let raw: ProcessSampler.RawPass = await withCheckedContinuation { c in
            queue.async { c.resume(returning: SelfMeter.measure("processes") { sampler.collect() }) }
        }
        var helperCounters: [Int32: ProcCounters]?
        if let helper, helper.isConnected, !raw.restricted.isEmpty {
            helperCounters = await helper.procCounters(pids: raw.restricted)
        }
        let hc = helperCounters
        var stats: [ProcStat] = await withCheckedContinuation { c in
            queue.async { c.resume(returning: SelfMeter.measure("processes") { sampler.compute(raw, helperCounters: hc) }) }
        }
        for i in stats.indices {
            if let r = netRates[stats[i].pid] { stats[i].netInRate = r.0; stats[i].netOutRate = r.1 }
        }
        let g = ProcessSampler.group(stats)
        let result = stats
        UIBeat.shared.post { [weak self] in self?.publish(result, g) }
    }

    private func publish(_ stats: [ProcStat], _ g: [AppGroup]) {
        processes = stats
        groups = g
        let restricted = stats.filter { $0.isRestricted }.count
        if restrictedCount != restricted { restrictedCount = restricted }
        let threads = stats.reduce(0) { $0 + $1.threads }
        if threadCount != threads { threadCount = threads }
        lastUpdate = Date()
        for grp in g {
            var h = groupHistory[grp.id] ?? []
            h.append(grp.cpu)
            if h.count > 90 { h.removeFirst(h.count - 90) }
            groupHistory[grp.id] = h
            var m = groupMemHistory[grp.id] ?? []
            m.append(Double(grp.memory))
            if m.count > 90 { m.removeFirst(m.count - 90) }
            groupMemHistory[grp.id] = m
        }
        let alive = Set(g.map { $0.id })
        if groupHistory.count > alive.count + 50 {
            groupHistory = groupHistory.filter { alive.contains($0.key) }
            groupMemHistory = groupMemHistory.filter { alive.contains($0.key) }
        }
        onSample?(stats, g)
    }

    func group(_ id: String) -> AppGroup? { groups.first { $0.id == id } }
    func processes(in groupID: String) -> [ProcStat] { processes.filter { $0.identity.groupKey == groupID } }
    func process(_ pid: Int32) -> ProcStat? { processes.first { $0.pid == pid } }
}
