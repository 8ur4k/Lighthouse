import Foundation
import SwiftUI
import AppKit
import LighthouseKit
import LighthouseReplayKit

/// Lighthouse 2.0 is modular: the app itself is only Overview, Self Control and the Assistant; every other section is
/// a module the user adds or removes in the Modules window. Nothing is installed on a new install. A removed module
/// starts nothing, shows nothing (sidebar, Overview cards, AI tools, attention marks) and gives back what only it used:
/// its services are removed and macOS permissions no other module needs are reset.
enum LHModule: String, CaseIterable, Identifiable, Codable, Sendable {
    case network, performance, storage, devices, sound, wheel, heat, security, rules, installs, lab, dpi, replay, connect
    var id: String { rawValue }

    var section: AppSection {
        switch self {
        case .network: return .network
        case .performance: return .performance
        case .storage: return .storage
        case .devices: return .devices
        case .sound: return .sound
        case .wheel: return .wheel
        case .heat: return .heat
        case .security: return .security
        case .rules: return .rules
        case .installs: return .installs
        case .lab: return .lab
        case .dpi: return .dpi
        case .replay: return .replay
        case .connect: return .connect
        }
    }

    init?(section: AppSection) {
        guard let m = LHModule.allCases.first(where: { $0.section == section }) else { return nil }
        self = m
    }

    var title: String { section.title }
    var symbol: String { section.symbol }
    var tint: Color { section.tint }

    var summary: String {
        switch self {
        case .network: return String(localized: "Which app sends how much data where, live connections, domains, history and packets; blocking or slowing an app.")
        case .performance: return String(localized: "Everything that slows the Mac down, with the reason: apps, processes, CPU, memory, GPU and energy.")
        case .storage: return String(localized: "A ring map of the disk, previews, duplicates and safe cleanup suggestions.")
        case .devices: return String(localized: "Bluetooth devices and their batteries, nearby device radar, USB, displays, camera and microphone use.")
        case .sound: return String(localized: "A volume for every app, drawn like Control Center, and microphone priority.")
        case .wheel: return String(localized: "One notch of the mouse wheel is always one whole step: no lost or skipped items in games, in the apps you choose.")
        case .heat: return String(localized: "A heat map of the inside of this Mac, the temperature of every part, and the speed of the fans, by itself or by hand.")
        case .security: return String(localized: "Suspicious startup items, browser extensions, privacy permissions and security settings.")
        case .rules: return String(localized: "Internet blocks, speed limits, domain blocks and alert rules.")
        case .installs: return String(localized: "Records what an installer really puts on the Mac and removes it without leftovers.")
        case .lab: return String(localized: "Opens a file in a throwaway virtual Mac and reports what it did there.")
        case .dpi: return String(localized: "Opens sites your internet provider filters, without a VPN.")
        case .replay: return String(localized: "Keeps the last minutes of the screen, so a moment can be saved after it happened.")
        case .connect: return String(localized: "One mouse, one keyboard and one clipboard for this Mac and the computers beside it, with PharOS or Lighthouse.")
        }
    }

    /// Modules this one cannot work without; they are added with it and it is removed with them.
    var requires: [LHModule] {
        switch self {
        case .rules: return [.network]
        default: return []
        }
    }

    /// What it needs from macOS or Lighthouse, shown as tags on its card.
    var needs: [ModuleNeed] {
        switch self {
        case .network: return [ModuleNeed(.helper, optional: true)]
        case .performance: return []
        case .storage: return [ModuleNeed(.fullDiskAccess)]
        case .devices: return [ModuleNeed(.bluetooth)]
        case .sound: return [ModuleNeed(.systemAudio)]
        case .wheel: return [ModuleNeed(.accessibility)]
        case .heat: return [ModuleNeed(.helper, optional: true)]   // only to set the fans
        case .security: return [ModuleNeed(.fullDiskAccess)]
        case .rules: return [ModuleNeed(.helper)]
        case .installs: return [ModuleNeed(.helper), ModuleNeed(.helperDiskAccess)]
        case .lab: return [ModuleNeed(.virtualization), ModuleNeed(.largeDisk)]
        case .dpi: return [ModuleNeed(.dpiService)]
        case .replay: return [ModuleNeed(.replayService), ModuleNeed(.replayScreen), ModuleNeed(.replayMic, optional: true)]
        case .connect: return [ModuleNeed(.connectService), ModuleNeed(.connectAccess)]
        }
    }

