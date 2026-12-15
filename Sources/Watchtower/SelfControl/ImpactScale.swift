import Foundation
import WatchtowerKit

/// What this Mac can do: the yardstick every rating is measured against, so the same figure can be "Little" on a
/// 16-core Mac with a fibre line and "A lot" on an 8 GB laptop on a slow connection.
struct MachineProfile: Sendable, Equatable {
    var cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    var perfCores = SystemSampler.sysctlInt("hw.perflevel0.logicalcpu") ?? 0
    var memory = ProcessInfo.processInfo.physicalMemory
    /// Internet capacity in bytes per second (the highest sustained speed seen on this Mac recently).
    var netDown: Double = NetCapacity.fallbackDown
    var netUp: Double = NetCapacity.fallbackUp
    var netMeasured = false
    /// Whole-Mac load right now (0–100 % of all cores), nil while the system monitor is off.
    var cpuBusy: Double?
    /// 1 normal, 2 warning, 4 critical.
    var memoryPressure = 1
    var hasBattery = false
    var onBattery = false
    /// Share of the internet line already in use by everything on the Mac (0–1).
    var lineUse: Double = 0
}

/// Remembers how fast this Mac's internet line has proven to be: the highest speed held for a few seconds, which slowly
/// fades (half in 30 days) so a move to a slower line is followed. Until enough has been seen it assumes a modest line,
/// which rates traffic on the strict side rather than the lenient one.
enum NetCapacity {
    static let fallbackDown = 25_000_000.0 / 8      // 25 Mbit/s
    static let fallbackUp = 5_000_000.0 / 8         // 5 Mbit/s
    /// Below this nothing was really measured yet (a page load does not fill a line).
    static let trustDown = 4_000_000.0 / 8
    static let trustUp = 1_000_000.0 / 8
    private static let key = "selfControl.netPeak"

    struct Peak: Codable { var down: Double; var up: Double; var at: Date }

    static func load() -> Peak {
        guard !WT.isDemo, let d = UserDefaults.standard.data(forKey: key), var p = try? JSONDecoder().decode(Peak.self, from: d) else {
            return Peak(down: 0, up: 0, at: Date())
        }
        let days = max(0, Date().timeIntervalSince(p.at) / 86400)
        let f = pow(0.5, days / 30)
        p.down *= f; p.up *= f; p.at = Date()
        return p
    }

    static func save(_ p: Peak) {
        guard !WT.isDemo, let d = try? JSONEncoder().encode(p) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }

    static func apply(_ p: Peak, to profile: inout MachineProfile) {
        let measured = p.down >= trustDown
        profile.netMeasured = measured
        profile.netDown = measured ? p.down : max(fallbackDown, p.down)
        profile.netUp = p.up >= trustUp ? p.up : max(fallbackUp, p.up)
    }
}

/// Places a measurement on the seven steps. Thresholds are shares of this Mac's capacity (CPU, memory, GPU, internet)
/// or, for disk and energy, absolute rates that wear or drain any Mac alike. When the Mac is already under pressure
/// (busy CPU, memory pressure, a full line) the same use counts one step more.
enum ImpactScale {
    /// Upper bounds of none … veryHigh; above the last one is critical.
    static let cpuShare = [0.05, 0.3, 1, 3, 8, 20]          // % of all cores
    static let memShare = [0.25, 1, 2.5, 5, 10, 20]        // % of RAM (pressure adds steps)
    static let gpuShare = [0.2, 1, 3, 8, 20, 40]            // % of GPU time
    static let netShare = [0.05, 0.3, 1, 3, 10, 30]         // % of the line (down or up, whichever is worse)
    static let diskRate = [16e3, 128e3, 1e6, 4e6, 16e6, 64e6] // bytes/s read + write
    static let energy = [5.0, 30, 100, 300, 1000, 3000]     // milliwatts

    static func step(_ v: Double, _ bounds: [Double]) -> ImpactLevel {
        guard v.isFinite, v > 0 else { return .none }
        for (i, b) in bounds.enumerated() where v < b { return ImpactLevel(rawValue: i) ?? .none }
        return .critical
    }

    struct Rating: Sendable, Equatable {
        var level: ImpactLevel
        /// Empty when rated without the explanation (the live pass: texts are made only for what is on screen).
        var reason: String
    }

    /// Collects the explanation only when asked for (`@autoclosure`: no text is built otherwise).
    struct Why {
        let on: Bool
        var text = ""
        mutating func add(_ s: @autoclosure () -> String) {
            guard on else { return }
            text += text.isEmpty ? s() : " " + s()
        }
    }

