import Foundation
import CHeat

/// A part of a Mac that gets warm. In the order the list shows them.
public enum HeatPart: String, CaseIterable, Codable, Sendable {
    case processor, graphics, heatsink, top, bottom, palm, battery, memory, storage, board, power, thunderbolt, wireless, speakers

    /// Up to `most` degrees it is as warm as one expects, `way` degrees further it is much too hot. Same as in PharOS.
    public var most: Int {
        switch self {
        case .processor, .graphics, .power: return 60
        case .heatsink: return 45
        case .memory, .speakers: return 55
        case .board, .thunderbolt, .wireless: return 58
        case .storage: return 50
        case .top, .battery: return 37
        case .bottom: return 38
        case .palm: return 35
        }
    }
    public var way: Int {
        switch self {
        case .processor, .graphics, .power: return 35
        case .board: return 32
        case .heatsink, .memory: return 30
        case .thunderbolt, .wireless: return 27
        case .storage, .speakers: return 25
        case .top, .bottom, .palm, .battery: return 10
        }
    }
    /// The coldest temperature one may ask for.
    public static let coldest = 20

    /// 0 up to what is expected of it, 1 where the fans are at full speed. What somebody asked for does not count, so red
    /// always means that it is really hot.
    public func excess(_ degrees: Double) -> Double { min(1, max(0, (degrees - Double(most)) / Double(way))) }
}

/// Finds the sensors this Mac has and reads them. Every Mac has others; a part without a sensor is not there at all.
public final class HeatSensors: @unchecked Sendable {
    public struct Reading: Sendable, Equatable {
        /// Degrees by the name of the sensor.
        public var sensors: [String: Double]
        public var now: Double { sensors.values.max() ?? 0 }
        public init(sensors: [String: Double]) { self.sensors = sensors }
    }

    /// The names Apple gives them in the system controller; the fourth letter tells what is measured, so a Mac of another
    /// year may use the same name for something else only where it is listed under its processor below.
    private static let common: [HeatPart: String] = [
        .heatsink: "Th1H Th2H", .top: "Ts1S", .bottom: "Ts0S", .palm: "Ts0P Ts1P Ts2S", .battery: "TB0T TB1T TB2T",
        .memory: "TM0P TM1P Tm02 Tm06 Tm08 Tm09 Tm0p Tm1p Tm2p", .storage: "TH0x TH0X TH1X", .board: "Tm0P TPCD",
        .power: "TGVP TCVP TMVR TPMP TPSP TCHP", .thunderbolt: "TTLD TTRD TT0D TT1D", .wireless: "TW0P", .speakers: "TaLC TaRC",
    ]
    /// Processor and graphics, by processor. The names of the cores were collected by the app Stats (exelban/stats, MIT).
    private static let chips: [String: (processor: String, graphics: String)] = [
        "Intel": ("TCXC TC0F TC0E TC0D", "TGDD TGDF TG0D TG1D TCGC"),
        "M1": ("Tp09 Tp0T Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b", "Tg05 Tg0D Tg0L Tg0T"),
        "M2": ("Tp1h Tp1t Tp1p Tp1l Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j", "Tg0f Tg0j"),
        "M3": ("Te05 Te0L Te0P Te0S Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E", "Tf14 Tf18 Tf19 Tf1A Tf24 Tf28 Tf29 Tf2A"),
        "M4": ("Te05 Te0S Te09 Te0H Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e", "Tg0G Tg0H Tg1U Tg1k Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k"),
        "M5": ("Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y", "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g"),
        "M6": ("Tp0j Tp0g Tp09 Tp07 Tp0m Tp0L Tp0I Tp0d Tp0E Tp0G Tp0b Tp05 Te07 Te08 Te09 Te0c Te0h Te0i", "Tg1e Tg0d Tg0c Tg0b Tg1c Tg1d Tg07 Tg1f Tg09 Tg0a Tg1g Tg1h"),
        "A18": ("Te05 Te0S Tp05 Tp0D", "Tg05 Tg0D Tg0L Tg0e"),
    ]

    private var keys: [HeatPart: [String]] = [:]
    /// Processor and graphics by the names macOS gives (M1); false: by the system controller.
    private var named = false
    /// A processor nobody knows yet: its cores are averaged, because a few of the unknown ones may be no temperature at all.
    private var unknown = false

