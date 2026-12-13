import Foundation
import AppKit
import SwiftUI
import WatchtowerKit
import WatchtowerReplayKit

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
        let a = ClipNotice(phase: .saving, title: "Kayıt alınıyor", message: "Son 15 dk hazırlanıyor. Düzenle'ye hemen basabilirsiniz.")
        a.hasClip = true
        shot("1-kaydediliyor", a)
        a.choosing = true
        shot("2-quickcut-secim", a)
        let b = ClipNotice(phase: .ready, title: "QuickCut hazır", message: "Son 3 dk kaydedildi (182 MB).")
        b.hasClip = true; b.cutMinutes = 3
        shot("3-hazir", b)
    }
    exit(0)
}
// Editor only (its own process: opened from the notification, the menu or Watchtower).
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
        appMenu.addItem(withTitle: "Replay Düzenleyici'yi Gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Replay Düzenleyici'den Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Düzen")
        edit.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let winItem = NSMenuItem()
        let win = NSMenu(title: "Pencere")
        win.addItem(withTitle: "Kapat", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(withTitle: "Küçült", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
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