    /// Order in the sidebar and the Modules window.
    static var ordered: [LHModule] {
        #if arch(x86_64)
        return allCases.filter { $0 != .lab }   // Apple runs macOS in a virtual machine only on its own chips
        #else
        return allCases
        #endif
    }
}

struct ModuleNeed: Hashable {
    var capability: ModuleCapability
    var optional = false
    init(_ c: ModuleCapability, optional: Bool = false) { capability = c; self.optional = optional }
}

/// Something a module needs. Permissions are given to Lighthouse once and shared by every module that needs them:
/// a second module asking for the screen shows a green tag and asks nothing again.
enum ModuleCapability: String, CaseIterable, Identifiable, Hashable, Sendable {
    case fullDiskAccess, bluetooth, systemAudio, accessibility, helper, helperDiskAccess, dpiService, replayService, replayScreen, replayMic, connectService, connectAccess, virtualization, largeDisk
    var id: String { rawValue }

    enum Kind { case permission, service, info }
    var kind: Kind {
        switch self {
        case .fullDiskAccess, .bluetooth, .systemAudio, .accessibility, .helperDiskAccess, .replayScreen, .replayMic, .connectAccess: return .permission
        case .helper, .dpiService, .replayService, .connectService: return .service
        case .virtualization, .largeDisk: return .info
        }
    }

    var title: String {
        switch self {
        case .fullDiskAccess: return String(localized: "Full Disk Access")
        case .bluetooth: return "Bluetooth"
        case .systemAudio: return String(localized: "System Audio Recording")
        case .accessibility: return String(localized: "Accessibility")
        case .helper: return String(localized: "Helper Service")
        case .helperDiskAccess: return String(localized: "Helper Full Disk Access")
        case .dpiService: return String(localized: "DPI Service")
        case .replayService: return String(localized: "Replay Service")
        case .replayScreen: return String(localized: "Screen Recording")
        case .replayMic: return String(localized: "Microphone")
        case .connectService: return String(localized: "Connect Service")
        case .connectAccess: return String(localized: "Accessibility")
        case .virtualization: return String(localized: "Virtual Machine")
        case .largeDisk: return String(localized: "~100 GB Disk")
        }
    }

    var symbol: String {
        switch self {
        case .fullDiskAccess: return "externaldrive.fill.badge.checkmark"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .systemAudio: return "speaker.wave.2.fill"
        case .accessibility: return "accessibility"
        case .helper: return "lock.shield.fill"
        case .helperDiskAccess: return "externaldrive.badge.person.crop"
        case .dpiService: return "globe.europe.africa.fill"
        case .replayService: return "record.circle"
        case .replayScreen: return "rectangle.dashed.badge.record"
        case .replayMic: return "mic.fill"
        case .connectService: return "desktopcomputer.and.macbook"
        case .connectAccess: return "accessibility"
        case .virtualization: return "macwindow.on.rectangle"
        case .largeDisk: return "internaldrive"
        }
    }

