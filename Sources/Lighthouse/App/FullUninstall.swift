import Foundation
import AppKit
import ServiceManagement
import UserNotifications
import LighthouseKit
import LighthouseReplayKit

/// Settings › General › "Uninstall Lighthouse": removes the app, every module and every trace they left on this Mac.
///
/// Order: the root part first (helper, DPI Bypass, firewall rules, speed-limit pipes, the /etc/hosts block, root folders,
/// logs, system privacy grants) in ONE administrator prompt; if that is cancelled nothing else is touched. Then the user
/// part (Replay and Connect agents, running Lab / editor copies, Install Detective snapshots, login item, MCP entries in Claude's
/// settings, privacy grants, Launch Services). Files the app itself may still write while quitting (data folder,
/// preferences, caches, logs) and the app bundle are deleted by a small script that waits until the app has exited.
/// Replay clips are the user's own videos: kept, or moved to the Trash when asked.
@MainActor @Observable final class FullUninstall {
    static let shared = FullUninstall()

    var running = false
    var step = ""
    var error: String?

    private var fm: FileManager { .default }
    private var home: URL { fm.homeDirectoryForCurrentUser }
    private let ids = [WT.appBundleID, Replay.label, Connect.label, Lab.bundleID]

    func run(trashClips: Bool) async {
        guard !running, !WT.isDemo else { return }
        running = true
        error = nil
        let app = AppModel.shared

        // 1. Root: helper + DPI service and what they changed in the system.
        if rootTracesExist {
            step = String(localized: "Removing the system services…")
            if app.helper.isConnected { try? await app.helper.setPolicy(NetPolicy()) }
            let r = await app.helper.runPrivilegedResult(script: rootScript,
                                                        prompt: String(localized: "Lighthouse wants to remove itself and its services from this Mac."))
            if r.status != 0 {
                running = false
                step = ""
                error = r.err.contains("-128") ? String(localized: "Cancelled. Nothing was removed.")
                                                : String(localized: "The system services could not be removed. Nothing else was touched.")
                return
            }
        }

        // 2. Replay Buffer (user agent) and clips.
        step = String(localized: "Removing Replay Buffer…")
        // A folder the user picked for clips is trashed only when it is a folder of its own ("…Replay…"), never e.g. ~/Movies.
        var clipDirs = [Replay.defaultRecordingsDir]
        let custom = app.replay.config.recordingsDir.standardizedFileURL
        if custom.lastPathComponent.range(of: "Replay", options: .caseInsensitive, locale: nil) != nil { clipDirs.append(custom) }
        if app.replay.isInstalled { await app.replay.uninstall(deleteRecordings: false) }
        if trashClips {
            for d in Set(clipDirs.map(\.standardizedFileURL)) where fm.fileExists(atPath: d.path) { try? fm.trashItem(at: d, resultingItemURL: nil) }
        }

        if app.connect.isInstalled {
            step = String(localized: "Removing PharOS Connect…")
            await app.connect.uninstall()
        }

        // 3. Everything else that runs or is registered outside the bundle.
        step = String(localized: "Removing traces…")
        for id in [Lab.bundleID, Replay.label] {
            for a in NSRunningApplication.runningApplications(withBundleIdentifier: id) { a.forceTerminate() }
        }
        try? await SMAppService.mainApp.unregister()
        let snapshots = UserDefaults.standard.stringArray(forKey: "installSnapshots") ?? []
        let bundle = Bundle.main.bundlePath
        let ids = self.ids
        await Task.detached {
            for d in snapshots { InstallDetective.deleteSnapshot(d) }
            Self.removeMCPEntries()
            for id in ids { _ = Shell.runFull("/usr/bin/tccutil", ["reset", "All", id], timeout: 20) }
            _ = Shell.runFull("/bin/launchctl", ["unsetenv", "WT_LAB_DEV"], timeout: 10)
            let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            for b in [bundle, bundle + "/Contents/Helpers/Lighthouse Replay.app", bundle + "/Contents/Helpers/Lighthouse Connect.app", bundle + "/Contents/Helpers/Lighthouse Lab.app"] {
                _ = Shell.runFull(lsregister, ["-u", b], timeout: 20)
            }
        }.value
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()

        // 4. Files: deleted once the app has exited (it writes some of them while quitting).
        step = String(localized: "Closing Lighthouse…")
        startCleanupAfterExit()
        try? await Task.sleep(nanoseconds: 400_000_000)
        NSApp.terminate(nil)
    }

    // MARK: - Root part

