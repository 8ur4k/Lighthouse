import Foundation
import AppKit
import LighthouseKit

/// Up to 1.6.8 Lighthouse kept the identifiers, service labels and folders of its old name (Watchtower). Since 1.6.9 it
/// uses its own everywhere. A copy from before cannot update itself to it (its updater refuses another bundle
/// identifier), so it is installed fresh; this removes what such a copy left behind. The old names live only here and
/// nothing is ever written under them.
enum LegacyCleanup {
    static let oldName = "Watchtower"
    static let appID = "io.watchtower.app"
    static let ids = ["io.watchtower.app", "io.watchtower.helper", "io.watchtower.dpi", "io.watchtower.replay", "io.watchtower.lab", "io.watchtower.mcp"]
    static let helperLabel = "io.watchtower.helper"
    static let dpiLabel = "io.watchtower.dpi"
    static let replayLabel = "io.watchtower.replay"
    static let labRecorder = "io.watchtower.lab"          // the Lab guest's recorder in base images made before
    static let labRecorderFolder = "Watchtower Lab Recorder"
    static let mcpBridgeName = "watchtower-mcp"

    static let rootPaths = [
        "/Library/PrivilegedHelperTools/io.watchtower.helper", "/Library/LaunchDaemons/io.watchtower.helper.plist",
        "/var/run/io.watchtower.helper", "/Library/Application Support/Watchtower Helper",
        "/Library/PrivilegedHelperTools/io.watchtower.dpi", "/Library/LaunchDaemons/io.watchtower.dpi.plist",
        "/var/run/io.watchtower.dpi", "/Library/Application Support/Watchtower DPI", "/Library/Logs/Watchtower",
    ]
    static let pfAnchors = ["com.apple/250.Watchtower", "com.apple/251.WatchtowerDPI"]
    static let hostsBegin = "# >>> Watchtower managed block list (do not edit) >>>"
    static let hostsEnd = "# <<< Watchtower managed block list <<<"

