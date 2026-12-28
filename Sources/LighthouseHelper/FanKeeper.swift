import Foundation
import CHeat
import LighthouseKit

/// Holds the fans as long as the app asks for it. macOS steers them otherwise, and gets them back when the app asks, when
/// the app is gone, when the helper ends or was killed, and when a sensor or a fan no longer answers.
/// Speeds move in small steps, never at once, also on the way back to macOS: first to the speed macOS had chosen when it was
/// asked to let go, then it steers again. Only when something is wrong are they given back at once. The arithmetic is `FanLaw`, the same as in PharOS.
final class FanKeeper: @unchecked Sendable {
    /// What it reads and writes; the self test puts a made-up Mac here.
    struct Hardware {
        var fans: () -> [FanReading]
        var heat: () -> [HeatPart: Double]
        var pressed: () -> Double
        /// Turns a fan at so many revolutions; 0 = done.
        var turn: (_ fan: Int, _ speed: Double) -> Int32
        /// true: the fan follows `turn`; false: macOS steers it again.
        var hold: (_ fan: Int, _ on: Bool) -> Int32
        /// Macs with an M3 or M4 refuse `hold` until macOS's own steering is told to pause. False: there is no such key.
        var pause: (_ on: Bool) -> Bool
        var rest: (Double) -> Void

        static func real() -> Hardware {
            let sensors = HeatSensors()
            return Hardware(
                fans: FanReading.all,
                heat: { sensors.read().mapValues(\.now) },
                pressed: FanLaw.pressed,
                turn: { heat_smc_write("F\($0)Tg", $1) },
                hold: { fan, on in FanReading.modeKey(fan).map { heat_smc_write($0, on ? 1 : 0) } ?? -1 },
                pause: { heat_smc_write("Ftst", $0 ? 1 : 0) == 0 },
                rest: { Thread.sleep(forTimeInterval: $0) })
        }
    }

    /// Parts of the whole way in a second.
    static let faster = 0.03, slower = 0.02, byHand = 0.15
    static let step = 0.1

    private let queue = DispatchQueue(label: "wt.helper.fans", qos: .userInitiated)
    private let mark: String?
    private var makeHardware: () -> Hardware
    private lazy var hardware = makeHardware()
    private var timer: DispatchSourceTimer?

    private(set) var wish = FanWish.automatic
    private var fans: [FanReading] = []
    private var paused = false
    /// The level macOS had when the fans were taken, and whether they are on their way back to it.
    private var home = 0.0, returning = false
    private var law = FanLaw()
    private var level = 0.0, wanted = 0.0
    private var last = 0.0, looked = 0.0
    private var told: [Int: Double] = [:]
    private var lost = 0

    /// `mark`: a file that is there while the fans are held, so that a helper that was killed gives them back at its next start.
    init(mark: String?, hardware: @escaping () -> Hardware = Hardware.real) {
        self.mark = mark
        makeHardware = hardware
    }

    // MARK: Asked from outside

    func start() {
        queue.async { [self] in
            guard let mark, FileManager.default.fileExists(atPath: mark) else { return }
            fans = hardware.fans()
            paused = true   // nobody knows whether it was
            release("the last helper was killed while it held the fans")
        }
    }

    func set(_ new: FanWish) throws -> JSONValue {
        try queue.sync {
            try change(new, at: Self.clock())
            schedule()
            return state()
        }
    }

    func current() -> JSONValue { queue.sync { state() } }

    func shutdown() { queue.sync { if wish != .automatic { release("the helper ends") } } }

    static func clock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func state() -> JSONValue { returning ? FanWish.automatic.json : wish.json }

    // MARK: Steering

    func change(_ new: FanWish, at now: Double) throws {
        guard new != .automatic else {
            if wish != .automatic { returning = true; wish = .hand(home) }
            return
        }
        returning = false
        if wish == .automatic { try take(at: now) }
        // the heat is followed anew once nobody has looked at it for a while
        if case .targets = new { if case .targets = wish {} else { law = FanLaw(); looked = now - 1; wanted = level } }
        wish = new
    }

