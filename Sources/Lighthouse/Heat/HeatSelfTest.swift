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
        let drawing = HeatMaps.drawing(of: HeatPart.allCases)
        check("the drawing holds every part", drawing.spots.count == HeatPart.allCases.count && drawing.spots.allSatisfy { drawing.frame.contains($0.box) })

        let parts = HeatSensors().read()
        print("\(HeatModel.model), \(HeatSensors.text("machdep.cpu.brand_string")), map: \(HeatMaps.faces(HeatModel.model) != nil ? "yes" : "no")")
        for part in HeatPart.allCases { if let r = parts[part] { print("  \(part.rawValue): \(Int(r.now))°  \(r.sensors.count) sensors") } }
        for fan in FanReading.all() { print("  fan \(fan.id): \(Int(fan.now)) rpm, \(Int(fan.slowest)) to \(Int(fan.fastest)), \(fan.byHand ? "held" : "automatic")") }
        check("the processor tells its temperature", parts[.processor] != nil)
        return ok
    }
}
