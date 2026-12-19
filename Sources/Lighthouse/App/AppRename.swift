import Foundation
import ServiceManagement
import LighthouseKit

/// 1.6.7 renamed the app from Watchtower to Lighthouse. The updater of an older copy replaces the bundle where it is, so
/// that copy stays at …/Watchtower.app: at its first start the new version moves itself to …/Lighthouse.app and starts
/// again from there. Permissions follow (macOS keys them by bundle identifier and signature, not path); the bundle
/// identifier, services and data stay what they were.
enum AppRename {
    static let oldName = "Watchtower.app"
    static let newName = "Lighthouse.app"
    private static let loginKey = "renameReRegisterLogin"

    /// A normal start of the app (not demo mode, a self-test or another command-line run). Only then are the bundle and
    /// the data folder renamed: a self-test of a new build once renamed the data folder of the older copy still running.
    static var isNormalLaunch: Bool { !WT.isDemo && !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) }

    /// Called first thing in `LighthouseApp.init`. Moves the bundle and quits (the copy at the new place starts by itself).
    static func moveIfNeeded() {
        guard isNormalLaunch else { return }
        let fm = FileManager.default
        let url = Bundle.main.bundleURL
        let parent = url.deletingLastPathComponent()
        // Only an installed copy (an Applications folder), never a build folder.
        guard url.lastPathComponent == oldName, parent.lastPathComponent == "Applications" else { return }
        let dest = parent.appendingPathComponent(newName)
        guard !fm.fileExists(atPath: dest.path) else { return }
        let loginItem = SMAppService.mainApp.status == .enabled
        do { try fm.moveItem(at: url, to: dest) } catch { return }   // no write access: stays as it is, works as before
        if loginItem { UserDefaults.standard.set(true, forKey: loginKey) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "for i in $(seq 1 100); do kill -0 \(getpid()) 2>/dev/null || break; sleep 0.1; done; /usr/bin/open \"$0\"", dest.path]
        do { try p.run() } catch { return }
        exit(0)
    }

    /// On the start after the move (and every start, cheaply): the login item again, Claude Desktop's entry moved to the new bridge.
    static func finish() {
        guard isNormalLaunch else { return }
        WT.migrateLegacyDataDir()       // ~/Library/Application Support/Watchtower → …/Lighthouse, before any store opens it
        if UserDefaults.standard.bool(forKey: loginKey) {
            UserDefaults.standard.removeObject(forKey: loginKey)
            try? SMAppService.mainApp.register()
        }
        ClaudeDesktopConfig.migrateLegacyEntry(bridgePath: Bundle.main.bundlePath + "/Contents/Helpers/lighthouse-mcp")
    }
}