    private func take(at now: Double) throws {
        fans = hardware.fans()
        guard !fans.isEmpty else { throw HelperFailure("This Mac has no fan") }
        if let mark { FileManager.default.createFile(atPath: mark, contents: nil) }
        level = fans.map(\.level).max() ?? 0   // it goes on from where they are
        home = fans.map(\.askedLevel).max() ?? 0
        told = [:]; lost = 0; last = now
        for fan in fans {
            var answer = hold(fan)
            if answer != 0, hardware.pause(true) {
                paused = true
                // it takes some seconds until macOS lets go
                for _ in 0..<20 where answer != 0 { hardware.rest(0.5); answer = hold(fan) }
            }
            guard answer == 0 else {
                release("refused (\(answer))")
                throw HelperFailure("This Mac does not let its fans be set (\(answer))")
            }
        }
        Log.write("fans: held, \(fans.count) of them")
    }

    private func hold(_ fan: FanReading) -> Int32 {
        let answer = hardware.hold(fan.id, true)
        return answer != 0 ? answer : hardware.turn(fan.id, speed(fan))
    }

    private func speed(_ fan: FanReading) -> Double { (fan.slowest + level * (fan.fastest - fan.slowest)).rounded() }

    private func release(_ why: String) {
        wish = .automatic
        returning = false
        timer?.cancel(); timer = nil
        var done = true
        for fan in fans where hardware.hold(fan.id, false) != 0 { done = false }
        if paused { _ = hardware.pause(false); paused = false }
        if done, let mark { try? FileManager.default.removeItem(atPath: mark) }
        Log.write("fans: given back to macOS (\(why))\(done ? "" : ", but a fan did not answer")")
    }

    /// One step. Returns the seconds until the next one, nil when there is none.
    func tick(at now: Double) -> Double? {
        guard wish != .automatic else { return nil }
        let look = now - looked >= 1
        if look {
            let since = now - looked
            looked = now
            // after a sleep macOS has taken them back
            let there = hardware.fans()
            if there.count != fans.count || there.contains(where: { !$0.byHand }) {
                told = [:]
                lost += 1
                if lost > 5 || there.count != fans.count || fans.contains(where: { hold($0) != 0 }) { release("macOS keeps them"); return nil }
            } else {
                lost = 0
            }
            if case .targets(let targets) = wish {
                let heat = hardware.heat()
                guard heat[.processor] != nil else { release("the processor's sensor does not answer"); return nil }
                let part = law.demand(heat, pressed: hardware.pressed(), targets: targets, since: since)
                // differences below one percent cannot be heard
                if abs(part - wanted) >= 0.01 || part == 0 || part == 1 { wanted = part }
            }
        }
        let passed = min(now - last, Self.step)
        last = now
        let goal: Double
        if case .hand(let chosen) = wish {
            goal = chosen
            level = FanLaw.towards(level, goal, up: Self.byHand * passed, down: Self.byHand * passed)
        } else {
            goal = wanted
            level = FanLaw.towards(level, goal, up: Self.faster * passed, down: Self.slower * passed)
        }
        for fan in fans {
            let speed = speed(fan)
            guard told[fan.id] != speed else { continue }
            guard hardware.turn(fan.id, speed) == 0 else { release("a fan does not answer"); return nil }
            told[fan.id] = speed
        }
        if returning, level == goal { release("asked"); return nil }
        return level != goal ? Self.step : max(Self.step, looked + 1 - now)
    }

    private func schedule() {
        timer?.cancel(); timer = nil
        guard wish != .automatic else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.setEventHandler { [weak self] in
            guard let self, let rest = self.tick(at: Self.clock()) else { return }
            self.timer?.schedule(deadline: .now() + rest, leeway: .milliseconds(10))
        }
        t.schedule(deadline: .now())
        timer = t
        t.resume()
    }
}
