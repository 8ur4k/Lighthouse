import Foundation
import SwiftUI
import AppKit
import CryptoKit
import LighthouseKit
import LighthouseReplayKit

/// In-app updates from two feeds (`appcast.json`), the newer build wins:
/// - GitHub Releases: the feed attached to the latest release (`scripts/release.sh` → `scripts/github-release.sh`);
///   each zip is fetched from its own release tag.
/// - Local test builds: `~/Library/Application Support/Lighthouse/Local Updates/` (`scripts/test-update.sh`), only on a
///   Mac that builds Lighthouse itself. The folder is watched, so a test build shows up within a second or two.
/// Either way the zip must match the feed's SHA-256 and be signed with our own leaf certificate before it is installed.
@MainActor
@Observable
final class UpdateManager {
    struct Release: Codable, Hashable, Identifiable {
        var id: Int { build }
        var version: String
        var build: Int
        var date: String?
        /// English notes (also the GitHub release text).
        var notes: [String]
        /// The same notes in other interface languages, by language code ("tr"). Older feeds have none.
        var localizedNotes: [String: [String]]? = nil
        var url: String
        var sha256: String?
        var size: Int64?
        /// A local test build (`scripts/test-update.sh`), not a published release.
        var test: Bool?
        var isTest: Bool { test == true }

        /// The notes in the interface language, English when the feed has no translation for it.
        var shownNotes: [String] {
            if let l = localizedNotes?[LiveLanguage.code], !l.isEmpty { return l }
            return notes
        }

        /// Where the changes are best read: the GitHub release page (notes + full changelog link). A test build is not
        /// published, so it gets the repository's latest commits.
        var pageURL: URL { isTest ? UpdateManager.commitsPage : UpdateManager.releasePage(version) }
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
    func undismiss() {
        dismissedBuild = 0
        if !WT.isDemo { UserDefaults.standard.removeObject(forKey: "updateDismissedBuild") }
    }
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

    nonisolated static let githubRepo = "8ur4k/Lighthouse"
    static let githubFeed = URL(string: "https://github.com/\(githubRepo)/releases/latest/download/appcast.json")!
    nonisolated static let commitsPage = URL(string: "https://github.com/\(githubRepo)/commits/main")!
    nonisolated static func releasePage(_ version: String) -> URL {
        URL(string: "https://github.com/\(githubRepo)/releases/tag/v\(version)") ?? URL(string: "https://github.com/\(githubRepo)/releases")!
    }

    /// The page for the version running now (module updates come with it): its release, or the latest commits when
    /// this copy is a test build.
    var currentPageURL: URL {
        let mine = history.first { $0.build == UpdateManager.currentBuild }
        return mine.map(\.pageURL) ?? UpdateManager.releasePage(UpdateManager.currentVersion)
    }

    /// Test builds made on this Mac. Resolved at run time (no user name is baked into the app); it exists only where
    /// someone ran `scripts/test-update.sh`.
    nonisolated static var localDir: URL { WT.userDataDir.appendingPathComponent("Local Updates", isDirectory: true) }
    nonisolated static var localFeed: URL { localDir.appendingPathComponent("appcast.json") }

    /// Plain request: no cache (the feed changes in place), a generic agent, nothing about the user.
    nonisolated static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        r.setValue("Lighthouse", forHTTPHeaderField: "User-Agent")
        return r
    }

    func start(auto: Bool) {
        let d = UserDefaults.standard
        let last = d.integer(forKey: "lastRunBuild")
        if last > 0 && last < UpdateManager.currentBuild { pendingJustUpdated = true }
        d.set(UpdateManager.currentBuild, forKey: "lastRunBuild")
        if !WT.isDemo { reportLastInstall() }
        guard auto else { return }
        setAutoCheck(true)
    }