    /// "Apple M5 Pro" → "M5"; Intel's own words → "Intel".
    static func family(_ brand: String) -> String {
        guard brand.hasPrefix("Apple ") else { return "Intel" }
        return String(brand.dropFirst(6).prefix { $0 != " " })
    }

    public init(brand: String = HeatSensors.text("machdep.cpu.brand_string")) {
        for (part, names) in Self.common { keys[part] = Self.present(names.split(separator: " ").map(String.init)) }
        let all = Self.namedSensors()
        if all.keys.contains(where: { $0.contains("ACC MTR Temp") }) {
            named = true
        } else if let chip = Self.chips[Self.family(brand)] {
            keys[.processor] = Self.present(chip.processor.split(separator: " ").map(String.init))
            keys[.graphics] = Self.present(chip.graphics.split(separator: " ").map(String.init))
        }
        if !named, keys[.processor]?.isEmpty ?? true {
            unknown = true
            var names = [CChar](repeating: 0, count: 5 * 1024)
            let count = Int(heat_smc_keys(CChar(UInt8(ascii: "T")), &names, 1024))
            let found = (0..<count).map { i in String(decoding: names[5 * i..<5 * i + 4].map { UInt8(bitPattern: $0) }, as: UTF8.self) }
            keys[.processor] = Self.present(found.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") })
            keys[.graphics] = Self.present(found.filter { $0.hasPrefix("Tg") })
        }
        keys = keys.filter { !$0.value.isEmpty }
    }

    public static func text(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// A sensor that is asleep or not connected says zero or nonsense.
    static func sane(_ degrees: Double) -> Bool { degrees > 5 && degrees < 130 }

    private static func value(_ key: String) -> Double? {
        var v = 0.0
        return heat_smc_read(key, &v) ? v : nil
    }
    private static func present(_ names: [String]) -> [String] { names.filter { value($0) != nil } }

    private static func namedSensors() -> [String: Double] {
        final class Box { var all: [String: Double] = [:] }
        let box = Box()
        heat_named_sensors({ context, name, degrees in
            guard let context, let name else { return }
            Unmanaged<Box>.fromOpaque(context).takeUnretainedValue().all[String(cString: name)] = degrees
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.all
    }

    public func read() -> [HeatPart: Reading] {
        var out: [HeatPart: Reading] = [:]
        for (part, names) in keys {
            var values = names.reduce(into: [String: Double]()) { all, key in if let v = Self.value(key), Self.sane(v) { all[key] = v } }
            if unknown, part == .processor || part == .graphics, !values.isEmpty {
                values = ["average": values.values.reduce(0, +) / Double(values.count)]
            }
            if !values.isEmpty { out[part] = Reading(sensors: values) }
        }
        if named {
            let all = Self.namedSensors().filter { Self.sane($0.value) }
            let cores = all.filter { $0.key.contains("ACC MTR Temp") }, graphics = all.filter { $0.key.hasPrefix("GPU MTR Temp") }
            if !cores.isEmpty { out[.processor] = Reading(sensors: cores) }
            if !graphics.isEmpty { out[.graphics] = Reading(sensors: graphics) }
        }
        return out
    }
}

/// One fan as the system controller tells it.
public struct FanReading: Sendable, Equatable, Identifiable {
    public var id: Int
    public var now: Double
    public var slowest: Double
    public var fastest: Double
    /// Somebody else than macOS decides about it.
    public var byHand: Bool
    /// The speed it is told to have; macOS's own choice as long as nobody else decides.
    public var asked: Double

    public init(id: Int, now: Double, slowest: Double, fastest: Double, byHand: Bool, asked: Double? = nil) {
        self.id = id; self.now = now; self.slowest = slowest; self.fastest = fastest; self.byHand = byHand; self.asked = asked ?? now
    }

    /// The part of the way from the slowest speed to the fastest.
    public var level: Double { part(now) }
    public var askedLevel: Double { part(asked) }
    private func part(_ speed: Double) -> Double { min(1, max(0, (speed - slowest) / (fastest - slowest))) }

    static func number(_ key: String) -> Double? {
        var v = 0.0
        return heat_smc_read(key, &v) ? v : nil
    }
    /// Who decides is told by "F0Md", from the M5 on by "F0md".
    public static func modeKey(_ fan: Int) -> String? { ["F\(fan)Md", "F\(fan)md"].first { number($0) != nil } }

    /// All fans; empty on a Mac without one (MacBook Air).
    public static func all() -> [FanReading] {
        (0..<Int(number("FNum") ?? 0)).compactMap { i in
            guard let now = number("F\(i)Ac"), let least = number("F\(i)Mn"), let most = number("F\(i)Mx"), most > least else { return nil }
            return FanReading(id: i, now: now, slowest: least, fastest: most, byHand: modeKey(i).flatMap(number) == 1, asked: number("F\(i)Tg"))
        }
    }
}

/// How fast the fans should turn. Heat is followed slowly: a processor jumps to 100 degrees and back within seconds, and
/// nobody should hear that. The same arithmetic as pharos-fans.c.
public struct FanLaw: Sendable {
    public static let warming = 15.0, cooling = 30.0
    private var heat: [HeatPart: Double] = [:]
    private var pressure = 0.0
    public init() {}

    /// 0 … 1, `since` seconds after the last call. `targets`: temperatures somebody asked for, colder than usual.
    public mutating func demand(_ now: [HeatPart: Double], pressed: Double, targets: [HeatPart: Int], since: Double) -> Double {
        var most = 0.0
        for (part, degrees) in now {
            let old = heat[part] ?? degrees
            let value = old + (degrees - old) * min(1, since / (degrees > old ? Self.warming : Self.cooling))
            heat[part] = value
            most = max(most, min(1, (value - Double(targets[part] ?? part.most)) / Double(part.way)))
        }
        pressure += (pressed - pressure) * min(1, since / (pressed > pressure ? Self.warming : Self.cooling))
        return max(most * most, pressure)
    }

    /// Macs with an Intel processor allow each group of parts so much power and slow down hard once it is used up; the
    /// fans are at full speed before that. E: allowed, F: used, T: how hard it slows down. Others do not tell.
    public static func pressed() -> Double {
        guard groups else { return 0 }
        var most = 0.0
        for i in 0..<8 {
            if let brake = FanReading.number("PZ\(i)T"), brake > 0 { return 1 }
            if let allowed = FanReading.number("PZ\(i)E"), allowed > 0, let used = FanReading.number("PZ\(i)F") {
                most = max(most, min(1, (used / allowed - 0.5) / 0.4))
            }
        }
        return most
    }
    private static let groups = HeatSensors.family(HeatSensors.text("machdep.cpu.brand_string")) == "Intel"

    public static func towards(_ from: Double, _ to: Double, up: Double, down: Double) -> Double {
        to > from ? min(to, from + up) : max(to, from - down)
    }
}

/// What the user wants of the fans, as the app tells the helper.
public enum FanWish: Equatable, Sendable {
    case automatic
    /// 0 … 1
    case hand(Double)
    /// macOS steers no longer; every part is kept at its temperature, those not named at the usual one.
    case targets([HeatPart: Int])

    public var json: JSONValue {
        switch self {
        case .automatic: return ["mode": "auto"]
        case .hand(let level): return ["mode": "hand", "level": .num(level)]
        case .targets(let all):
            return ["mode": "targets", "targets": .object(Dictionary(uniqueKeysWithValues: all.map { ($0.key.rawValue, JSONValue.num($0.value)) }))]
        }
    }

    public init?(json: JSONValue) {
        switch json["mode"]?.stringValue {
        case "auto": self = .automatic
        case "hand":
            guard let level = json["level"]?.doubleValue, level.isFinite else { return nil }
            self = .hand(min(1, max(0, level)))
        case "targets":
            var all: [HeatPart: Int] = [:]
            for (name, value) in json["targets"]?.objectValue ?? [:] {
                guard let part = HeatPart(rawValue: name), let degrees = value.intValue else { return nil }
                all[part] = min(part.most, max(HeatPart.coldest, degrees))
            }
            self = .targets(all)
        default: return nil
        }
    }
}
