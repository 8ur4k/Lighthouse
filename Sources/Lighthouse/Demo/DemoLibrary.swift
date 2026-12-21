import Foundation

extension DemoData {
    /// Made-up community library entries (demo only: nothing is downloaded).
    static var libraryEntries: [LibraryEntry] {
        func e(_ id: String, _ name: String, _ v: String, _ d: String, _ a: String, _ icon: String, _ color: String, _ p: ModulePermissions, _ c: ModuleKind = .tools) -> LibraryEntry {
            LibraryEntry(id: id, name: name, version: v, description: d, author: a, icon: icon, color: color, permissions: p,
                         download: "https://github.com/example/lighthouse-modules/releases/download/\(id)-\(v)/\(id).lhmodule",
                         sha256: String(repeating: "0", count: 64), size: 24_000, source: "https://github.com/example/lighthouse-modules/tree/main/modules/\(id)", category: c.rawValue)
        }
        return [
            e("io.github.ada-example.pomodoro", "Focus Timer", "1.2.0", "25-minute focus sessions with a short break and a notification.", "Ada Example", "timer", "red",
              ModulePermissions(notifications: true, storage: true)),
            e("io.github.sam-sample.weather", "Weather Strip", "0.9.1", "Today's weather on the Overview, from the Open-Meteo service.", "Sam Sample", "cloud.sun.fill", "blue",
              ModulePermissions(storage: true, network: ["api.open-meteo.com"]), .other),
            e("io.github.kim-demo.battery-log", "Battery Diary", "2.0.0", "Keeps a week of charge levels and shows how fast the battery drains.", "Kim Demo", "battery.75percent", "green",
              ModulePermissions(system: true, storage: true, native: true)),
            e("io.github.lee-placeholder.heavy-apps", "Heavy Apps", "1.0.3", "Lists apps that keep a core busy for minutes and tells you once.", "Lee Placeholder", "flame.fill", "orange",
              ModulePermissions(processes: true, notifications: true), .security),
        ]
    }
}
