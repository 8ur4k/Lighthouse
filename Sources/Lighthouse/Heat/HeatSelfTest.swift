import Foundation
import LighthouseKit

/// `Lighthouse --heat-selftest`: the maps fit together, and what the sensors of this Mac say. Writes nothing.
enum HeatSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ good: Bool) { print(good ? "PASS" : "FAIL", name); ok = ok && good }

        for (model, faces) in HeatMaps.all.sorted(by: { $0.key < $1.key }) {
            let inside = faces.allSatisfy { f in (f.spots.map(\.box) + f.plain.map(\.box)).allSatisfy { f.frame.contains($0) && $0.width > 0 && $0.height > 0 } }
            check("map \(model): everything lies inside the case", inside)
            // a part covered by another one could not be pointed at
            let free = faces.allSatisfy { f in
                f.spots.enumerated().allSatisfy { i, a in !f.spots.dropFirst(i + 1).contains { $0.box.contains(a.box) } }
            }
            check("map \(model): no part is hidden", free)
        }
        let some = Dictionary(uniqueKeysWithValues: [HeatPart.processor, .storage, .wireless].map { ($0, HeatSensors.Reading(sensors: ["x": 40])) })
        check("a part without a place is named", HeatMaps.missing(some, on: HeatMaps.faces("Macmini9,1")!) == [.wireless])
        let drawing = HeatMaps.drawing(of: HeatPart.allCases)
        check("the drawing holds every part", drawing.spots.count == HeatPart.allCases.count && drawing.spots.allSatisfy { drawing.frame.contains($0.box) })

        var habit = FanHabit()
        check("macOS's speed: nothing known yet", habit.level(50) == nil)
        habit.learn(52, 0); habit.learn(91, 0.8)
        check("macOS's speed: as seen", habit.level(54)! == (0, true) && habit.level(90)! == (0.8, true))
        check("macOS's speed: between two", habit.level(70)!.sure && abs(habit.level(70)!.level - 0.4) < 0.01)
        check("macOS's speed: warmer than seen is not sure", habit.level(99)! == (0.8, false))
        for _ in 0..<30 { habit.learn(52, 0.2) }
        check("macOS's speed: follows a change", abs(habit.level(52)!.level - 0.2) < 0.01)

        let parts = HeatSensors().read()
        print("\(HeatModel.model), \(HeatSensors.text("machdep.cpu.brand_string")), map: \(HeatMaps.faces(HeatModel.model) != nil ? "yes" : "no")")
        for part in HeatPart.allCases { if let r = parts[part] { print("  \(part.rawValue): \(Int(r.now))°  \(r.sensors.count) sensors") } }
        for fan in FanReading.all() { print("  fan \(fan.id): \(Int(fan.now)) rpm, \(Int(fan.slowest)) to \(Int(fan.fastest)), \(fan.byHand ? "held" : "automatic")") }
        check("the processor tells its temperature", parts[.processor] != nil)
        return ok
    }
}
