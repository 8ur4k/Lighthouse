import Foundation
import Observation
import LighthouseKit
import LighthouseReplayKit

/// Short history of one feature (or of all of Lighthouse) for the small charts.
struct SelfHistory: Sendable, Equatable {
    static let length = 120
    var cpu: [Double] = []
    var memory: [Double] = []
    var net: [Double] = []
    var gpu: [Double] = []
    var disk: [Double] = []
    var level: [Double] = []

    mutating func push(_ r: SelfReading, level l: ImpactLevel) {
        func add(_ a: inout [Double], _ v: Double) {
            a.append(v)
            if a.count > Self.length { a.removeFirst(a.count - Self.length) }
        }
        add(&cpu, r.cpu)
        add(&memory, Double(r.memory ?? 0))
        add(&net, r.netIn + r.netOut)
        add(&gpu, r.gpu ?? 0)
        add(&disk, r.disk ?? 0)
        add(&level, Double(l.rawValue))
    }
}

/// A reading placed on the scale, metric by metric.
struct SelfRated: Sendable, Equatable {
    var ratings: [SelfMetric: ImpactScale.Rating] = [:]
    var level: ImpactLevel { ratings.values.map(\.level).max() ?? .none }
    /// The metric that decides the level.
    var worst: SelfMetric? { ratings.max { $0.value.level < $1.value.level }?.key }
}

@MainActor
@Observable
final class SelfMonitor {
    struct Settings: Codable, Equatable {
        var modes: [String: LoadMode] = [:]
        /// Features switched off here (the ones whose on/off state lives nowhere else).
        var off: [String] = []
        /// Replay Buffer's own settings, kept while a mode other than NORMAL overrides them.
        var replayBaseline: ReplayBaseline?
    }

    struct ReplayBaseline: Codable, Equatable {
        var resolution: ReplayResolution
        var fps: Int
        var quality: ReplayQuality
    }

    private(set) var settings: Settings
    var snapshot = SelfSnapshot()
    var rated: [SelfFeature: SelfRated] = [:]
    var totalRated = SelfRated()
    var history: [SelfFeature: SelfHistory] = [:]
    var totalHistory = SelfHistory()
    /// CPU (% of one core) per feature for the stacked chart, oldest first.
    var stack: [[SelfFeature: Double]] = []
    var profile = MachineProfile()
    var lastSample: Date?
    /// All of Lighthouse is "Very much" or worse (the sidebar mark; changes rarely, so the sidebar is not redrawn
    /// on every measurement).
    var alarm = false

