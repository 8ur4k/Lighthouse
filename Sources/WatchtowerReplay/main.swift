import Foundation
import AppKit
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
            MainActor.assumeIsolated { ReplayEditorWindows.open(url) }
            NSApp.activate()
        }
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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