    /// `percentOfCore`: 100 = one core fully busy.
    static func cpu(_ percentOfCore: Double, _ p: MachineProfile, explain: Bool = true) -> Rating {
        let share = percentOfCore / Double(p.cores)
        var l = step(share, cpuShare)
        var why = Why(on: explain)
        why.add(String(localized: "\(TR.percent(share)) of this Mac's total CPU power (\(p.cores) cores)."))
        // One feature keeping a core (or more) busy hurts responsiveness and heat whatever the core count.
        if percentOfCore >= 150 && l < .veryHigh { l = .veryHigh; why.add(String(localized: "It keeps more than one core busy.")) }
        else if percentOfCore >= 80 && l < .high { l = .high; why.add(String(localized: "It keeps a whole core busy.")) }
        if let busy = p.cpuBusy, busy >= 85, l >= .low {
            l = l.raised(1); why.add(String(localized: "One step more: the Mac is already busy (\(TR.percent(busy)))."))
        }
        return Rating(level: l, reason: why.text)
    }

    static func memory(_ bytes: UInt64, _ p: MachineProfile, explain: Bool = true) -> Rating {
        let share = Double(bytes) / Double(max(1, p.memory)) * 100
        var l = step(share, memShare)
        var why = Why(on: explain)
        why.add(String(localized: "\(TR.percent(share)) of this Mac's \(Fmt.memory(p.memory, decimals: 0)) memory."))
        if p.memoryPressure >= 4, l >= .low { l = l.raised(2); why.add(String(localized: "Two steps more: memory pressure is critical.")) }
        else if p.memoryPressure >= 2, l >= .low { l = l.raised(1); why.add(String(localized: "One step more: memory is under pressure.")) }
        return Rating(level: l, reason: why.text)
    }

    static func gpu(_ percent: Double, explain: Bool = true) -> Rating {
        var why = Why(on: explain)
        why.add(String(localized: "Uses the GPU \(TR.percent(percent)) of the time."))
        return Rating(level: step(percent, gpuShare), reason: why.text)
    }

    static func network(down: Double, up: Double, _ p: MachineProfile, explain: Bool = true) -> Rating {
        var why = Why(on: explain)
        if down + up < 1024 {
            why.add(String(localized: "Less than 1 KB/s."))
            return Rating(level: down + up > 0 ? .veryLow : .none, reason: why.text)
        }
        let ds = down / max(1, p.netDown) * 100, us = up / max(1, p.netUp) * 100
        let share = max(ds, us)
        var l = step(share, netShare)
        if explain {
            let line = p.netMeasured ? String(localized: "the fastest speed measured on this line") : String(localized: "an assumed modest line (not measured yet)")
            why.add(us > ds
                ? String(localized: "\(TR.percent(us)) of the upload capacity (\(Fmt.rate(p.netUp)), \(line)).")
                : String(localized: "\(TR.percent(ds)) of the download capacity (\(Fmt.rate(p.netDown)), \(line))."))
        }
        if p.lineUse >= 0.7, l >= .low { l = l.raised(1); why.add(String(localized: "One step more: the line is nearly full.")) }
        return Rating(level: l, reason: why.text)
    }

    static func disk(_ rate: Double, explain: Bool = true) -> Rating {
        var why = Why(on: explain)
        why.add(String(localized: "Reads and writes \(Fmt.rate(rate)) on the disk."))
        return Rating(level: step(rate, diskRate), reason: why.text)
    }

    static func energy(_ mw: Double, _ p: MachineProfile, explain: Bool = true) -> Rating {
        // Without a battery energy costs only power and warmth: the steps are twice as wide.
        let v = p.hasBattery ? mw : mw / 2
        var l = step(v, energy)
        var why = Why(on: explain)
        why.add(String(localized: "About \(Self.watts(mw)) of power."))
        if p.onBattery, l >= .low { l = l.raised(1); why.add(String(localized: "One step more: the Mac runs on battery.")) }
        return Rating(level: l, reason: why.text)
    }

    static func watts(_ mw: Double) -> String {
        mw >= 1000 ? String(format: "%.1f W", mw / 1000) : String(format: "%.0f mW", mw)
    }

    /// The thresholds in this Mac's own terms, for the "How is this rated?" popover.
    static func explain(_ m: SelfMetric, _ p: MachineProfile) -> [(ImpactLevel, String)] {
        func ranges(_ b: [Double], _ fmt: (Double) -> String) -> [(ImpactLevel, String)] {
            ImpactLevel.allCases.map { l in
                let i = l.rawValue
                if i == 0 { return (l, "< " + fmt(b[0])) }
                if i == 6 { return (l, "≥ " + fmt(b[5])) }
                return (l, fmt(b[i - 1]) + " – " + fmt(b[i]))
            }
        }
        switch m {
        case .cpu:
            return ranges(cpuShare) { v in
                let core = v * Double(p.cores)
                return String(localized: "\(TR.percent(v)) of all (\(TR.percent(core)) of one core)")
            }
        case .memory: return ranges(memShare) { Fmt.memory(UInt64($0 / 100 * Double(p.memory)), decimals: 0) }
        case .gpu: return ranges(gpuShare) { TR.percent($0) }
        case .network: return ranges(netShare) { Fmt.rate($0 / 100 * p.netDown) }
        case .disk: return ranges(diskRate) { Fmt.rate($0) }
        case .energy: return ranges(energy) { watts(p.hasBattery ? $0 : $0 * 2) }
        }
    }
}