    @ObservationIgnored private let sampler = SelfSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "wt.self-monitor", qos: .utility)
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var visible = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var peak = NetCapacity.load()
    @ObservationIgnored private var recentWire: [(Double, Double)] = []
    @ObservationIgnored private var peakSaved = Date.distantPast
    @ObservationIgnored private let settingsKey = "selfControl.settings"
    /// The security process audit's timer (its interval follows the security mode).
    @ObservationIgnored var securityTimer: Timer?

    init() {
        if !WT.isDemo, let d = UserDefaults.standard.data(forKey: "selfControl.settings"),
           let s = try? JSONDecoder().decode(Settings.self, from: d) {
            settings = s
        } else {
            settings = Settings()
        }
        NetCapacity.apply(peak, to: &profile)
    }

    // MARK: Settings

    func mode(_ f: SelfFeature) -> LoadMode {
        guard !f.modes.isEmpty else { return .normal }
        return settings.modes[f.rawValue] ?? .normal
    }

    /// Off here (for features whose state is kept by Self Control).
    func storedOff(_ f: SelfFeature) -> Bool { settings.off.contains(f.rawValue) }

    private func save() {
        guard !WT.isDemo, let d = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(d, forKey: settingsKey)
    }

    func setStoredOff(_ f: SelfFeature, _ off: Bool) {
        var s = settings
        s.off.removeAll { $0 == f.rawValue }
        if off { s.off.append(f.rawValue) }
        guard s != settings else { return }
        settings = s
        save()
    }

    func setStoredMode(_ f: SelfFeature, _ m: LoadMode) {
        guard f.modes.contains(m) else { return }
        var s = settings
        s.modes[f.rawValue] = m == .normal ? nil : m
        guard s != settings else { return }
        settings = s
        save()
    }

    func setReplayBaseline(_ b: ReplayBaseline?) {
        guard settings.replayBaseline != b else { return }
        settings.replayBaseline = b
        save()
    }

    /// One mode shared by every tunable feature, or nil when they differ.
    var commonMode: LoadMode? {
        let modes = Set(SelfFeature.allCases.filter { !$0.modes.isEmpty }.map { mode($0) })
        return modes.count == 1 ? modes.first : nil
    }

    // MARK: Sampling

    /// The screen is open: measure at the open rate.
    func screenAppeared() { visible += 1; reschedule() }
    func screenDisappeared() { visible = max(0, visible - 1); reschedule() }

    func start() {
        guard !started else { return }
        started = true
        reschedule()
    }

    /// Seconds between measurements; nil = not now.
    private var interval: TimeInterval? {
        let open = visible > 0
        switch mode(.selfControl) {
        case .lite: return open ? 4 : nil
        case .eco: return open ? 2 : nil
        case .normal: return open ? 1 : 10
        case .ultra: return open ? 0.5 : 5
        case .monster: return open ? 0.25 : 2
        }
    }

    /// Measures on the window's own beat (every n-th one): a measurement window then always holds the same number of
    /// window updates. With a timer of its own the windows held one update, then two, and the interface's line
    /// zigzagged between low and high although the work was even.
    func reschedule() {
        beatsLeft = 0
        guard started, !WT.isDemo else { return }
        if !beatHooked {
            beatHooked = true
            UIBeat.shared.repeating { AppModel.shared.selfControl.beat() }
        }
    }

    private func beat() {
        guard started, !WT.isDemo, let iv = interval else { return }
        if beatsLeft > 0 { beatsLeft -= 1; return }
        beatsLeft = max(1, Int((iv / UIBeat.shared.interval).rounded(.up))) - 1
        tick()
    }
    @ObservationIgnored private var beatsLeft = 0
    @ObservationIgnored private var beatHooked = false

    func tick() {
        guard !busy, !WT.isDemo else { return }
        busy = true
        let app = AppModel.shared
        var input = SelfSampleInput()
        let me = getpid()
        if app.network.isRunning {
            for f in app.network.flows {
                var r = input.netByPid[f.pid] ?? (0, 0)
                r.0 += f.inRate; r.1 += f.outRate
                input.netByPid[f.pid] = r
                guard f.pid == me else { continue }
                let host = (f.host ?? "").lowercased()
                let feature: SelfFeature = host.contains("deepseek") ? .ai
                    : (host.contains("github") ? .updates : .other)
                var a = input.appNet[feature] ?? (0, 0)
                a.0 += f.inRate; a.1 += f.outRate
                input.appNet[feature] = a
            }
            noteLine(down: app.network.wireInRate, up: app.network.wireOutRate)
        }
        input.fsUsageOwner = app.installs.isRecording ? .installs : (app.helper.fsWatching ? .storage : .helper)
        input.readGPU = (lastGPU.map { Date().timeIntervalSince($0) >= 0.9 } ?? true)
        if input.readGPU { lastGPU = Date() }
        let sampler = self.sampler, queue = self.queue, owner = input.fsUsageOwner, given = input
        Task {
            let raw = await withCheckedContinuation { c in queue.async { c.resume(returning: SelfMeter.measure(SelfFeature.selfControl.rawValue) { sampler.collect(fsUsageOwner: owner) }) } }
            var hc: [Int32: ProcCounters]?
            if !raw.restricted.isEmpty, app.helper.isConnected { hc = await app.helper.procCounters(pids: raw.restricted) }
            let helperCounters = hc, helperAt = Date().timeIntervalSince1970
            let snap = await withCheckedContinuation { c in
                queue.async { c.resume(returning: SelfMeter.measure(SelfFeature.selfControl.rawValue) { sampler.compute(raw, helper: helperCounters, helperAt: helperAt, input: given) }) }
            }
            UIBeat.shared.post { [weak self] in self?.apply(snap) }
            self.busy = false
        }
    }
    @ObservationIgnored private var lastGPU: Date?

    /// Remembers the fastest speed the line held for three seconds.
    private func noteLine(down: Double, up: Double) {
        recentWire.append((down, up))
        if recentWire.count > 3 { recentWire.removeFirst(recentWire.count - 3) }
        guard recentWire.count == 3 else { return }
        let d = recentWire.map(\.0).min() ?? 0, u = recentWire.map(\.1).min() ?? 0
        var changed = false
        if d > peak.down { peak.down = d; changed = true }
        if u > peak.up { peak.up = u; changed = true }
        if changed {
            peak.at = Date()
            if Date().timeIntervalSince(peakSaved) > 30 { NetCapacity.save(peak); peakSaved = Date() }
        }
    }

    /// Demo: a switch changed, show it at once.
    func demoRefresh() { history = history }

    private func refreshProfile() {
        guard !WT.isDemo else { return }
        let app = AppModel.shared
        var p = profile
        NetCapacity.apply(peak, to: &p)
        if app.system.isRunning {
            let s = app.system.snapshot
            p.cpuBusy = s.cpuTotal
            p.memoryPressure = s.memory.pressureLevel
            p.hasBattery = s.battery.present
            p.onBattery = s.battery.present && !s.battery.externalConnected
            if s.memory.total > 0 { p.memory = s.memory.total }
        } else {
            p.cpuBusy = nil
        }
        p.lineUse = app.network.isRunning
            ? max(app.network.wireInRate / max(1, p.netDown), app.network.wireOutRate / max(1, p.netUp)) : 0
        if p != profile { profile = p }
    }

    /// `explain`: also write why (only for what is on screen; the live pass rates everything without texts).
    func rate(_ r: SelfReading, feature: SelfFeature?, explain: Bool = true) -> SelfRated {
        let p = profile
        var out = SelfRated()
        out.ratings[.cpu] = ImpactScale.cpu(r.cpu, p, explain: explain)
        if let m = r.memory { out.ratings[.memory] = ImpactScale.memory(m, p, explain: explain) }
        if let g = r.gpu { out.ratings[.gpu] = ImpactScale.gpu(g, explain: explain) }
        // The relay's traffic is other apps' traffic passing through: shown, not counted against it.
        if feature != .dpi, r.netIn + r.netOut > 0 || feature == nil || r.memory != nil {
            out.ratings[.network] = ImpactScale.network(down: r.netIn, up: r.netOut, p, explain: explain)
        }
        if let d = r.disk { out.ratings[.disk] = ImpactScale.disk(d, explain: explain) }
        if let w = r.power { out.ratings[.energy] = ImpactScale.energy(w, p, explain: explain) }
        return out
    }

    func apply(_ fresh: SelfSnapshot) {
        refreshProfile()
        let snap = smoother.add(fresh, window: smoothingWindow)
        snapshot = snap
        lastSample = snap.time
        var total = snap.total
        // The relay's traffic belongs to other apps.
        if let d = snap.features[.dpi] { total.netIn = max(0, total.netIn - d.netIn); total.netOut = max(0, total.netOut - d.netOut) }
        var r: [SelfFeature: SelfRated] = [:]
        for f in SelfFeature.allCases {
            let reading = snap.features[f] ?? SelfReading()
            let rr = rate(reading, feature: f, explain: false)
            r[f] = rr
            history[f, default: SelfHistory()].push(reading, level: rr.level)
        }
        rated = r
        totalRated = rate(total, feature: nil, explain: false)
        let a = totalRated.level >= .veryHigh
        if alarm != a { alarm = a }
        totalHistory.push(total, level: totalRated.level)
        if heavyOrderAt.map({ snap.time.timeIntervalSince($0) >= 15 }) ?? true {
            heavyOrder = rankHeaviest()
            heavyOrderAt = snap.time
        }
        stack.append(snap.features.mapValues(\.cpu))
        if stack.count > SelfHistory.length { stack.removeFirst(stack.count - SelfHistory.length) }
    }

    @ObservationIgnored private var smoother = SelfSmoother()

    /// "Heaviest first": ranked by the last 30 s (average level, then average CPU) and re-ranked every 15 s, so the
    /// cards stay where they are long enough to be read.
    private(set) var heavyOrder: [SelfFeature] = []
    @ObservationIgnored private var heavyOrderAt: Date?

    func heaviestOrder(_ all: [SelfFeature]) -> [SelfFeature] {
        let known = heavyOrder.filter { all.contains($0) }
        return known + all.filter { !known.contains($0) }
    }

    private func rankHeaviest() -> [SelfFeature] {
        let n = max(1, Int((30 / (interval ?? 2)).rounded()))
        func mean(_ a: [Double]) -> Double { let t = a.suffix(n); return t.isEmpty ? 0 : t.reduce(0, +) / Double(t.count) }
        let score = Dictionary(uniqueKeysWithValues: SelfFeature.allCases.map { f -> (SelfFeature, (Double, Double)) in
            let h = history[f] ?? SelfHistory()
            return (f, (mean(h.level).rounded(), mean(h.cpu)))
        })
        return SelfFeature.allCases.sorted { score[$0]! > score[$1]! }
    }
    /// Rates are shown as the average of this many seconds: a whole multiple of the 1 s and 2 s periods of
    /// Lighthouse's own jobs (window update, processes, nettop, the DPI service's checks), so their beats cancel out.
    /// Rated over one measurement, a job every 2 s fell into every other window and the app swung 15 % ↔ 45 %.
    private var smoothingWindow: TimeInterval { max(6, 3 * (interval ?? 2)) }

    /// The total without the relay's pass-through traffic.
    var total: SelfReading {
        var t = snapshot.total
        if let d = snapshot.features[.dpi] { t.netIn = max(0, t.netIn - d.netIn); t.netOut = max(0, t.netOut - d.netOut) }
        return t
    }

    func reading(_ f: SelfFeature) -> SelfReading { snapshot.features[f] ?? SelfReading() }
}