    var explanation: String {
        switch self {
        case .fullDiskAccess: return String(localized: "macOS permission given to Lighthouse: read every folder (Mail, Safari, system settings).")
        case .bluetooth: return String(localized: "macOS permission given to Lighthouse: see Bluetooth devices.")
        case .systemAudio: return String(localized: "macOS permission given to Lighthouse: hear each app's sound to play it again at another volume.")
        case .accessibility: return String(localized: "macOS permission given to Lighthouse: change mouse wheel movements before apps get them.")
        case .helper: return String(localized: "Lighthouse's background service with administrator rights. Installing it asks for your Mac password.")
        case .helperDiskAccess: return String(localized: "Full Disk Access for the helper service, given in System Settings.")
        case .dpiService: return String(localized: "A separate background service with administrator rights. Installing it asks for your Mac password.")
        case .replayService: return String(localized: "A background service that keeps recording while Lighthouse is closed. Its permissions belong to it, not to Lighthouse.")
        case .replayScreen: return String(localized: "Screen recording permission of the Replay service.")
        case .replayMic: return String(localized: "Microphone permission of the Replay service (only when the microphone is recorded).")
        case .connectService: return String(localized: "A background service that starts when you log in and works while Lighthouse is closed. Its permission belongs to it, not to Lighthouse.")
        case .connectAccess: return String(localized: "Accessibility permission of the Connect service: move the pointer, press keys, and take mouse and keyboard along to the other computer.")
        case .virtualization: return String(localized: "Runs a virtual Mac. Needs no permission.")
        case .largeDisk: return String(localized: "The virtual Mac takes about 100 GB of free space.")
        }
    }

    /// The tag belongs to a background service, so its permission is granted to that service, not to Lighthouse.
    var belongsToService: Bool { self == .replayScreen || self == .replayMic || self == .connectAccess || self == .helperDiskAccess }
}

/// The set of installed modules, kept in UserDefaults (`installedModules`).
@MainActor
@Observable
final class ModuleRegistry {
    private(set) var installed: Set<LHModule> = []
    /// Modules being removed right now (services, permissions).
    var removing: Set<LHModule> = []
    /// Modules started at least once in this run (some engines start once and later only resume).
    @ObservationIgnored var started: Set<LHModule> = []
    @ObservationIgnored private let key = "installedModules"

    var installedOrdered: [LHModule] { LHModule.ordered.filter { installed.contains($0) } }
    var notInstalled: [LHModule] { LHModule.ordered.filter { !installed.contains($0) } }

    func contains(_ m: LHModule) -> Bool { installed.contains(m) }

    /// Reads the stored set. A copy from before modules (1.x, set up already) keeps what it used: every module, but
    /// DPI, Replay and the Lab only if they were set up. A new install starts empty. Demo mode: every module, or the
    /// list given with `--demo-modules a,b` (`none` for none); never stored.
    func load(existingUser: Bool) {
        if WT.isDemo {
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--demo-modules"), i + 1 < args.count {
                installed = Set(args[i + 1].split(separator: ",").compactMap { LHModule(rawValue: String($0)) })
            } else {
                installed = Set(LHModule.ordered)
            }
            return
        }
        let d = UserDefaults.standard
        if let stored = d.stringArray(forKey: key) {
            installed = Set(stored.compactMap(LHModule.init(rawValue:)))
            return
        }
        if existingUser {
            var set = Set(LHModule.ordered)
            set.subtract([.wheel, .heat, .connect])   // came after modules: nobody used them before
            let fm = FileManager.default
            if !fm.fileExists(atPath: DPI.plistPath) && !fm.fileExists(atPath: DPI.installPath) { set.remove(.dpi) }
            if !fm.fileExists(atPath: Replay.plistURL.path) && !fm.fileExists(atPath: Replay.bundleURL.path) { set.remove(.replay) }
            if !fm.fileExists(atPath: Lab.dir.path) { set.remove(.lab) }
            installed = set
        } else {
            installed = []
        }
        save()
    }

    func insert(_ m: LHModule) { installed.insert(m); save() }
    func remove(_ m: LHModule) { installed.remove(m); save() }

    private func save() {
        guard !WT.isDemo else { return }
        UserDefaults.standard.set(installedOrdered.map(\.rawValue), forKey: key)
    }
}
