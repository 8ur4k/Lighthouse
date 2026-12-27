import SwiftUI

/// How hard one feature of Lighthouse may work. NORMAL is how every feature worked before Self Control existed.
enum LoadMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case lite, eco, normal, ultra, monster
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var rank: Int { LoadMode.allCases.firstIndex(of: self) ?? 2 }
    var color: Color {
        switch self {
        case .lite: return .mint
        case .eco: return .green
        case .normal: return .wtAccent
        case .ultra: return .orange
        case .monster: return .red
        }
    }
    var symbol: String {
        switch self {
        case .lite: return "leaf"
        case .eco: return "leaf.arrow.triangle.circlepath"
        case .normal: return "circle.circle"
        case .ultra: return "hare"
        case .monster: return "flame"
        }
    }
    var summary: String {
        switch self {
        case .lite: return String(localized: "The least load: slowest refresh, the Mac barely notices Lighthouse.")
        case .eco: return String(localized: "Saves energy: refreshes less often, details stay.")
        case .normal: return String(localized: "Works the way Lighthouse always has.")
        case .ultra: return String(localized: "Faster and more detailed, at a higher cost.")
        case .monster: return String(localized: "Everything at the maximum: the most detail and the most load.")
        }
    }
}

/// One feature of Lighthouse as Self Control shows it: what it costs, whether it can be turned off, which modes it has.
enum SelfFeature: String, CaseIterable, Identifiable, Codable, Sendable {
    case interface, system, processes, network, security, devices, mixer, wheel, installs, storage, helper, dpi, replay, connect, lab, ai, updates, selfControl, modules, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .interface: return String(localized: "Interface")
        case .system: return String(localized: "System monitor")
        case .processes: return String(localized: "Process monitor")
        case .network: return String(localized: "Network monitor")
        case .security: return String(localized: "Security watch")
        case .devices: return String(localized: "Device watch")
        case .mixer: return String(localized: "Sound Mixer")
        case .wheel: return String(localized: "Mouse Wheel")
        case .installs: return String(localized: "Install Detective")
        case .storage: return String(localized: "Storage scans")
        case .helper: return String(localized: "Helper service (root)")
        case .dpi: return "DPI Bypass"
        case .replay: return "Replay Buffer"
        case .connect: return "PharOS Connect"
        case .lab: return String(localized: "Analysis Lab")
        case .ai: return String(localized: "AI & MCP")
        case .updates: return String(localized: "Update checks")
        case .selfControl: return String(localized: "Self Control")
        case .modules: return String(localized: "Your modules")
        case .other: return String(localized: "Other work")
        }
    }

    var symbol: String {
        switch self {
        case .interface: return "macwindow"
        case .system: return "cpu"
        case .processes: return "list.bullet.rectangle"
        case .network: return "network"
        case .security: return "lock.shield.fill"
        case .devices: return "cable.connector"
        case .mixer: return "slider.vertical.3"
        case .wheel: return "computermouse.fill"
        case .installs: return "shippingbox.and.arrow.backward.fill"
        case .storage: return "internaldrive.fill"
        case .helper: return "gearshape.2.fill"
        case .dpi: return "globe.europe.africa.fill"
        case .replay: return "record.circle"
        case .connect: return "desktopcomputer.and.macbook"
        case .lab: return "testtube.2"
        case .ai: return "sparkles"
        case .updates: return "arrow.down.circle"
        case .selfControl: return "waveform.path.ecg"
        case .modules: return "puzzlepiece.extension.fill"
        case .other: return "ellipsis.circle"
        }
    }

    var tint: Color {
        switch self {
        case .interface: return .teal
        case .system: return .orange
        case .processes: return .yellow
        case .network: return .blue
        case .security: return .red
        case .devices: return .purple
        case .mixer: return .cyan
        case .wheel: return .green
        case .installs: return .brown
        case .storage: return .pink
        case .helper: return .gray
        case .dpi: return .mint
        case .replay: return Color(red: 1, green: 0.35, blue: 0.35)
        case .connect: return .pharos
        case .lab: return .orange
        case .ai: return .indigo
        case .updates: return .green
        case .selfControl: return .wtAccent
        case .modules: return .orange
        case .other: return .secondary
        }
    }

    /// Where it runs, shown under the name.
    var place: String {
        switch self {
        case .helper: return String(localized: "Own process, runs as root")
        case .dpi: return String(localized: "Own process, runs as root")
        case .replay: return String(localized: "Own process (Lighthouse Replay)")
        case .connect: return String(localized: "Own process (Lighthouse Connect)")
        case .lab: return String(localized: "Own process (Lighthouse Lab) and its virtual machine")
        case .interface: return String(localized: "Main thread of the app")
        case .modules: return String(localized: "Inside the app, and native modules' own programs")
        default: return String(localized: "Inside the Lighthouse app")
        }
    }

    var about: String {
        switch self {
        case .interface: return String(localized: "Drawing the window: live numbers, charts, lists and animations. Costs most while a busy screen is open.")
        case .system: return String(localized: "Reads CPU, memory, GPU, disk and battery for Overview, Performance and alerts.")
        case .processes: return String(localized: "Reads every running process (CPU, memory, energy, disk) for the app lists and the process audit.")
        case .network: return String(localized: "Runs nettop and counts every app's traffic, connections and data usage history.")
        case .security: return String(localized: "Watches startup items and checks running processes for risks.")
        case .devices: return String(localized: "Watches Bluetooth, USB, displays and camera/microphone use.")
        case .mixer: return String(localized: "Per-app volume, mute and output, and microphone priority (Core Audio).")
        case .wheel: return String(localized: "Turns every notch of the mouse wheel into one whole step. Works only while something scrolls.")
        case .installs: return String(localized: "Notices installs and records what they put on the Mac; heavy only while a recording runs. After a report it follows the app's files for a few days (light file notices).")
        case .storage: return String(localized: "Disk scans, cleanup and duplicate search. Runs only when you start it.")
        case .helper: return String(localized: "Firewall rules, speed limits, packet capture and file activity (fs_usage). Needed by Network, Rules and Install Detective.")
        case .dpi: return String(localized: "Relays web traffic to get around DPI blocks. The traffic it carries belongs to other apps and is not counted here.")
        case .replay: return String(localized: "Records the screen and sound into a rolling buffer so you can save the last minutes.")
        case .connect: return String(localized: "Shares mouse, keyboard, clipboard and files with the computers beside this Mac.")
        case .lab: return String(localized: "Runs a throwaway virtual Mac for an analysis. Heavy while a lab window is open, nothing otherwise.")
        case .ai: return String(localized: "The assistant's requests to DeepSeek and the MCP connection for AI apps.")
        case .updates: return String(localized: "Reads the update feed on GitHub every 10 minutes, on wake and when the app comes to the front.")
        case .selfControl: return String(localized: "This screen's own measurements.")
        case .modules: return String(localized: "The modules you made or installed: their JavaScript inside Lighthouse and the programs of modules with a native part.")
        case .other: return String(localized: "Work inside Lighthouse that belongs to no single feature: activity log, insights, small system tools.")
        }
    }

    /// Can be switched off from Self Control.
    var canToggle: Bool {
        switch self {
        case .system, .processes, .network, .security, .devices, .mixer, .wheel, .installs, .dpi, .replay, .connect, .ai, .updates: return true
        default: return false
        }
    }

    /// Modes this feature has; empty = it has nothing to tune.
    var modes: [LoadMode] {
        switch self {
        case .interface, .system, .processes, .security, .devices, .mixer, .replay, .selfControl: return LoadMode.allCases
        case .network: return [.lite, .eco, .normal]
        default: return []
        }
    }

    var section: AppSection? {
        switch self {
        case .system, .processes: return .performance
        case .network: return .network
        case .security: return .security
        case .devices: return .devices
        case .mixer: return .sound
        case .wheel: return .wheel
        case .installs: return .installs
        case .storage: return .storage
        case .dpi: return .dpi
        case .replay: return .replay
        case .connect: return .connect
        case .lab: return .lab
        case .ai: return .assistant
        default: return nil
        }
    }

    /// Why a mode is missing.
    var noModesReason: String {
        switch self {
        case .network: return String(localized: "nettop cannot measure more often than once a second, so ULTRA and MONSTER would change nothing.")
        case .storage: return String(localized: "Runs only when you start a scan; there is nothing to tune in between.")
        case .helper: return String(localized: "Does only what other features ask of it; their modes decide its load.")
        case .dpi: return String(localized: "Works only while apps connect; it has no refresh rate to tune.")
        case .wheel: return String(localized: "Works only while something scrolls; it has no refresh rate to tune.")
        case .connect: return String(localized: "Works only while a connected computer is on; it has no refresh rate to tune.")
        case .installs: return String(localized: "Waits for system notifications at no cost; a recording needs full detail to be complete.")
        case .lab: return String(localized: "Runs only while you use the lab; close its window to stop it.")
        case .ai: return String(localized: "Works only when you or an AI app ask something.")
        case .updates: return String(localized: "One small file every 10 minutes; there is nothing to save.")
        default: return String(localized: "Has no settings that change its load.")
        }
    }

    /// What changes in `mode`.
    func effect(_ mode: LoadMode) -> String {
        switch (self, mode) {
        case (.interface, .lite): return String(localized: "The window refreshes every 3 s. Live numbers and charts move in steps; the least drawing work.")
        case (.interface, .eco): return String(localized: "The window refreshes every 2 s. Charts are a little less smooth.")
        case (.interface, .normal): return String(localized: "The window refreshes once a second.")
        case (.interface, .ultra): return String(localized: "The window refreshes twice a second: smoother live numbers, about twice the drawing work.")
        case (.interface, .monster): return String(localized: "The window refreshes four times a second: the smoothest view and the most drawing work, noticeable on older Macs.")

        case (.system, .lite): return String(localized: "Measures every 5 s. Charts cover 25 minutes in coarse steps; short spikes can be missed.")
        case (.system, .eco): return String(localized: "Measures every 2 s. Charts cover 10 minutes.")
        case (.system, .normal): return String(localized: "Measures every second. Charts cover 5 minutes.")
        case (.system, .ultra): return String(localized: "Measures twice a second: catches short spikes, charts cover 2.5 minutes.")
        case (.system, .monster): return String(localized: "Measures four times a second: catches the shortest spikes, charts cover just over a minute.")

        case (.processes, .lite): return String(localized: "Reads every process every 8 s. App lists react slowly and short bursts are averaged away.")
        case (.processes, .eco): return String(localized: "Reads every process every 4 s.")
        case (.processes, .normal): return String(localized: "Reads every process every 2 s.")
        case (.processes, .ultra): return String(localized: "Reads every process every second: lists follow changes at once.")
        case (.processes, .monster): return String(localized: "Reads every process twice a second: the most detail; reading hundreds of processes each time costs noticeable CPU.")

        case (.network, .lite): return String(localized: "nettop reports every 5 s. Live speeds are 5‑second averages; totals and history stay exact.")
        case (.network, .eco): return String(localized: "nettop reports every 2 s. Totals and history stay exact.")
        case (.network, .normal): return String(localized: "nettop reports every second.")

        case (.security, .lite): return String(localized: "Checks running processes every 5 minutes. The startup item watch stays instant.")
        case (.security, .eco): return String(localized: "Checks running processes every 2 minutes.")
        case (.security, .normal): return String(localized: "Checks running processes every 45 s.")
        case (.security, .ultra): return String(localized: "Checks running processes every 20 s.")
        case (.security, .monster): return String(localized: "Checks running processes every 10 s: a suspicious process is seen soonest.")

        case (.devices, .lite): return String(localized: "Bluetooth and USB every 48 s, camera and microphone use every 8 s.")
        case (.devices, .eco): return String(localized: "Bluetooth and USB every 24 s, camera and microphone use every 4 s.")
        case (.devices, .normal): return String(localized: "Bluetooth and USB every 12 s, camera and microphone use every 2 s.")
        case (.devices, .ultra): return String(localized: "Bluetooth and USB every 6 s, camera and microphone use every second.")
        case (.devices, .monster): return String(localized: "Bluetooth and USB every 3 s, camera and microphone use twice a second.")

        case (.mixer, .lite): return String(localized: "Safety check every 8 s, level meters 4 times a second. Core Audio changes still arrive at once.")
        case (.mixer, .eco): return String(localized: "Safety check every 4 s, level meters 8 times a second.")
        case (.mixer, .normal): return String(localized: "Safety check every 2 s, level meters 12 times a second.")
        case (.mixer, .ultra): return String(localized: "Safety check every second, level meters 24 times a second.")
        case (.mixer, .monster): return String(localized: "Safety check twice a second, level meters 30 times a second.")

        case (.replay, .lite): return String(localized: "720p, 30 fps, low quality: the least CPU, GPU and disk writing. A mode change restarts the buffer.")
        case (.replay, .eco): return String(localized: "1080p, 30 fps, fair quality. A mode change restarts the buffer.")
        case (.replay, .normal): return String(localized: "Your own Replay Buffer settings.")
        case (.replay, .ultra): return String(localized: "1440p, 60 fps, high quality: sharper clips, more disk writing. A mode change restarts the buffer.")
        case (.replay, .monster): return String(localized: "The display's own resolution, 60 fps, highest quality: the best clips and the most CPU, GPU and disk use.")

        case (.selfControl, .lite): return String(localized: "Measures every 4 s, only while this screen is open.")
        case (.selfControl, .eco): return String(localized: "Measures every 2 s, only while this screen is open.")
        case (.selfControl, .normal): return String(localized: "Measures every second while open and every 10 s in the background.")
        case (.selfControl, .ultra): return String(localized: "Measures twice a second while open and every 5 s in the background.")
        case (.selfControl, .monster): return String(localized: "Measures four times a second while open and every 2 s in the background.")
        default: return noModesReason
        }
    }

    /// What turning it off does.
    var offEffect: String {
        switch self {
        case .system: return String(localized: "CPU, memory, GPU, disk and battery figures freeze; Overview, Performance and the alerts based on them stop.")
        case .processes: return String(localized: "App and process lists, per-app CPU, memory and energy, the process audit and their alerts stop.")
        case .network: return String(localized: "Per-app traffic, connections, data usage history and data-limit rules stop; traffic in this time is not recorded. Block and limit rules keep working (the helper keeps them).")
        case .security: return String(localized: "New startup items are no longer reported and the process audit stops. The Security screen keeps the last scan.")
        case .devices: return String(localized: "Device lists freeze; new USB devices, Bluetooth connections and camera or microphone use are no longer reported.")
        case .mixer: return String(localized: "Per-app volume, mute and output stop (apps play at their own volume) and microphone priority is off.")
        case .wheel: return String(localized: "The wheel scrolls macOS's own way again: slow notches may be lost in games, fast ones skip items.")
        case .installs: return String(localized: "Installs are no longer noticed automatically; you can still start a recording by hand.")
        case .dpi: return String(localized: "The relay stops: blocked sites may not open. The service stays installed.")
        case .replay: return String(localized: "Recording stops and the buffer is deleted; nothing can be saved until it is on again.")
        case .connect: return String(localized: "The other computers can no longer reach this Mac, and the pointer stops at the edge of the screen.")
        case .ai: return String(localized: "AI apps can no longer connect over MCP. The in-app assistant keeps working.")
        case .updates: return String(localized: "New versions are no longer looked for; check by hand in Settings › Updates.")
        default: return ""
        }
    }
}