    private var rootPaths: [String] {
        [WT.helperInstallPath, WT.helperPlistPath, WT.helperSocketDir, WT.helperStateDir,
         DPI.installPath, DPI.plistPath, DPI.socketDir, DPI.stateDir, Connect.soundPath, "/Library/Logs/Lighthouse"]
    }

    var rootTracesExist: Bool {
        if rootPaths.contains(where: { fm.fileExists(atPath: $0) }) || LegacyCleanup.rootTracesExist { return true }
        let hosts = (try? String(contentsOfFile: "/private/etc/hosts", encoding: .utf8)) ?? ""
        return hosts.contains(WT.hostsBeginMarker)
    }

    /// Everything here only touches Lighthouse's own labels, anchors, pipes (61001–64992), markers and folders.
    private var rootScript: String {
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let tokens = [WT.helperStateDir + "/pf.token", DPI.stateDir + "/pf.token"].map(q).joined(separator: " ")
        return """
        #!/bin/sh
        /bin/launchctl bootout system/\(WT.helperLabel) 2>/dev/null
        /bin/launchctl bootout system/\(DPI.label) 2>/dev/null
        /bin/launchctl enable system/\(DPI.label) 2>/dev/null
        /bin/launchctl enable system/\(WT.helperLabel) 2>/dev/null
        /sbin/pfctl -a \(q(WT.pfAnchor)) -F all 2>/dev/null
        /sbin/pfctl -a \(q(DPI.pfAnchor)) -F all 2>/dev/null
        for f in \(tokens); do
          if [ -f "$f" ]; then /sbin/pfctl -X "$(/bin/cat "$f")" 2>/dev/null; fi
        done
        /usr/sbin/dnctl pipe list 2>/dev/null | /usr/bin/awk -F: '/^[0-9]+:/ { n = $1 + 0; if (n >= 61001 && n <= 64992) print n }' | /usr/bin/sort -u | while read n; do
          /usr/sbin/dnctl pipe delete "$n" 2>/dev/null
        done
        if /usr/bin/grep -qF \(q(WT.hostsBeginMarker)) /private/etc/hosts; then
          /usr/bin/awk -v b=\(q(WT.hostsBeginMarker)) -v e=\(q(WT.hostsEndMarker)) '
            index($0, b) { skip = 1; next }
            index($0, e) { skip = 0; next }
            skip { next }
            /^[ \\t]*$/ { blank = blank $0 "\\n"; next }
            { printf "%s%s\\n", blank, $0; blank = "" }
          ' /private/etc/hosts > /private/etc/hosts.lighthouse-tmp && /bin/cat /private/etc/hosts.lighthouse-tmp > /private/etc/hosts
          /bin/rm -f /private/etc/hosts.lighthouse-tmp
        fi
        /sbin/umount -f \(q(WT.helperSocketDir + "/snapshot")) 2>/dev/null
        if [ -e \(q(Connect.soundPath)) ]; then /bin/rm -rf \(q(Connect.soundPath)); /usr/bin/killall coreaudiod 2>/dev/null; fi
        /bin/rm -rf \(rootPaths.map(q).joined(separator: " "))
        /bin/rm -f /Library/Logs/DiagnosticReports/LighthouseHelper* /Library/Logs/DiagnosticReports/LighthouseDPI* /Library/Logs/DiagnosticReports/io.lighthouse.*
        for id in \(WT.appBundleID) \(WT.helperLabel) \(DPI.label) \(Replay.label) \(Lab.bundleID); do /usr/bin/tccutil reset All "$id" >/dev/null 2>&1; done
        /usr/bin/dscacheutil -flushcache 2>/dev/null
        /usr/bin/killall -HUP mDNSResponder 2>/dev/null
        \(LegacyCleanup.rootScript)
        exit 0
        """
    }

    // MARK: - Claude MCP entries

    private nonisolated static func isOurBridge(_ v: Any) -> Bool {
        guard let cmd = (v as? [String: Any])?["command"] as? String else { return false }
        return cmd.hasSuffix("/Contents/Helpers/lighthouse-mcp") || cmd.hasSuffix("/Contents/Helpers/" + LegacyCleanup.mcpBridgeName)
    }