    /// A normal start (not demo mode, a self-test or another command-line run): only then is anything moved or deleted.
    static var isNormalLaunch: Bool { !WT.isDemo && !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) }

    // MARK: - Root part (runs inside the helper / DPI install scripts and the full uninstall: one password prompt)

    static var rootTracesExist: Bool {
        let fm = FileManager.default
        if rootPaths.contains(where: { fm.fileExists(atPath: $0) }) { return true }
        let hosts = (try? String(contentsOfFile: "/private/etc/hosts", encoding: .utf8)) ?? ""
        return hosts.contains(hostsBegin)
    }

    /// Root shell lines that stop the old services and remove their rules, pipes, /etc/hosts block and folders. Guarded:
    /// does nothing when no old service is there (the speed-limit pipes are shared with the current helper). Every
    /// command may fail without stopping the script it is part of (those use `set -e`).
    static var rootScript: String {
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
        # Leftovers of a copy from before 1.6.9 (old service names).
        if [ -e \(q(rootPaths[1])) ] || [ -e \(q(rootPaths[5])) ] || [ -e \(q(rootPaths[3])) ] || [ -e \(q(rootPaths[7])) ] || /usr/bin/grep -qF \(q(hostsBegin)) /private/etc/hosts; then
          /bin/launchctl bootout system/\(helperLabel) 2>/dev/null || true
          /bin/launchctl bootout system/\(dpiLabel) 2>/dev/null || true
          /bin/launchctl enable system/\(helperLabel) 2>/dev/null || true
          /bin/launchctl enable system/\(dpiLabel) 2>/dev/null || true
          for a in \(pfAnchors.map(q).joined(separator: " ")); do /sbin/pfctl -a "$a" -F all 2>/dev/null || true; done
          for f in \(q(rootPaths[3] + "/pf.token")) \(q(rootPaths[7] + "/pf.token")); do
            if [ -f "$f" ]; then /sbin/pfctl -X "$(/bin/cat "$f")" 2>/dev/null || true; fi
          done
          if [ -e \(q(rootPaths[1])) ]; then
            /usr/sbin/dnctl pipe list 2>/dev/null | /usr/bin/awk -F: '/^[0-9]+:/ { n = $1 + 0; if (n >= 61001 && n <= 64992) print n }' | /usr/bin/sort -u | while read n; do
              /usr/sbin/dnctl pipe delete "$n" 2>/dev/null || true
            done
          fi
          if /usr/bin/grep -qF \(q(hostsBegin)) /private/etc/hosts; then
            /usr/bin/awk -v b=\(q(hostsBegin)) -v e=\(q(hostsEnd)) '
              index($0, b) { skip = 1; next }
              index($0, e) { skip = 0; next }
              skip { next }
              /^[ \\t]*$/ { blank = blank $0 "\\n"; next }
              { printf "%s%s\\n", blank, $0; blank = "" }
            ' /private/etc/hosts > /private/etc/hosts.lighthouse-legacy && /bin/cat /private/etc/hosts.lighthouse-legacy > /private/etc/hosts || true
            /bin/rm -f /private/etc/hosts.lighthouse-legacy
            /usr/bin/dscacheutil -flushcache 2>/dev/null || true
            /usr/bin/killall -HUP mDNSResponder 2>/dev/null || true
          fi
          /sbin/umount -f \(q(rootPaths[2] + "/snapshot")) 2>/dev/null || true
          /bin/rm -rf \(rootPaths.map(q).joined(separator: " ")) || true
          /bin/rm -f /Library/Logs/DiagnosticReports/io.watchtower.* /Library/Logs/DiagnosticReports/Watchtower* 2>/dev/null || true
          for id in \(ids.joined(separator: " ")); do /usr/bin/tccutil reset All "$id" >/dev/null 2>&1 || true; done
        fi
        """
    }

    // MARK: - User part (no password)

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private static var lib: URL { home.appendingPathComponent("Library") }
    private static var oldDataDir: URL { lib.appendingPathComponent("Application Support/Watchtower") }
    private static var oldReplaySupport: URL { lib.appendingPathComponent("Application Support/Watchtower Replay") }
    private static var oldReplayPlist: URL { lib.appendingPathComponent("LaunchAgents/\(replayLabel).plist") }
    private static var oldRecordings: URL { home.appendingPathComponent("Movies/Watchtower Replay") }
    private static var newRecordings: URL { home.appendingPathComponent("Movies/Lighthouse Replay") }
    private static var oldPrefs: URL { lib.appendingPathComponent("Preferences/\(appID).plist") }

    /// Called first thing in `LighthouseApp.init`, before any store or text loads: the data folder and the settings of
    /// an older copy are taken over (quick, same volume), the rest is cleaned up in the background.
    static func run() {
        guard isNormalLaunch else { return }
        let fm = FileManager.default
        let current = lib.appendingPathComponent("Application Support/Lighthouse")
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: oldDataDir.path) { try? fm.moveItem(at: oldDataDir, to: current) }
        importPreferences()
        guard userTracesExist else { return }
        DispatchQueue.global(qos: .utility).async { cleanUser() }
    }

    /// The settings of the old copy (language, choices). Not taken: the first-run guide (every permission has to be
    /// granted again for the new identity) and update bookkeeping.
    private static func importPreferences() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "legacyPreferencesImported"), let old = UserDefaults(suiteName: appID)?.persistentDomain(forName: appID), !old.isEmpty else { return }
        let skip: Set<String> = ["onboardingDone", "lastRunBuild", "updateDismissedBuild", "moduleUpdatesDismissed", "installSnapshots", "AppleLanguages"]
        for (k, v) in old where !skip.contains(k) && d.object(forKey: k) == nil { d.set(v, forKey: k) }
        d.set(true, forKey: "legacyPreferencesImported")
    }

    private static var userTracesExist: Bool {
        let fm = FileManager.default
        return [oldReplaySupport, oldReplayPlist, oldRecordings, oldPrefs, lib.appendingPathComponent("Logs/Watchtower"),
                lib.appendingPathComponent("Caches/\(appID)")].contains { fm.fileExists(atPath: $0.path) }
            || !oldCrashReports.isEmpty
            || ids.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    /// Crash reports of the old programs (Watchtower, WatchtowerReplay, io.watchtower.*) in the user's report folder.
    private static var oldCrashReports: [URL] {
        let dir = lib.appendingPathComponent("Logs/DiagnosticReports")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(oldName) || $0.hasPrefix("io.watchtower.") }.map { dir.appendingPathComponent($0) }
    }

    private static func cleanUser() {
        let fm = FileManager.default
        // Old copies still running (the app, its Lab window, its Replay agent) and the old Replay agent's registration.
        for id in ids { for a in NSRunningApplication.runningApplications(withBundleIdentifier: id) { a.forceTerminate() } }
        _ = Shell.runFull("/bin/launchctl", ["bootout", "gui/\(getuid())/\(replayLabel)"], timeout: 10)
        try? fm.removeItem(at: oldReplayPlist)
        // Clips stay the user's: the old clips folder becomes the new one when that one does not exist yet.
        if fm.fileExists(atPath: oldRecordings.path), !fm.fileExists(atPath: newRecordings.path) { try? fm.moveItem(at: oldRecordings, to: newRecordings) }
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        for name in (try? fm.contentsOfDirectory(atPath: oldReplaySupport.path)) ?? [] where name.hasSuffix(".app") {
            _ = Shell.runFull(lsregister, ["-u", oldReplaySupport.appendingPathComponent(name).path], timeout: 20)
        }
        // An old app bundle next to this one (another name, or the other Applications folder).
        for dir in ["/Applications", home.appendingPathComponent("Applications").path] {
            for name in ["\(oldName).app", "Lighthouse.app"] {
                let u = URL(fileURLWithPath: dir).appendingPathComponent(name)
                if u.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL, Bundle(url: u)?.bundleIdentifier == appID {
                    _ = Shell.runFull(lsregister, ["-u", u.path], timeout: 20)
                    try? fm.trashItem(at: u, resultingItemURL: nil)
                }
            }
        }
        var paths = [oldReplaySupport, lib.appendingPathComponent("Logs/Watchtower")] + oldCrashReports
        for id in ids {
            paths += ["Caches/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies", "Saved Application State/\(id).savedState",
                      "WebKit/\(id)", "Application Scripts/\(id)"].map { lib.appendingPathComponent($0) }
        }
        for p in paths where fm.fileExists(atPath: p.path) { try? fm.removeItem(at: p) }
        for id in ids {
            _ = Shell.runFull("/usr/bin/defaults", ["delete", id], timeout: 10)
            try? fm.removeItem(at: lib.appendingPathComponent("Preferences/\(id).plist"))
            _ = Shell.runFull("/usr/bin/tccutil", ["reset", "All", id], timeout: 20)
        }
        // Claude Desktop's entry that ran the old bridge now runs this copy's.
        ClaudeDesktopConfig.migrateLegacyEntry(bridgePath: Bundle.main.bundlePath + "/Contents/Helpers/lighthouse-mcp")
    }
}