/// Turns each measurement into the average of the last few seconds (rate × time summed, divided by the time), so a
/// job that runs every 2 s no longer makes every other value high. Memory and counts stay the latest.
struct SelfSmoother {
    private var items: [(time: Date, span: Double, snap: SelfSnapshot)] = []

    mutating func add(_ snap: SelfSnapshot, window: TimeInterval) -> SelfSnapshot {
        let span = items.last.map { min(window, max(0.05, snap.time.timeIntervalSince($0.time))) } ?? 1
        items.append((snap.time, span, snap))
        // Keep the newest pieces that together cover the window.
        var covered = 0.0, keep = 0
        for it in items.reversed() {
            keep += 1; covered += it.span
            if covered >= window { break }
        }
        items.removeFirst(items.count - keep)
        guard items.count > 1 else { return snap }
        let total = items.reduce(0) { $0 + $1.span }

        var out = snap
        out.total = Self.mix(items.map { ($0.span, $0.snap.total) }, latest: snap.total, total: total)
        var feats: [SelfFeature: SelfReading] = [:]
        for f in Set(items.flatMap { $0.snap.features.keys }) {
            let latest = snap.features[f] ?? SelfReading()
            feats[f] = Self.mix(items.map { ($0.span, $0.snap.features[f] ?? SelfReading()) }, latest: latest, total: total)
        }
        out.features = feats
        out.processes = snap.processes.map { p in
            var q = p
            var cpu = 0.0, gpu = 0.0, disk = 0.0, power = 0.0, nin = 0.0, nout = 0.0, t = 0.0
            for it in items {
                guard let o = it.snap.processes.first(where: { $0.pid == p.pid }) else { continue }
                cpu += o.cpu * it.span; gpu += o.gpu * it.span; disk += o.disk * it.span
                power += o.power * it.span; nin += o.netIn * it.span; nout += o.netOut * it.span; t += it.span
            }
            guard t > 0 else { return q }
            q.cpu = cpu / t; q.gpu = gpu / t; q.disk = disk / t; q.power = power / t; q.netIn = nin / t; q.netOut = nout / t
            return q
        }
        return out
    }

    private static func mix(_ parts: [(Double, SelfReading)], latest: SelfReading, total: Double) -> SelfReading {
        var r = latest
        func avg(_ v: (SelfReading) -> Double) -> Double { parts.reduce(0) { $0 + v($1.1) * $1.0 } / total }
        r.cpu = avg { $0.cpu }
        r.netIn = avg { $0.netIn }
        r.netOut = avg { $0.netOut }
        if latest.gpu != nil { r.gpu = avg { $0.gpu ?? 0 } }
        if latest.disk != nil { r.disk = avg { $0.disk ?? 0 } }
        if latest.power != nil { r.power = avg { $0.power ?? 0 } }
        return r
    }
}
