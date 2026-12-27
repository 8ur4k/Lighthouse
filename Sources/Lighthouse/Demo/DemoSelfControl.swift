import Foundation
import LighthouseKit

/// Made-up Self Control readings for `--demo` (README media): invented pids, no process is read.
extension DemoData {
    static var selfOff: Set<SelfFeature> = []
    /// Module tags shown grey in the Modules window (demo): the rest look granted.
    static var missingCapabilities: Set<ModuleCapability> = [.replayMic, .virtualization]

    static func setSelfFeature(_ f: SelfFeature, on: Bool) {
        if on { selfOff.remove(f) } else { selfOff.insert(f) }
        AppModel.shared.selfControl.demoRefresh()
    }

    static func setSelfMode(_ f: SelfFeature, _ m: LoadMode) {
        AppModel.shared.selfControl.setStoredMode(f, m)
    }

    /// How much more (or less) a feature works in a mode.
    private static func factor(_ f: SelfFeature, _ app: AppModel) -> Double {
        if selfOff.contains(f) { return 0 }
        return [0.25, 0.5, 1, 2, 4][app.selfControl.mode(f).rank]
    }

    static func stepSelf(_ app: AppModel) {
        let sc = app.selfControl
        if tick == 1 {
            var p = MachineProfile()
            p.cores = 10; p.perfCores = 6; p.memory = 16 << 30
            p.netDown = 100_000_000 / 8; p.netUp = 20_000_000 / 8; p.netMeasured = true
            p.hasBattery = true
            sc.profile = p
        }
        func k(_ f: SelfFeature) -> Double { factor(f, app) }
        // (feature, cpu % of a core, seed)
        let inApp: [(SelfFeature, Double, Int)] = [
            (.interface, 2.4, 1), (.system, 0.35, 2), (.processes, 1.1, 3), (.network, 0.9, 4), (.security, 0.05, 5),
            (.devices, 0.2, 6), (.mixer, 0.6, 7), (.installs, 0.02, 8), (.storage, 0, 9), (.ai, 0.01, 10),
            (.wheel, 0.01, 14), (.updates, 0.005, 11), (.selfControl, 0.3, 12), (.other, 0.4, 13),
        ]
        var snap = SelfSnapshot()
        var appCPU = 0.0
        for (f, base, seed) in inApp {
            var r = SelfReading()
            r.cpu = sway(base * k(f), seed, 0.45)
            appCPU += r.cpu
            r.power = r.cpu * 9; r.powerEstimated = true
            r.pids = [4211]
            if f == .interface { r.gpu = sway(1.2 * k(f), 3, 0.5) }
            if f == .updates && tick % 40 < 2 { r.netIn = 1800 }
            snap.features[f] = r
        }
        var procs: [SelfProcess] = []
        var appP = SelfProcess(pid: 4211, name: "Lighthouse", feature: .interface, kind: .app, isRoot: false, measured: true)
        appP.cpu = appCPU; appP.memory = UInt64(sway(312, 2, 0.04) * 1_048_576); appP.gpu = snap.features[.interface]?.gpu ?? 0
        appP.disk = sway(42_000, 4, 0.6); appP.power = appCPU * 9; appP.threads = 31
        procs.append(appP)
        func service(_ pid: Int32, _ name: String, _ f: SelfFeature, root: Bool, cpu: Double, memMB: Double, gpu: Double = 0,
                     down: Double = 0, up: Double = 0, disk: Double = 0, kind: SelfProcess.Kind = .service, seed: Int) {
            let m = k(f)
            guard m > 0 else { return }
            var p = SelfProcess(pid: pid, name: name, feature: f, kind: kind, isRoot: root, measured: true)
            p.cpu = sway(cpu * m, seed, 0.4)
            p.memory = UInt64(memMB * (0.8 + 0.2 * min(2, m)) * 1_048_576)
            p.gpu = sway(gpu * m, seed + 1, 0.4)
            p.netIn = sway(down, seed + 2, 0.6); p.netOut = sway(up, seed + 3, 0.6)
            p.disk = sway(disk * m, seed + 4, 0.3)
            p.power = p.cpu * 12 + p.gpu * 20
            p.threads = 6
            procs.append(p)
        }
        service(312, "io.lighthouse.helper", .helper, root: true, cpu: 0.4, memMB: 21, seed: 20)
        service(318, "io.lighthouse.dpi", .dpi, root: true, cpu: 0.3, memMB: 14, seed: 30)
        service(4230, "Lighthouse Replay", .replay, root: false, cpu: 7.5, memMB: 260, gpu: 4.5, disk: 2_600_000, seed: 40)
        service(4236, "Lighthouse Connect", .connect, root: false, cpu: 0.3, memMB: 38, seed: 45)
        service(4215, "nettop", .network, root: false, cpu: 1.4, memMB: 9, kind: .tool, seed: 50)
        service(5120, "lighthouse-mcp", .ai, root: false, cpu: 0.02, memMB: 6, seed: 60)
        for p in procs where p.kind != .app {
            snap.features[p.feature, default: SelfReading()].add(p)
            snap.total.add(p)
        }
        snap.total.add(appP)
        snap.processes = procs
        sc.apply(snap)
    }
}
