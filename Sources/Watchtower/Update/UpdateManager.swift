import Foundation
import SwiftUI
import AppKit
import CryptoKit
import WatchtowerKit

/// In-app updates. The feed (`appcast.json`) lives next to the release zips; for local releases it is a file URL that
/// is watched, so a new build published by `scripts/release.sh` appears in the app within a second or two.
/// Where that file does not exist (a copy downloaded from GitHub), the feed is the `appcast.json` attached to the latest
/// GitHub Release (`scripts/github-release.sh`), and each zip is fetched from its own release tag. Either way the zip
/// must match the feed's SHA-256 and be signed with our own leaf certificate before it is installed.
@MainActor
@Observable
final class UpdateManager {
    struct Release: Codable, Hashable, Identifiable {
        var id: Int { build }
        var version: String
        var build: Int
        var date: String?
        var notes: [String]
        var url: String
        var sha256: String?
        var size: Int64?
    }
    struct Feed: Codable {
        var latest: Release
        var history: [Release]?
    }
    enum State: Equatable {
        case idle, checking, upToDate, available, downloading(Double), verifying, installing, failed(String)
    }

    static var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0" }
    static var currentBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1") ?? 1 }

    var state: State = .idle
    var available: Release?
    var history: [Release] = []
    var lastCheck: Date?
    var justUpdated: Release?
    /// "Not Now": the build the user put off. The green strip hides; a small mark under the version stays. A newer
    /// build shows the strip again.
    private(set) var dismissedBuild = WT.isDemo ? 0 : UserDefaults.standard.integer(forKey: "updateDismissedBuild")
    var isDismissed: Bool { available.map { $0.build <= dismissedBuild } ?? false }
    func dismiss() {
        guard let b = available?.build else { return }
        dismissedBuild = b
        if !WT.isDemo { UserDefaults.standard.set(b, forKey: "updateDismissedBuild") }
    }
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var onEvent: ((String, String?) -> Void)?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var debounce: DispatchWorkItem?

    static let githubRepo = "8ur4k/watchtower"
    static let githubFeed = URL(string: "https://github.com/\(githubRepo)/releases/latest/download/appcast.json")!

    /// The local feed baked in at build time when it exists on this Mac (the developer's), otherwise GitHub Releases.
    var feedURL: URL? {
        if let s = Bundle.main.infoDictionary?["WTUpdateFeed"] as? String, !s.isEmpty, !s.hasPrefix("__"), let u = URL(string: s),
           !u.isFileURL || FileManager.default.fileExists(atPath: u.path) {
            return u
        }
        return UpdateManager.githubFeed
    }
    var usesGitHub: Bool { feedURL == UpdateManager.githubFeed }