    /// Removes the servers that run our bridge from Claude Desktop's and Claude Code's settings (nothing else changes).
    nonisolated static func removeMCPEntries() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let claudeDir = home.appendingPathComponent("Library/Application Support/Claude")
        let desktop = claudeDir.appendingPathComponent("claude_desktop_config.json")
        if edit(desktop, { root in
            guard var servers = root["mcpServers"] as? [String: Any] else { return false }
            let before = servers.count
            servers = servers.filter { !isOurBridge($0.value) }
            root["mcpServers"] = servers
            return servers.count != before
        }) || !fm.fileExists(atPath: desktop.path) {
            // Backups Lighthouse made before it edited that file.
            for name in (try? fm.contentsOfDirectory(atPath: claudeDir.path)) ?? [] where name.hasPrefix("claude_desktop_config.backup-") {
                try? fm.removeItem(at: claudeDir.appendingPathComponent(name))
            }
        }
        _ = edit(home.appendingPathComponent(".claude.json")) { root in
            var changed = false
            if var servers = root["mcpServers"] as? [String: Any] {
                let n = servers.count
                servers = servers.filter { !isOurBridge($0.value) }
                if servers.count != n { root["mcpServers"] = servers; changed = true }
            }
            if var projects = root["projects"] as? [String: Any] {
                for (k, v) in projects {
                    guard var p = v as? [String: Any], var servers = p["mcpServers"] as? [String: Any] else { continue }
                    let n = servers.count
                    servers = servers.filter { !isOurBridge($0.value) }
                    if servers.count != n { p["mcpServers"] = servers; projects[k] = p; changed = true }
                }
                if changed { root["projects"] = projects }
            }
            return changed
        }
    }

    /// Reads a JSON object, lets `change` edit it and writes it back (atomically) only when something changed.
    private nonisolated static func edit(_ file: URL, _ change: (inout [String: Any]) -> Bool) -> Bool {
        guard let d = try? Data(contentsOf: file), var root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              change(&root),
              let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return false }
        return (try? out.write(to: file, options: .atomic)) != nil
    }

    // MARK: - After exit

    /// Every file and folder Lighthouse (or a module running as the user) keeps outside the root locations.
    private var userPaths: [String] {
        let lib = home.appendingPathComponent("Library")
        var p: [URL] = [
            WT.userDataDir,
            lib.appendingPathComponent("Application Support/Lighthouse"),
            Replay.supportDir,
            Replay.plistURL,
            Connect.supportDir,
            Connect.plistURL,
            lib.appendingPathComponent("Logs/Lighthouse"),
            URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Lighthouse Demo"),
        ]
        for id in ids {
            p += ["Preferences/\(id).plist", "Caches/\(id)", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
                  "Saved Application State/\(id).savedState", "WebKit/\(id)", "Application Scripts/\(id)"]
                .map { lib.appendingPathComponent($0) }
        }
        // Crash reports of our programs.
        let reports = lib.appendingPathComponent("Logs/DiagnosticReports")
        for name in (try? fm.contentsOfDirectory(atPath: reports.path)) ?? []
        where name.hasPrefix("Lighthouse") || name.hasPrefix("lighthouse-mcp") || name.hasPrefix("io.lighthouse.") {
            p.append(reports.appendingPathComponent(name))
        }
        // Leftover scratch files from self-tests in the temp folder.
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        for name in (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? [] where name.hasPrefix("wt-") {
            p.append(tmp.appendingPathComponent(name))
        }
        // The app itself, plus a copy in the other Applications folder.
        p.append(Bundle.main.bundleURL)
        for dir in ["/Applications", home.appendingPathComponent("Applications").path] {
            let u = URL(fileURLWithPath: dir).appendingPathComponent("Lighthouse.app")
            if Bundle(url: u)?.bundleIdentifier == WT.appBundleID { p.append(u) }
        }
        return Array(Set(p.map(\.standardizedFileURL.path))).filter { $0.count > 1 && $0 != home.path }.sorted()
    }

    /// A detached shell waits for this process to exit, stops our bridges, deletes the preferences and the files.
    private func startCleanupAfterExit() {
        let script = """
        pid="$1"; app="$2"; shift 2
        i=0
        while /bin/kill -0 "$pid" 2>/dev/null && [ $i -lt 600 ]; do /bin/sleep 0.2; i=$((i+1)); done
        /bin/sleep 0.5
        /usr/bin/pkill -f "$app/Contents/Helpers/" 2>/dev/null
        for d in \(ids.joined(separator: " ")); do /usr/bin/defaults delete "$d" >/dev/null 2>&1; done
        for f in "$@"; do /bin/rm -rf "$f"; done
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        p.arguments = ["/bin/sh", "-c", script, "lighthouse-uninstall", String(getpid()), Bundle.main.bundlePath] + userPaths
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
