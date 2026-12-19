import AppKit
import LighthouseKit

// Lighthouse Lab: `--install` (download + install macOS for the lab), `--setup` (the one-time setup of the clean lab
// Mac), `--run <id>` (one analysis), `--net-selftest`.
let labArgs = CommandLine.arguments
if labArgs.contains("--net-selftest") { exit(NetSelfTest.run() ? 0 : 1) }

final class LabAppDelegate: NSObject, NSApplicationDelegate {
    var install: LabInstall?
    var setup: LabSetup?
    var run: LabRun?

    func applicationDidFinishLaunching(_ n: Notification) {
        if labArgs.contains("--install") {
            NSApp.setActivationPolicy(.accessory)
            let i = LabInstall()
            install = i
            i.run { ok in exit(ok ? 0 : 1) }
        } else if labArgs.contains("--setup") {
            NSApp.setActivationPolicy(.regular)
            setup = LabSetup()
            setup?.start()
        } else if let i = labArgs.firstIndex(of: "--run"), i + 1 < labArgs.count {
            NSApp.setActivationPolicy(.regular)
            run = LabRun(id: labArgs[i + 1])
            run?.start()
        } else {
            print("usage: LighthouseLab --install | --setup | --run <id> | --net-selftest")
            exit(2)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let delegate = LabAppDelegate()
app.delegate = delegate
let menu = NSMenu()
let appItem = NSMenuItem()
menu.addItem(appItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: String(localized: "Hide Lighthouse Lab"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
appItem.submenu = appMenu
app.mainMenu = menu
app.run()
