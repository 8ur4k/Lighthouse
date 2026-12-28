import Foundation
import LighthouseKit

/// The fans of a made-up Mac: nothing real is touched.
enum FanSelfTest {
    private final class Mac {
        var speed = [1700.0, 1700], held = [false, false], degrees = 50.0, refusals = 0, paused = false, canPause = true, answers = true
        var sensor = true
        var largest = 0.0, writes = 0
        func hardware() -> FanKeeper.Hardware {
            FanKeeper.Hardware(
                fans: { (0..<2).map { FanReading(id: $0, now: self.speed[$0], slowest: 1700, fastest: 4500, byHand: self.held[$0]) } },
                heat: { self.sensor ? [.processor: self.degrees, .storage: 40] : [:] },
                pressed: { 0 },
                turn: { fan, speed in
                    self.writes += 1
                    guard self.answers, self.held[fan] else { return 0x82 }
                    self.largest = max(self.largest, abs(speed - self.speed[fan]))
                    self.speed[fan] = speed
                    return 0
                },
                hold: { fan, on in
                    self.writes += 1
                    if on, self.refusals > 0 {
                        if self.paused { self.refusals -= 1 }
                        return 0x82
                    }
                    self.held[fan] = on
                    return 0
                },
                pause: { on in self.writes += 1; guard self.canPause else { return false }; self.paused = on; return true },
                rest: { _ in })
        }
    }

    static func run(_ check: (String, Bool, String) -> Void) {
        let mark = NSTemporaryDirectory() + "fans-held-\(getpid())"
        let fm = FileManager.default
        var now = 1000.0
        func make(_ mac: Mac) -> FanKeeper { FanKeeper(mark: mark) { mac.hardware() } }
        func run(_ k: FanKeeper, _ seconds: Double) {
            let end = now + seconds
            while now < end { now += k.tick(at: now) ?? 0.1 }
        }

        // Automatic is macOS alone: at the start, when asked for and as time goes by, however hot it is.
        let untouched = Mac(), idle = FanKeeper(mark: mark) { untouched.hardware() }
        untouched.degrees = 100
        idle.start(); _ = try? idle.set(.automatic); run(idle, 60); idle.shutdown()
        check("fans: Automatic writes nothing", untouched.writes == 0 && untouched.held == [false, false], "\(untouched.writes)")

        let mac = Mac(), k = make(mac)
        try? k.change(.hand(1), at: now)
        check("fans: held, with a mark for a killed helper", mac.held == [true, true] && fm.fileExists(atPath: mark), "\(mac.held)")
        run(k, 3)
        check("fans: by hand on the way", mac.speed[0] > 2600 && mac.speed[0] < 3400, "\(mac.speed)")
        run(k, 6)
        check("fans: by hand at full speed", mac.speed == [4500, 4500], "\(mac.speed)")
        check("fans: small steps", mac.largest <= 43, "\(mac.largest)")
        try? k.change(.hand(0), at: now); run(k, 9)
        check("fans: by hand at the slowest", mac.speed == [1700, 1700], "\(mac.speed)")

        try? k.change(.hand(1), at: now); run(k, 9); mac.largest = 0
        try? k.change(.automatic, at: now); run(k, 3)
        check("fans: back to macOS slowly", mac.held == [true, true] && mac.speed[0] > 2600 && mac.speed[0] < 3800 && k.current() == FanWish.automatic.json, "\(mac.speed)")
        run(k, 6)
        check("fans: back to macOS without a jump", mac.held == [false, false] && mac.speed == [1700, 1700] && mac.largest <= 43 && !fm.fileExists(atPath: mark), "\(mac.speed) \(mac.largest)")

        try? k.change(.targets([:]), at: now); run(k, 60)
        check("fans: cool, so slowest", mac.speed == [1700, 1700], "\(mac.speed)")
        mac.degrees = 95; run(k, 3); mac.degrees = 50
        let after = mac.speed[0]
        check("fans: a jump of three seconds is not heard", after < 2000, "\(after)")
        run(k, 120); mac.degrees = 95; run(k, 180)
        check("fans: hot for long, so fast", mac.speed[0] > 4400, "\(mac.speed)")
        mac.degrees = 50; run(k, 240)
        check("fans: cool again", mac.speed[0] == 1700, "\(mac.speed)")
        try? k.change(.targets([.processor: 30]), at: now); run(k, 240)
        check("fans: colder than usual asked for", mac.speed[0] > 2500 && mac.speed[0] < 2800, "\(mac.speed)")

        mac.held = [false, false]; run(k, 3)
        check("fans: taken again after a sleep", mac.held == [true, true] && mac.speed[0] > 2500, "\(mac.held) \(mac.speed)")
        mac.sensor = false; run(k, 3)
        check("fans: given back without a sensor", mac.held == [false, false] && k.wish == .automatic && !fm.fileExists(atPath: mark), "\(mac.held)")

        mac.sensor = true; try? k.change(.hand(0.5), at: now); run(k, 5); mac.answers = false; try? k.change(.hand(0.6), at: now); run(k, 3)
        check("fans: given back when one does not answer", mac.held == [false, false] && k.wish == .automatic, "\(mac.held)")

        let locked = Mac(); locked.refusals = 3
        let l = make(locked)
        try? l.change(.hand(0.5), at: now)
        check("fans: macOS's steering paused where it refuses", locked.held == [true, true] && locked.paused, "\(locked.held)")
        try? l.change(.automatic, at: now); run(l, 9)
        check("fans: and goes on afterwards", locked.held == [false, false] && !locked.paused, "\(locked.held)")

        let closed = Mac(); closed.refusals = .max; closed.canPause = false
        let c = make(closed)
        var refused = false
        do { try c.change(.hand(0.5), at: now) } catch { refused = true }
        check("fans: a Mac that does not allow it", refused && c.wish == .automatic && !fm.fileExists(atPath: mark), "\(c.wish)")

        fm.createFile(atPath: mark, contents: nil)
        let left = Mac(); left.held = [true, true]
        let next = make(left)
        next.start(); _ = next.current()
        check("fans: given back after a killed helper", left.held == [false, false] && !fm.fileExists(atPath: mark), "\(left.held)")

        check("fans: wishes survive the way", [.automatic, .hand(0.42), .targets([.storage: 33])].allSatisfy { FanWish(json: $0.json) == $0 }, "")
        check("fans: nothing warmer than usual, nothing colder than 20",
              FanWish(json: ["mode": "targets", "targets": ["processor": 99, "storage": 2]]) == .targets([.processor: 60, .storage: 20]), "")
        check("fans: nonsense is refused", FanWish(json: ["mode": "targets", "targets": ["x": 1]]) == nil && FanWish(json: ["mode": "hand"]) == nil, "")
    }
}
