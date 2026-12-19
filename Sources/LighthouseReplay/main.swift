import Foundation
import AppKit
import SwiftUI
import LighthouseKit
import LighthouseReplayKit

let args = CommandLine.arguments
if args.contains("--version") {
    print(Replay.serviceBuild)
    exit(0)
}
if args.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}
if let i = args.firstIndex(of: "--censor-check"), i + 1 < args.count {
    CensorCheck.run(report: args[i + 1])
}
if let i = args.firstIndex(of: "--edit-snapshot"), i + 2 < args.count {
    EditorProcess.snapshot(URL(fileURLWithPath: args[i + 1]), folder: URL(fileURLWithPath: args[i + 2]))
}
// `--hud-snapshot <folder>`: the clip notice in its states as PNGs (look check).
if let i = args.firstIndex(of: "--hud-snapshot"), i + 1 < args.count {
    let folder = URL(fileURLWithPath: args[i + 1])
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func shot(_ name: String, _ n: ClipNotice) {
            let v = ClipHUDView(notice: n, choices: { ReplayQuickCut.choices(forSeconds: 900) }, edit: {}, quickCut: { _ in }, relayout: {}, close: {})
            let host = NSHostingView(rootView: v.background(Color(white: 0.16)))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
                print("✓ \(name).png")
            }
        }
        let a = ClipNotice(phase: .saving, title: String(localized: "Saving clip"), message: String(localized: "Preparing the last 15 min. You can press Edit right away."))
        a.hasClip = true
        shot("1-saving", a)
        a.choosing = true
        shot("2-quickcut-secim", a)
        let b = ClipNotice(phase: .ready, title: String(localized: "QuickCut ready"), message: String(localized: "The last 3 min was saved (182 MB)."))
        b.hasClip = true; b.cutMinutes = 3
        shot("3-ready", b)
    }
    exit(0)
}
// `--stream-test <seconds> [--censor <bundle id>] [--hide <bundle id>]`: Screen Share mode alone (no socket, no buffer),
// this process muted to the speakers by its own tap the way Lighthouse does it; another program captures the window.
if let i = args.firstIndex(of: "--stream-test"), i + 1 < args.count, let secs = Double(args[i + 1]) {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    var cfg = ReplayConfig()
    for (flag, action) in [("--censor", ReplayAppAction.censor), ("--hide", .hide)] {
        if let j = args.firstIndex(of: flag), j + 1 < args.count {
            let id = args[j + 1]
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path ?? ""
            cfg.rules.append(ReplayAppRule(app: ReplayApp(bundleID: id, name: id, path: path), action: action))
        }
    }
    MainActor.assumeIsolated { StreamHost.shared.setOn(true, config: cfg) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        MainActor.assumeIsolated {
            let ok = StreamTestMute.muteSelf()
            print("stream-test: muted to speakers: \(ok)")
            if ok { StreamHost.shared.setAudioAllowed(true) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
        MainActor.assumeIsolated {
            print("stream-test: fps \(StreamHost.shared.fps), excluded \(StreamHost.shared.excludedNames), error \(StreamHost.shared.error ?? "none")")
            StreamHost.shared.setOn(false, config: cfg)
        }
        exit(0)
    }
    NSApp.run()
}
// Editor only (its own process: opened from the notification, the menu or Lighthouse).
if let i = args.firstIndex(of: "--edit"), i + 1 < args.count {
    EditorProcess.run(URL(fileURLWithPath: args[i + 1]))
}
// One copy at a time (launchd and a manual start would fight over the socket and the hotkeys).
if let fd = UnixSocket.connect(path: Replay.socketPath) {
    close(fd)
    exit(0)
}
signal(SIGPIPE, SIG_IGN)

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var termSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        MainActor.assumeIsolated { ReplayAgent.shared.run() }
        // launchd stops the agent with SIGTERM (logout, bootout): the buffer is deleted before quitting.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { ReplayAgent.shared.shutDown() } }
        src.resume()
        termSource = src
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { ReplayAgent.shared.shutDown { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

/// `--edit <file>`: just the editor window, with a Dock icon and a small menu; quits when the window closes.
enum EditorProcess {
    final class Delegate: NSObject, NSApplicationDelegate {
        let url: URL
        init(url: URL) { self.url = url }
        func applicationDidFinishLaunching(_ notification: Notification) {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            NSApp.mainMenu = EditorProcess.menu()
            MainActor.assumeIsolated {
                ReplayBackgroundSaves.quitWhenIdle = true
                ReplayEditorWindows.open(url)
            }
            NSApp.activate()
        }
        // Quits with the last window unless an edited clip is still being written (`ReplayBackgroundSaves.quitIfIdle`).
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            MainActor.assumeIsolated {
                guard ReplayBackgroundSaves.running > 0 else { return .terminateNow }
                // ⌘Q while saving: the windows go, the process stays until the clip is written.
                for w in NSApp.windows where w.isVisible { w.close() }
                ReplayBackgroundSaves.quitIfIdle()
                return .terminateCancel
            }
        }
    }

    static func menu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "Hide Replay Editor"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Quit Replay Editor"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let winItem = NSMenuItem()
        let win = NSMenu(title: String(localized: "Window"))
        win.addItem(withTitle: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = win
        main.addItem(winItem)
        return main
    }

    static func snapshot(_ url: URL, folder: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        DispatchQueue.main.async { MainActor.assumeIsolated { ReplayEditorWindows.snapshotDemo(url, folder: folder) } }
        app.run()
        exit(0)
    }

    static func run(_ url: URL) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let d = Delegate(url: url)
        app.delegate = d
        app.run()
        exit(0)
    }
}
