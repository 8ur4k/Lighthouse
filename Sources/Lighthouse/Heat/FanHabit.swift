import Foundation

/// How fast macOS turns the fans of this Mac when it is this warm. It tells its own speed only while it steers; once
/// somebody else does, there is nothing left to read. So it is watched while it steers, and remembered in steps of 5 degrees.
struct FanHabit: Codable, Equatable {
    static let step = 5.0
    /// 0 … 1 by the lower end of the step.
    private(set) var seen: [Int: Double] = [:]

    private static func place(_ degrees: Double) -> Int { Int((degrees / step).rounded(.down) * step) }

    mutating func learn(_ degrees: Double, _ level: Double) {
        let at = Self.place(degrees), old = seen[at]
        seen[at] = ((old.map { $0 + (level - $0) * 0.2 } ?? level) * 1000).rounded() / 1000
    }

    /// Nothing before macOS was seen at all. `sure`: it was seen this warm, or both warmer and colder.
    func level(_ degrees: Double) -> (level: Double, sure: Bool)? {
        let at = Self.place(degrees)
        if let known = seen[at] { return (known, true) }
        let below = seen.keys.filter { $0 < at }.max(), above = seen.keys.filter { $0 > at }.min()
        if let below, let above, let a = seen[below], let b = seen[above] {
            return (a + (b - a) * Double(at - below) / Double(above - below), true)
        }
        return (below ?? above).flatMap { seen[$0] }.map { ($0, false) }
    }
}