    /// Plain request: no cache (the feed changes in place), a generic agent, nothing about the user.
    nonisolated static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        r.setValue("Watchtower", forHTTPHeaderField: "User-Agent")
        return r
    }

    func start(auto: Bool) {
        let d = UserDefaults.standard
        let last = d.integer(forKey: "lastRunBuild")
        if last > 0 && last < UpdateManager.currentBuild { pendingJustUpdated = true }
        d.set(UpdateManager.currentBuild, forKey: "lastRunBuild")
        guard auto else { return }
        check()
        watch()
        // The feed is one small file: every 10 minutes while open, and again when the Mac wakes or the app comes
        // to the front (at most once a minute), so a release reaches open copies within minutes.
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        let soon: (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let l = self.lastCheck, Date().timeIntervalSince(l) < 60 { return }
                self.check()
            }
        }
        observers = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: soon),
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: soon),
        ]
    }
    @ObservationIgnored private var pendingJustUpdated = false

    func check() {
        guard let url = feedURL else { return }
        if case .downloading = state { return }
        if state == .installing || state == .verifying { return }
        state = .checking
        Task {
            do {
                let data: Data
                if url.isFileURL { data = try Data(contentsOf: url) }
                else {
                    let (d, resp) = try await URLSession.shared.data(for: UpdateManager.request(url))
                    // No release with a feed yet (404): nothing to offer, not an error.
                    if let h = resp as? HTTPURLResponse, h.statusCode == 404 { lastCheck = Date(); available = nil; state = .upToDate; return }
                    data = d
                }
                let feed = try JSONDecoder().decode(Feed.self, from: data)
                history = (feed.history ?? [feed.latest]).sorted { $0.build > $1.build }
                lastCheck = Date()
                if pendingJustUpdated {
                    pendingJustUpdated = false
                    justUpdated = history.first { $0.build == UpdateManager.currentBuild }
                    if let j = justUpdated { onEvent?(String(localized: "Watchtower was updated to version \(j.version)"), j.notes.joined(separator: " · ")) }
                }
                if feed.latest.build > UpdateManager.currentBuild {
                    if available?.build != feed.latest.build {
                        onEvent?(String(localized: "Watchtower update \(feed.latest.version) (\(feed.latest.build)) is ready"), feed.latest.notes.joined(separator: " · "))
                        Notifier.shared.send(id: "update-\(feed.latest.build)", title: String(localized: "Watchtower update ready"), body: String(localized: "Version \(feed.latest.version): ") + feed.latest.notes.prefix(2).joined(separator: " · "), cooldown: 0)
                    }
                    available = feed.latest
                    state = .available
                } else {
                    available = nil
                    state = .upToDate
                }
            } catch {
                state = url.isFileURL && !FileManager.default.fileExists(atPath: url.path) ? .upToDate : .failed(String(localized: "Update information could not be read"))
            }
        }
    }

    private func watch() {
        guard let url = feedURL, url.isFileURL else { return }
        let dir = url.deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fd = open(dir, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend, .attrib], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.debounce?.cancel()
                let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.check() } }
                self.debounce = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    var stagingDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("io.watchtower.app/Updates", isDirectory: true)
    }

    func install() {
        guard let rel = available, let feed = feedURL else { return }
        // Never restart while a module (root service) is being installed: it could be left unloaded.
        guard !AppModel.shared.modules.anyBusy else { return }
        switch state {
        case .downloading, .verifying, .installing: return
        default: break
        }
        Task { await performInstall(rel, feed: feed) }
    }

    private func performInstall(_ rel: Release, feed: URL) async {
        let fm = FileManager.default
        let stage = stagingDir.appendingPathComponent(String(rel.build), isDirectory: true)
        try? fm.removeItem(at: stage)
        do { try fm.createDirectory(at: stage, withIntermediateDirectories: true) } catch { state = .failed(String(localized: "A temporary folder could not be created")); return }
        let src: URL
        if rel.url.contains("://"), let u = URL(string: rel.url) { src = u }
        else if feed == UpdateManager.githubFeed {
            // The release's own tag, not "latest": a newer release may appear between the check and the download.
            src = URL(string: "https://github.com/\(UpdateManager.githubRepo)/releases/download/v\(rel.version)/")!.appendingPathComponent(rel.url)
        } else { src = feed.deletingLastPathComponent().appendingPathComponent(rel.url) }
        let zip = stage.appendingPathComponent("update.zip")
        state = .downloading(0)
        do {
            if src.isFileURL {
                try fm.copyItem(at: src, to: zip)
            } else {
                let (tmp, resp) = try await URLSession.shared.download(for: UpdateManager.request(src))
                if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
                    state = .failed(String(localized: "Download failed (HTTP \(h.statusCode))")); return
                }
                try fm.moveItem(at: tmp, to: zip)
            }
        } catch { state = .failed(String(localized: "Download failed: \(error.localizedDescription)")); return }
        state = .verifying
        let remote = !src.isFileURL
        let ok: Bool = await Task.detached {
            guard let expected = rel.sha256 else { return !remote }   // a download must carry its checksum
            return FileHash.sha256(zip.path) == expected.lowercased()
        }.value
        guard ok else { state = .failed(String(localized: "File check failed (SHA-256 mismatch)")); return }
        let unzip = await Task.detached { Shell.runFull("/usr/bin/ditto", ["-x", "-k", zip.path, stage.appendingPathComponent("x").path], timeout: 120) }.value
        guard unzip.status == 0 else { state = .failed(String(localized: "The archive could not be opened")); return }
        guard let appName = (try? fm.contentsOfDirectory(atPath: stage.appendingPathComponent("x").path))?.first(where: { $0.hasSuffix(".app") }) else { state = .failed(String(localized: "No app in the archive")); return }
        let newApp = stage.appendingPathComponent("x").appendingPathComponent(appName)
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == WT.appBundleID else { state = .failed(String(localized: "Bundle ID mismatch")); return }
        if let leaf = CodeSign.ownLeafCertificateHash() {
            let valid = await Task.detached { CodeSign.validate(path: newApp.path, leafHash: leaf) }.value
            guard valid else { state = .failed(String(localized: "The new version's signature could not be verified; installation stopped")); return }
        } else if remote {
            state = .failed(String(localized: "This copy's signature could not be read; the downloaded version could not be verified, so it was not installed")); return
        }
        state = .installing
        let target = Bundle.main.bundlePath
        let script = """
        #!/bin/sh
        PID=\(getpid())
        for i in $(seq 1 150); do kill -0 $PID 2>/dev/null || break; sleep 0.2; done
        TARGET="\(target)"
        NEW="\(newApp.path)"
        BACKUP="\(stage.path)/previous.app"
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
          if ! /usr/bin/ditto "$NEW" "$TARGET"; then rm -rf "$TARGET"; mv "$BACKUP" "$TARGET"; fi
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
        /usr/bin/open "$TARGET"
        """
        let scriptURL = stage.appendingPathComponent("install.sh")
        do { try script.write(to: scriptURL, atomically: true, encoding: .utf8) } catch { state = .failed(String(localized: "The install script could not be written")); return }
        onEvent?(String(localized: "Installing update: \(rel.version)"), rel.notes.joined(separator: " · "))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "nohup /bin/sh '\(scriptURL.path)' >/dev/null 2>&1 &"]
        do { try p.run() } catch { state = .failed(String(localized: "Installation could not be started")); return }
        p.waitUntilExit()
        try? await Task.sleep(nanoseconds: 300_000_000)
        AppModel.shared.quitNow()
    }
}