    /// Self Control / Settings: automatic checks on or off while running.
    func setAutoCheck(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o); NotificationCenter.default.removeObserver(o) }
        observers = []
        guard on else { return }
        check()
        if watcher == nil { watch() }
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
    /// Set when the last install could not replace the app: kept over checks until an install is tried again.
    @ObservationIgnored private var installProblem: String?

    /// The install script leaves `result` in its folder: "ok", or why the old bundle stayed. Before 1.6.9 a failed
    /// replace just started the old version again, so nobody knew. Folders of installed builds are removed.
    private func reportLastInstall() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: stagingDir.path)) ?? [] {
            let dir = stagingDir.appendingPathComponent(name)
            let result = (try? String(contentsOf: dir.appendingPathComponent("result"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let b = Int(name), b <= UpdateManager.currentBuild { try? fm.removeItem(at: dir); continue }
            guard let result, result != "ok" else { continue }
            try? fm.removeItem(at: dir.appendingPathComponent("result"))
            let why = SelfUpdateCheck.message(SelfUpdateCheck.run())
                ?? String(localized: "The new version could not be put in place of the old one, so the old one was started again.")
            installProblem = String(localized: "The update could not be installed. \(why)")
            state = .failed(installProblem!)
            onEvent?(String(localized: "The update could not be installed"), why)
        }
    }

    func check() {
        if case .downloading = state { return }
        if state == .installing || state == .verifying { return }
        state = .checking
        Task {
            async let remote = UpdateManager.fetchGitHub()
            let local = UpdateManager.readLocal()
            let gh = await remote
            // Nothing could be read at all (no network and no local feed).
            if gh == nil && local == nil {
                state = .failed(String(localized: "Update information could not be read"))
                return
            }
            var all: [Int: Release] = [:]
            for r in (gh ?? []) + (local ?? []) where all[r.build] == nil || r.isTest == false { all[r.build] = r }
            history = all.values.sorted { $0.build > $1.build }
            lastCheck = Date()
            if pendingJustUpdated {
                pendingJustUpdated = false
                justUpdated = history.first { $0.build == UpdateManager.currentBuild }
                if let j = justUpdated { onEvent?(String(localized: "Lighthouse was updated to version \(j.version)"), j.shownNotes.joined(separator: " · ")) }
            }
            if let latest = history.first, latest.build > UpdateManager.currentBuild, let problem = installProblem {
                available = latest
                state = .failed(problem)
            } else if let latest = history.first, latest.build > UpdateManager.currentBuild {
                if available?.build != latest.build {
                    let title = latest.isTest ? String(localized: "Test build \(String(latest.build)) is ready") : String(localized: "Lighthouse update \(latest.version) (\(latest.build)) is ready")
                    onEvent?(title, latest.shownNotes.joined(separator: " · "))
                    Notifier.shared.send(id: "update-\(latest.build)", title: latest.isTest ? title : String(localized: "Lighthouse update ready"),
                                         body: (latest.isTest ? "" : String(localized: "Version \(latest.version): ")) + latest.shownNotes.prefix(2).joined(separator: " · "), cooldown: 0)
                }
                available = latest
                state = .available
            } else {
                available = nil
                state = .upToDate
            }
        }
    }

    /// Releases in the GitHub feed; [] when there is no release yet (404), nil when it could not be read.
    nonisolated private static func fetchGitHub() async -> [Release]? {
        do {
            let (d, resp) = try await URLSession.shared.data(for: request(githubFeed))
            if let h = resp as? HTTPURLResponse {
                if h.statusCode == 404 { return [] }
                if !(200..<300).contains(h.statusCode) { return nil }
            }
            let f = try JSONDecoder().decode(Feed.self, from: d)
            return (f.history ?? [f.latest]).map { var r = $0; r.test = false; return r }
        } catch { return nil }
    }

    /// Test builds in the local feed; nil when there is none.
    nonisolated private static func readLocal() -> [Release]? {
        guard let d = try? Data(contentsOf: localFeed), let f = try? JSONDecoder().decode(Feed.self, from: d) else { return nil }
        return (f.history ?? [f.latest]).map { var r = $0; r.test = true; return r }
    }

    /// Watches the local test folder, only where it exists (a Mac that builds Lighthouse).
    private func watch() {
        let dir = UpdateManager.localDir.path
        guard FileManager.default.fileExists(atPath: dir) else {
            // Not there yet (no test build made on this Mac so far): look again every 30 s, a cheap existence check,
            // and start watching as soon as the first test build creates it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.watcher == nil else { return }
                    if FileManager.default.fileExists(atPath: dir) { self.check(); self.watch() } else { self.watch() }
                }
            }
            return
        }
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
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("\(WT.appBundleID)/Updates", isDirectory: true)
    }

    func install() {
        guard let rel = available else { return }
        // Never restart while a module (root service) is being installed: it could be left unloaded.
        guard !AppModel.shared.modules.anyBusy else { return }
        switch state {
        case .downloading, .verifying, .installing: return
        default: break
        }
        installProblem = nil
        // Before anything is downloaded: can this copy replace itself at all? (macOS "App Management", see SelfUpdateCheck.)
        if !WT.isDemo, let why = SelfUpdateCheck.message(SelfUpdateCheck.run()) {
            state = .failed(why)
            AppModel.shared.permissions.refreshAppManagement(probe: true)
            if AppModel.shared.permissions.selfUpdateBlock == .appManagement { PermissionCenter.openSettings("appManagement") }
            return
        }
        Task { await performInstall(rel) }
    }

    private func performInstall(_ rel: Release) async {
        let fm = FileManager.default
        let stage = stagingDir.appendingPathComponent(String(rel.build), isDirectory: true)
        try? fm.removeItem(at: stage)
        do { try fm.createDirectory(at: stage, withIntermediateDirectories: true) } catch { state = .failed(String(localized: "A temporary folder could not be created")); return }
        let src: URL
        if rel.isTest {
            src = UpdateManager.localDir.appendingPathComponent((rel.url as NSString).lastPathComponent)
        } else if rel.url.contains("://"), let u = URL(string: rel.url) { src = u }
        else {
            // The release's own tag, not "latest": a newer release may appear between the check and the download.
            src = URL(string: "https://github.com/\(UpdateManager.githubRepo)/releases/download/v\(rel.version)/")!.appendingPathComponent(rel.url)
        }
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
        if let why = SelfUpdateCheck.message(SelfUpdateCheck.run()) { state = .failed(why); return }
        state = .installing
        let target = Bundle.main.bundlePath
        let script = """
        #!/bin/sh
        PID=\(getpid())
        for i in $(seq 1 150); do kill -0 $PID 2>/dev/null || break; sleep 0.2; done
        TARGET="\(target)"
        NEW="\(newApp.path)"
        BACKUP="\(stage.path)/previous.app"
        RESULT="\(stage.path)/result"
        rm -rf "$BACKUP"
        if mv "$TARGET" "$BACKUP"; then
          if /usr/bin/ditto "$NEW" "$TARGET"; then echo ok > "$RESULT"; else rm -rf "$TARGET"; mv "$BACKUP" "$TARGET"; echo copy > "$RESULT"; fi
        else
          echo move > "$RESULT"
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
        /usr/bin/open "$TARGET"
        """
        let scriptURL = stage.appendingPathComponent("install.sh")
        do { try script.write(to: scriptURL, atomically: true, encoding: .utf8) } catch { state = .failed(String(localized: "The install script could not be written")); return }
        onEvent?(String(localized: "Installing update: \(rel.version)"), rel.shownNotes.joined(separator: " · "))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "nohup /bin/sh '\(scriptURL.path)' >/dev/null 2>&1 &"]
        do { try p.run() } catch { state = .failed(String(localized: "Installation could not be started")); return }
        p.waitUntilExit()
        try? await Task.sleep(nanoseconds: 300_000_000)
        AppModel.shared.quitNow()
    }
}
