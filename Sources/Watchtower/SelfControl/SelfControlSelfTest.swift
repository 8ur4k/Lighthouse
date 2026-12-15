import Foundation
import WatchtowerKit

/// `Watchtower --self-selftest`: finds Watchtower's own processes on this Mac, checks that measured work lands on the
/// right feature and that the scale rates the same use differently on different Macs. Needs no permissions.
enum SelfControlSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ c: Bool, _ what: String) { print(c ? "  ok  " : "  FAIL", what); if !c { ok = false } }
        OwnThreads.rememberMainThread()
        let s = SelfSampler()
        _ = s.compute(s.collect(fsUsageOwner: .helper), helper: nil, helperAt: Date().timeIntervalSince1970, input: SelfSampleInput())
        // ~0.3 s of measured "storage" work on a background thread, ~0.2 s of unmeasured main-thread work.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            SelfMeter.measure("storage") { burn(0.3) }
            done.signal()
        }
        burn(0.2)
        done.wait()
        let snap = s.compute(s.collect(fsUsageOwner: .helper), helper: nil, helperAt: Date().timeIntervalSince1970, input: SelfSampleInput())
        for p in snap.processes {
            print(String(format: "  %-24@ %-14@ pid %6d  cpu %6.1f%%  mem %@", p.name as NSString, p.feature.rawValue as NSString, p.pid, p.cpu, Fmt.memory(p.memory) as NSString))
        }
        for (f, r) in snap.features.sorted(by: { $0.value.cpu > $1.value.cpu }) where r.cpu > 0.05 {
            print(String(format: "  feature %-12@ cpu %6.1f%%", f.rawValue as NSString, r.cpu))
        }
        check(snap.processes.contains { $0.kind == .app && $0.pid == getpid() }, "the app itself is found")
        check((snap.features[.storage]?.cpu ?? 0) > 10, "measured background work lands on its feature")
        check((snap.features[.interface]?.cpu ?? 0) > 5, "main-thread work lands on the interface")
        let app = snap.processes.first { $0.kind == .app }?.cpu ?? 0
        let parts = snap.features.values.reduce(0) { $0 + $1.cpu } - snap.processes.filter { $0.kind != .app }.reduce(0) { $0 + $1.cpu }
        check(abs(parts - app) < max(2, app * 0.05), "in-app features add up to the app's CPU (\(Int(parts)) vs \(Int(app)))")
        if FileManager.default.fileExists(atPath: WT.helperInstallPath) {
            check(snap.processes.contains { $0.feature == .helper && $0.kind == .service }, "the installed helper is found")
        }
        var big = MachineProfile(); big.cores = 16; big.memory = 64 << 30; big.netDown = 125e6; big.netUp = 125e6; big.netMeasured = true
        var small = MachineProfile(); small.cores = 4; small.memory = 8 << 30; small.netDown = 1.25e6; small.netUp = 0.25e6; small.netMeasured = true
        check(ImpactScale.cpu(20, big).level < ImpactScale.cpu(20, small).level, "the same CPU use weighs more on a smaller Mac")
        check(ImpactScale.cpu(95, big).level >= .high, "a whole busy core is at least \"A lot\"")
        check(ImpactScale.memory(600 << 20, big).level < ImpactScale.memory(600 << 20, small).level, "memory is relative to RAM")
        check(ImpactScale.network(down: 500_000, up: 0, big).level < ImpactScale.network(down: 500_000, up: 0, small).level, "traffic is relative to the line")
        var pressed = small; pressed.memoryPressure = 4
        check(ImpactScale.memory(600 << 20, pressed).level > ImpactScale.memory(600 << 20, small).level, "memory pressure adds steps")
        check(ImpactScale.cpu(0, small).level == .none, "nothing is no impact")
        // A job every 2 s sampled every 1 s: raw values swing, the shown (averaged) ones must not.
        var smoother = SelfSmoother()
        var raw: [Double] = [], shown: [Double] = []
        for i in 0..<14 {
            if i % 2 == 0 {
                let g = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { SelfMeter.measure("devices") { burn(0.25) }; g.signal() }
                g.wait()
            }
            Thread.sleep(forTimeInterval: 1)
            let sn = s.compute(s.collect(fsUsageOwner: .helper), helper: nil, helperAt: Date().timeIntervalSince1970, input: SelfSampleInput())
            let v = sn.features[.devices]?.cpu ?? 0
            let m = smoother.add(sn, window: 6).features[.devices]?.cpu ?? 0
            if i >= 7 { raw.append(v); shown.append(m) }
        }
        func swing(_ a: [Double]) -> Double { (a.max() ?? 0) - (a.min() ?? 0) }
        print(String(format: "  2 s job: raw %@  shown %@", raw.map { String(format: "%.0f", $0) }.joined(separator: " ") as NSString,
                     shown.map { String(format: "%.0f", $0) }.joined(separator: " ") as NSString))
        check(swing(raw) > 10, "a job every 2 s makes raw 1 s values swing")
        check(swing(shown) < max(3, swing(raw) / 4), "shown values stay steady")
        print(ok ? "Self Control self-test passed" : "Self Control self-test FAILED")
        return ok
    }

    private static func burn(_ seconds: Double) {
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) + UInt64(seconds * 1e9)
        var x = 0.0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) < end { x += sin(x) }
        if x == .infinity { print(x) }
    }
}
