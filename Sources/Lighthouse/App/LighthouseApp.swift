import SwiftUI
import AppKit
import LighthouseKit
import LighthouseReplayKit

@main
struct LighthouseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let app: AppModel

    init() {
        LegacyCleanup.run()             // what a copy from before 1.6.9 (old names) left behind (normal starts only)
        // Before any text is loaded: the interface language is read from AppleLanguages.
        AppLanguage.applyPreference()
        if !WT.isDemo { LiveLanguage.set(AppLanguage.current.rawValue) }   // a demo copy keeps the language of its arguments
        if WT.isDemo {   // a fresh throwaway data folder before any store opens it
            try? FileManager.default.removeItem(at: WT.userDataDir)
            try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        }
        app = AppModel.shared
    }

    var body: some Scene {
        Window("Lighthouse", id: "main") {
            MainView()
                .preferredColorScheme(.dark)
                .tint(.wtAccent)
                .liveLanguage()
        }
        .defaultSize(width: 1360, height: 880)
        // Always open the window at launch (also when it was closed at quit), so the opening scene can reveal it.
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { LighthouseCommands(app: app) }

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
                .tint(.wtAccent)
                .liveLanguage()
        }

        MenuBarExtra(isInserted: Binding(get: { app.prefs.showMenuBar }, set: { app.prefs.showMenuBar = $0 })) {
            MenuBarView()
                .preferredColorScheme(.dark)
                .liveLanguage()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)

        // Per-app sound mixer, drawn like a Control Center module.
        MenuBarExtra(isInserted: Binding(get: { app.mixer.showsMenuBarItem && app.isInstalled(.sound) }, set: { app.mixer.showsMenuBarItem = $0 })) {
            MixerPanel()
                .preferredColorScheme(.dark)
                .liveLanguage()
        } label: {
            MixerMenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var termSignal: DispatchSourceSignal?

    /// One Lighthouse at a time: a second copy (say, one opened from another folder) would count every byte twice and
    /// fight over the AI socket. A copy that is still quitting (update, install script) gets a few seconds first.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo-show"), i + 1 < args.count {   // remote control of a `--demo` copy (scripts/make-media.sh)
            DistributedNotificationCenter.default().postNotificationName(Notification.Name("io.lighthouse.demo.show"), object: args[i + 1],
                                                                         userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        if let i = args.firstIndex(of: "--window-id"), i + 1 < args.count, let pid = Int32(args[i + 1]) {   // main window of a process
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let w = list.first { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
            print(w?[kCGWindowNumber as String] as? Int ?? 0)
            exit(0)
        }
        if let i = args.firstIndex(of: "--intro-frames"), i + 1 < args.count {
            MainActor.assumeIsolated { LaunchIntro.renderFrames(to: URL(fileURLWithPath: args[i + 1])) }
            exit(0)
        }
        if let i = args.firstIndex(of: "--intro-video"), i + 2 < args.count {   // README animation frames
            let fps = i + 3 < args.count ? Double(args[i + 3]) ?? 30 : 30
            MainActor.assumeIsolated {
                LaunchIntro.renderVideo(to: URL(fileURLWithPath: args[i + 1]), window: URL(fileURLWithPath: args[i + 2]), fps: fps)
            }
            exit(0)
        }
        if args.contains("--l10n-sample") {   // which language loaded, with a few sample texts (run the bundle)
            print("loaded:", Bundle.main.preferredLocalizations.joined(separator: ","), "chosen:", AppLanguage.current.rawValue)
            let sample = { [String(localized: "Overview"), String(localized: "Network"), String(localized: "Update and restart"),
                            String(localized: "\(3) connections"), Fmt.duration(3725), TR.day(Date(timeIntervalSince1970: 1_780_000_000))] }
            for s in sample() { print(" ", s) }
            let first = LiveLanguage.code
            for code in [first == "tr" ? "en" : "tr", first] {   // switched while running, as Settings does
                print("live switch to \(code):", LiveLanguage.set(code))
                for s in sample() { print(" ", s) }
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--fda-check"), i + 1 < args.count {   // <report>: which Full Disk Access probes open (run via open -n)
            var out = "bundle \(Bundle.main.bundlePath)\nid \(Bundle.main.bundleIdentifier ?? "-")\n"
            for p in PermissionCenter.fdaProbes {
                let fd = open(p, O_RDONLY)
                out += "\(fd >= 0 ? "OK  " : "FAIL") \(p) errno=\(fd >= 0 ? 0 : errno)\n"
                if fd >= 0 { close(fd) }
            }
            out += "result \(PermissionCenter.hasFullDiskAccess())\n"
            try? out.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            exit(0)
        }
        if args.contains("--self-selftest") {   // Self Control: own processes, CPU split, rating scale; no permissions
            let ok = MainActor.assumeIsolated { SelfControlSelfTest.run() }
            exit(ok ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--module-template"), i + 2 < args.count {   // <folder> <name>: writes a new module folder
            let folder = URL(fileURLWithPath: args[i + 1])
            do { try ModuleTemplate.write(to: folder, id: "local.me." + ModuleTemplate.slug(args[i + 2]), name: args[i + 2]); print(folder.path); exit(0) }
            catch { print(error); exit(1) }
        }
        if args.contains("--module-selftest") {   // script module engine: template, controls, storage, limits; no permissions
            let ok = MainActor.assumeIsolated { ModuleSelfTest.run() }
            exit(ok ? 0 : 1)
        }
        if args.contains("--packet-selftest") {   // packet decoder on made-up packets; needs no permissions
            let ok = MainActor.assumeIsolated { PacketDecoderSelfTest.run() }
            exit(ok ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--mixer-selftest") {   // needs the audio recording permission (run the bundle)
            let out = i + 1 < args.count ? args[i + 1] : nil
            let ok = MainActor.assumeIsolated { FeatureSelfTests.mixer(reportPath: out) }
            exit(ok ? 0 : 1)
        }
        if args.contains("--heat-selftest") { exit(HeatSelfTest.run() ? 0 : 1) }   // maps and sensors; writes nothing
        if args.contains("--fan-trial") { FanTrial.run() }   // turns the REAL fans to full speed and back, through the installed helper
        if args.contains("--wheel-selftest") {   // wheel events and app matching; with Accessibility also through a real tap
            let ok = MainActor.assumeIsolated { WheelSelfTest.run() }
            exit(ok ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--install-selftest") {
            let out = i + 1 < args.count ? args[i + 1] : nil
            let ok = MainActor.assumeIsolated { FeatureSelfTests.installs(reportPath: out) }
            exit(ok ? 0 : 1)
        }
        if args.contains("--lab-selftest") {
            exit(LabSelfTest.run() ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--lab-guestlog"), i + 2 < args.count {   // <mounted Data volume> <minutes back>: the guest log events
            let root = URL(fileURLWithPath: args[i + 1]), minutes = Double(args[i + 2]) ?? 60
            let events = LabGuestLog.events(root: root, from: Date().addingTimeInterval(-minutes * 60), to: Date())
            for e in events.prefix(40) { print(e.kind, e.process, e.text.prefix(160)) }
            print("events:", events.count)
            exit(0)
        }
        if let i = args.firstIndex(of: "--media-preview"), i + 2 < args.count {   // <file> <png>: the details-panel player, captured
            MediaPreviewCheck.pending = (args[i + 1], args[i + 2])   // runs once launched; nothing else is started
            return
        }
        if args.contains("--intro-demo") {   // try the opening scene next to a running copy; nothing is started
            MainActor.assumeIsolated { LaunchIntro.shared.demo = true; LaunchIntro.shared.begin() }
            return
        }
        if WT.isDemo {   // runs next to the real copy
            MainActor.assumeIsolated { LaunchIntro.shared.begin() }
            return
        }
        let me = getpid()
        let id = Bundle.main.bundleIdentifier ?? "io.lighthouse.app"
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != me }) else {
            MainActor.assumeIsolated { LaunchIntro.shared.begin() }
            return
        }
        let pid = other.processIdentifier
        var waited = 0
        while kill(pid, 0) == 0 && waited < 25 {
            usleep(200_000)
            waited += 1
        }
        guard kill(pid, 0) == 0 else {
            MainActor.assumeIsolated { LaunchIntro.shared.begin() }
            return
        }
        other.activate()
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let (file, png) = MediaPreviewCheck.pending {
            MainActor.assumeIsolated { MediaPreviewCheck.run(file: file, png: png) }
            return
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // `kill`/`pkill` (install script, launchd) quit cleanly so the last usage data is written to disk.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { AppModel.shared.quitNow() } }
        src.resume()
        termSignal = src
        MainActor.assumeIsolated { if !LaunchIntro.shared.demo { AppModel.shared.start() } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.prepareForExit() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !AppModel.shared.prefs.showMenuBar }
    }
}

struct LighthouseCommands: Commands {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow

    private func registerOpener() {
        let open = openWindow
        MainActor.assumeIsolated { LaunchIntro.shared.openMainWindow = { open(id: "main") } }
    }

    var body: some Commands {
        let _ = registerOpener()
        let _ = LanguageState.shared.code   // menu titles are rebuilt in a new language
        CommandGroup(replacing: .newItem) {
            Button("Open Lighthouse Window") { openWindow(id: "main") }.keyboardShortcut("n")
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { app.updater.check() }
        }
        CommandMenu("Go") {
            // The app's own sections, then the installed modules in sidebar order.
            let core: [AppSection] = app.ai.isAvailable ? [.overview, .selfControl, .assistant] : [.overview, .selfControl]
            let shown = core + app.registry.installedOrdered.map(\.section)
            ForEach(Array(shown.enumerated()), id: \.element) { i, s in
                // ⌘1…⌘9: a tenth section gets no shortcut ("10" is not one key).
                if i < 9 {
                    Button(s.title) { app.section = s }.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                } else {
                    Button(s.title) { app.section = s }
                }
            }
        }
        CommandGroup(after: .appSettings) {
            Button("Modules…") { app.openModules(); openWindow(id: "main") }.keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {
            Button("Show Lighthouse Data Folder") {
                try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([WT.deepSeekKeyFile])
            }
            Button("Permissions & Setup…") { app.showOnboarding = true }
        }
    }
}
