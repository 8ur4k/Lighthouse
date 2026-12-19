import Foundation

/// Publishes the monitors' results together, once a second. SwiftUI redraws the window once for every run-loop turn
/// that changed something it shows; with the system, process and network monitors each applying at its own moment,
/// the window was rebuilt three to five times a second. Now results wait for the next beat (at most one second).
@MainActor
final class UIBeat {
    static let shared = UIBeat()
    private var pending: [() -> Void] = []
    private var everyBeat: [() -> Void] = []
    private var timer: Timer?

    private(set) var interval: TimeInterval = 1

    /// Seconds between window updates (Self Control › Interface; 1 = normal).
    func setInterval(_ s: TimeInterval) {
        guard s != interval else { return }
        interval = s
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        start(interval: s)
    }

    func start(interval: TimeInterval? = nil) {
        guard timer == nil else { return }
        let interval = interval ?? self.interval
        self.interval = interval
        let t = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { UIBeat.shared.beat() } }
        t.tolerance = min(0.05, interval * 0.1)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Applies `work` on the next beat; right away while the beat isn't running.
    func post(_ work: @escaping () -> Void) {
        guard timer != nil else { work(); return }
        pending.append(work)
    }

    /// Runs `work` on every beat, before the posted results.
    func repeating(_ work: @escaping () -> Void) {
        everyBeat.append(work)
    }

    private func beat() {
        for w in everyBeat { w() }
        guard !pending.isEmpty else { return }
        let work = pending
        pending.removeAll(keepingCapacity: true)
        for w in work { w() }
    }
}