/// The seven steps every measured value is placed on.
enum ImpactLevel: Int, Comparable, CaseIterable, Sendable {
    case none, veryLow, low, normal, high, veryHigh, critical
    static func < (a: ImpactLevel, b: ImpactLevel) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .none: return String(localized: "No impact")
        case .veryLow: return String(localized: "Very little")
        case .low: return String(localized: "Little")
        case .normal: return String(localized: "Moderate")
        case .high: return String(localized: "A lot")
        case .veryHigh: return String(localized: "Very much")
        case .critical: return String(localized: "Critical")
        }
    }

    var color: Color {
        switch self {
        case .none: return .gray
        case .veryLow: return .mint
        case .low: return .green
        case .normal: return Color(red: 0.55, green: 0.85, blue: 0.3)
        case .high: return .yellow
        case .veryHigh: return .orange
        case .critical: return .red
        }
    }

    /// What it means for the Mac.
    var meaning: String {
        switch self {
        case .none: return String(localized: "Cannot be noticed at all.")
        case .veryLow: return String(localized: "Measurable, but the Mac does not feel it.")
        case .low: return String(localized: "A light, everyday load.")
        case .normal: return String(localized: "Noticeable in the numbers, not in use.")
        case .high: return String(localized: "Can take battery, warmth or speed from other apps.")
        case .veryHigh: return String(localized: "Slows other work down; worth a lighter mode.")
        case .critical: return String(localized: "Takes a large part of the Mac: turn it down or off.")
        }
    }

    func raised(_ by: Int) -> ImpactLevel { ImpactLevel(rawValue: min(ImpactLevel.critical.rawValue, rawValue + by)) ?? .critical }
}

enum SelfMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, gpu, network, disk, energy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cpu: return String(localized: "CPU")
        case .memory: return String(localized: "Memory")
        case .gpu: return String(localized: "GPU")
        case .network: return String(localized: "Network")
        case .disk: return String(localized: "Disk")
        case .energy: return String(localized: "Energy")
        }
    }
    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .gpu: return "cube.transparent"
        case .network: return "arrow.up.arrow.down"
        case .disk: return "internaldrive"
        case .energy: return "bolt.fill"
        }
    }
}
