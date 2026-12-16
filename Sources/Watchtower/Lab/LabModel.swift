import AppKit
import Foundation
import WatchtowerKit

/// The app's side of the Analysis Lab: shows where the lab stands, starts `Watchtower Lab.app` (install, the one-time
/// setup, an analysis) and turns a finished analysis into a report (`LabAnalysis`). The lab itself runs in that
/// separate app, so the virtual machine never takes Watchtower down with it.
@MainActor
@Observable
final class LabModel {
    var state = LabState()
    var runs: [LabRunEntry] = []
    var labRunning = false
    var diskUsage: Int64 = 0
    var analysing: Set<String> = []
    var lastError: String?
    var aiReviewing: Set<String> = []
    var shownRun: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var baseFailed = false

    struct LabRunEntry: Identifiable, Equatable {
        var id: String { config.id }
        var config: LabRunConfig
        var status: LabRunStatus?
        var report: InstallReport?
        static func == (a: LabRunEntry, b: LabRunEntry) -> Bool {
            a.config == b.config && a.status == b.status && a.report?.id == b.report?.id && a.report?.aiReview?.date == b.report?.aiReview?.date
        }
    }

    var labApp: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Watchtower Lab.app") }
    var isAvailable: Bool { FileManager.default.fileExists(atPath: labApp.path) }

    /// Polls while the Lab screen is open or the lab app runs (it writes small JSON files; nothing else to watch).
    func startWatching() {
        watchers += 1
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopWatching() {
        watchers = max(0, watchers - 1)
        if watchers == 0, !labRunning { timer?.invalidate(); timer = nil }
    }

    func refresh() {
        guard !WT.isDemo else { return }
        let s = LabState.load()
        if s != state { state = s }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Lab.bundleID).isEmpty
        if running != labRunning { labRunning = running }
        var list: [LabRunEntry] = []
        let fm = FileManager.default
        for id in (try? fm.contentsOfDirectory(atPath: Lab.runs.path)) ?? [] {
            let dir = Lab.run(id)
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("run.json")),
                  let cfg = try? JSONDecoder.lab.decode(LabRunConfig.self, from: d) else { continue }
            var e = LabRunEntry(config: cfg, status: LabRunStatus.load(id))
            if let rd = try? Data(contentsOf: dir.appendingPathComponent("report.json")) { e.report = try? JSONDecoder.lab.decode(InstallReport.self, from: rd) }
            list.append(e)
            // A run the lab app finished: make its report (once).
            if e.status?.phase == .analysing, e.report == nil, !analysing.contains(id), !running { analyse(id) }
        }
        list.sort { $0.config.created > $1.config.created }
        if s.phase == .ready, !running, !analysing.contains("base"), !baseFailed,
           FileManager.default.fileExists(atPath: LabAnalysis.quietRun.appendingPathComponent("disk.img").path) || !FileManager.default.fileExists(atPath: LabAnalysis.baseIndex.path) {
            prepareBase()
        }
        if list != runs { runs = list }
        if watchers == 0, !running, analysing.isEmpty { timer?.invalidate(); timer = nil }
    }

    /// Lab folder size on disk (the disk images are sparse: only what is written counts).
    func measure() {
        guard !WT.isDemo else { return }
        Task.detached(priority: .utility) {
            let size = Self.allocatedSize(Lab.dir)
            await MainActor.run { self.diskUsage = size }
        }
    }

    nonisolated static func allocatedSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isRegularFile == true { total += Int64(v?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    // MARK: actions

    private func launch(_ args: [String]) {
        guard isAvailable else { lastError = String(localized: "Watchtower Lab is missing from this copy of Watchtower."); return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = args + ["-AppleLanguages", "(\(LiveLanguage.code))"]
        cfg.createsNewApplicationInstance = true
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: labApp, configuration: cfg) { [weak self] _, err in
            Task { @MainActor in
                if let err { self?.lastError = err.localizedDescription }
                self?.refresh()
            }
        }
        labRunning = true
        startWatching()
        stopWatching()
    }

    /// Downloads and installs macOS for the lab, or continues where it stopped.
    func install() { launch(["--install"]) }

    /// The one-time setup (account, lived-in life).
    func setUp() { launch(["--setup"]) }

    /// Starts an analysis of `file` in a fresh copy of the clean lab Mac.
    func analyse(file: URL, internet: LabRunConfig.Internet, https: LabRunConfig.HTTPS, watch: LabRunConfig.Watch) {
        let id = Self.newID()
        var cfg = LabRunConfig(id: id, file: file.path)
        cfg.internet = internet; cfg.https = https; cfg.watch = watch
        do {
            try FileManager.default.createDirectory(at: Lab.run(id), withIntermediateDirectories: true)
            try JSONEncoder.lab.encode(cfg).write(to: Lab.run(id).appendingPathComponent("run.json"))
        } catch { lastError = error.localizedDescription; return }
        launch(["--run", id])
        AppModel.shared.activity.log(.security, String(localized: "Analysis Lab: started analysing \(file.lastPathComponent)"), actor: "You")
    }

    static func newID() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date()) + "-" + String(UUID().uuidString.prefix(4))
    }

    func deleteRun(_ id: String) {
        try? FileManager.default.removeItem(at: Lab.run(id))
        refresh(); measure()
    }

    /// Deletes the whole lab (the clean lab Mac and every analysis); frees all of its space.
    func removeLab() {
        guard !labRunning else { return }
        try? FileManager.default.removeItem(at: Lab.dir)
        state = LabState(); runs = []; diskUsage = 0
        AppModel.shared.activity.log(.storage, String(localized: "Analysis Lab removed"), actor: "You")
    }

    /// Lists the clean lab Mac and learns what macOS changes by itself (once, after the setup).
    func prepareBase() {
        analysing.insert("base")
        let account = state.account.isEmpty ? Lab.defaultAccount : state.account
        Task.detached(priority: .utility) {
            var err: Error?
            do { try LabAnalysis.prepareBase(account: account) } catch { err = error }
            await MainActor.run {
                self.analysing.remove("base")
                if let err { self.lastError = err.localizedDescription; self.baseFailed = true }
                self.measure()
            }
        }
    }

    /// Turns a finished run into a report (background).
    func analyse(_ id: String) {
        analysing.insert(id)
        let base = state
        Task.detached(priority: .userInitiated) {
            let result = LabAnalysis.run(id: id, lab: base)
            await MainActor.run {
                self.analysing.remove(id)
                if case .failure(let e) = result { self.lastError = e.localizedDescription }
                self.refresh(); self.measure()
            }
        }
    }

    func askAI(_ r: InstallReport, note: String?) async throws {
        guard let lab = r.lab else { return }
        aiReviewing.insert(lab.runID)
        defer { aiReviewing.remove(lab.runID) }
        let (payload, ids) = InstallDetective.aiPayload(r, note: note)
        let review = try await AppModel.shared.ai.reviewInstall(payload, ids: ids, lab: true)
        guard var cur = runs.first(where: { $0.id == lab.runID })?.report else { return }
        cur.aiReview = review
        saveReport(cur, run: lab.runID)
    }

    func saveReport(_ r: InstallReport, run id: String) {
        if let d = try? JSONEncoder.lab.encode(r) { try? d.write(to: Lab.run(id).appendingPathComponent("report.json"), options: .atomic) }
        refresh()
    }
}
