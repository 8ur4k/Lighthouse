import Foundation
import AppKit
import CoreServices
import LighthouseKit

/// One script module as the app sees it: where it lives, its manifest, its screen and its log.
@MainActor
@Observable
final class UserModule: Identifiable {
    let id: String
    var folder: URL
    /// A folder the user works in (made from the template or linked): saving a file reloads it. Otherwise an installed
    /// copy inside Lighthouse's data folder; a new version arrives as an update.
    var isDev: Bool
    var manifest: ModuleManifest?
    var problem: String?
    var status: ModuleRuntime.Status = .stopped
    var node: ModuleNode?
    var overview: ModuleNode?
    var logs: [ModuleLogLine] = []
    var counters = ModuleCounters()
    var reloads = 0
    /// The native program came prebuilt with the module (this Mac has no compiler).
    var prebuilt = false
    /// What it did since it was added (trust card) and the last AI review of its code.
    var trust = ModuleTrustRecord()
    var review: ModuleReview?
    /// Hash of its current code, to tell whether `review` still matches it.
    var codeHash = ""
    /// Where it came from: nil = a file or folder, "library" = the community library.
    var source: String?
    @ObservationIgnored var trustBase = ModuleTrustRecord()
    @ObservationIgnored var sessionStart = Date()
    @ObservationIgnored var trustLoaded = false
    @ObservationIgnored var runGeneration = 0
    @ObservationIgnored var runtime: ModuleRuntime?

    init(id: String, folder: URL, isDev: Bool) {
        self.id = id
        self.folder = folder
        self.isDev = isDev
    }

    var name: String { manifest?.name ?? id }
    var symbol: String { manifest?.symbol ?? "puzzlepiece.fill" }
    var errorCount: Int { logs.filter { $0.level == "error" }.count }
}

/// Script modules: kept in `Modules/modules.json` (id, folder, dev), installed copies in `Modules/<id>/`, their data in
/// `ModuleData/<id>/`. Starts them at launch, reloads development folders on save, installs from a folder or a
/// `.lhmodule` / `.zip` file, removes them (an installed copy to the Trash; a development folder is never touched).
@MainActor
@Observable
final class UserModuleStore {
    private(set) var modules: [UserModule] = []
    /// The module an AI agent works on (see `ModuleStudio`); nil = the Studio is closed.
    var studio: ModuleStudio?
    let library = ModuleLibrary()
    /// The module shown in the install review sheet (not installed yet): Claude may be asked to review it as "pending".
    var pendingReview: Candidate?
    var pendingReviewResult: ModuleReview?
    /// Modules whose code an agent received for a review in this run (only those may get a review back).
    @ObservationIgnored var reviewsRequested: Set<String> = []
    nonisolated static let pendingKey = "pending"

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var pump: Timer?
    @ObservationIgnored private var pendingReload: [String: DispatchWorkItem] = [:]

    nonisolated static var root: URL { WT.userDataDir.appendingPathComponent("Modules", isDirectory: true) }
    nonisolated static var dataRoot: URL { WT.userDataDir.appendingPathComponent("ModuleData", isDirectory: true) }
    private static var listURL: URL { root.appendingPathComponent("modules.json") }

    private struct Record: Codable { var id: String; var path: String; var dev: Bool; var source: String? }

    func module(_ id: String?) -> UserModule? { id.flatMap { i in modules.first { $0.id == i } } }

    // MARK: Start

    func start() {
        if WT.isDemo {
            // `--demo-user-module <folder>`: a module folder shown in a demo copy (README pictures, checks).
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--demo-user-module"), i + 1 < args.count {
                let m = UserModule(id: "demo", folder: URL(fileURLWithPath: args[i + 1]), isDev: true)
                if case .success(let man) = ModuleManifest.load(folder: m.folder) {
                    m.manifest = man
                    let real = UserModule(id: man.id, folder: m.folder, isDev: true)
                    modules = [real]
                    run(real)
                    pump = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                        MainActor.assumeIsolated { AppModel.shared.userModules.tick() }
                    }
                }
            }
            return
        }
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: Self.listURL), let recs = try? JSONDecoder().decode([Record].self, from: d) {
            modules = recs.map { r in
                let m = UserModule(id: r.id, folder: URL(fileURLWithPath: r.path), isDev: r.dev)
                m.source = r.source
                return m
            }
        }
        for m in modules { run(m) }
        rewatch()
        // Modules added from the library look for their updates there (once at start, then whenever the Modules window opens).
        if modules.contains(where: { $0.source == "library" }) { Task { await library.refresh() } }
        pump = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.userModules.tick() }
        }
    }

    @ObservationIgnored private var ticks = 0
    private func tick() {
        pumpHostData()
        ticks += 1
        if ticks % 5 == 0 {
            for m in modules where m.trustLoaded && m.runtime != nil {
                m.trust = m.trustBase.adding(m.counters, seconds: Date().timeIntervalSince(m.sessionStart))
            }
        }
        if ticks % 60 == 0 { saveTrust() }
    }

    func saveTrust() {
        guard !WT.isDemo else { return }
        for m in modules where m.trustLoaded { m.trust.save(m.id) }
    }

    private func save() {
        let recs = modules.map { Record(id: $0.id, path: $0.folder.path, dev: $0.isDev, source: $0.source) }
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(recs) { try? d.write(to: Self.listURL, options: .atomic) }
    }

    // MARK: Run

    private func run(_ m: UserModule) {
        m.runtime?.stop()
        m.runtime = nil
        if m.trustLoaded {
            if !WT.isDemo { m.trust.save(m.id) }
        } else {
            m.trust = ModuleTrustRecord.load(m.id)
            m.review = ModuleReview.load(m.id)
            m.trustLoaded = true
        }
        m.trustBase = m.trust
        m.sessionStart = Date()
        m.node = nil
        m.overview = nil
        // Installed copies from before categories keep working (in "Other"); a development folder must name one.
        switch ModuleManifest.load(folder: m.folder, requireCategory: m.isDev) {
        case .failure(let p):
            m.problem = p.message
            m.status = .failed(p.message)
            return
        case .success(let man):
            m.manifest = man
            m.problem = nil
        }
        guard let man = m.manifest else { return }
        m.runGeneration += 1
        guard man.perms.native == true else { launch(m, man, worker: nil); return }
        // The native part is built first (seconds; minutes the first time), off the main thread.
        let gen = m.runGeneration, folder = m.folder
        m.status = .building
        m.prebuilt = false
        Task.detached(priority: .userInitiated) {
            let outcome = ModuleBuilder.ensure(folder)
            await MainActor.run {
                guard m.runGeneration == gen, self.modules.contains(where: { $0 === m }) else { return }
                switch outcome {
                case .built(let url, let sec):
                    m.logs.append(ModuleLogLine(level: "info", text: String(localized: "Native part built in \(String(format: "%.1f", sec)) s.")))
                    self.launch(m, man, worker: url)
                case .upToDate(let url):
                    self.launch(m, man, worker: url)
                case .prebuilt(let url):
                    m.prebuilt = true
                    m.logs.append(ModuleLogLine(level: "warn", text: String(localized: "Using the native program that came with the module: this Mac cannot build it from its source (no Command Line Tools).")))
                    self.launch(m, man, worker: url)
                case .failed(let msg, let lines):
                    for l in lines.prefix(60) { m.logs.append(ModuleLogLine(level: l.contains("error:") ? "error" : "log", text: l)) }
                    m.status = .failed(msg)
                }
            }
        }
    }

    private func launch(_ m: UserModule, _ man: ModuleManifest, worker: URL?) {
        let rt = ModuleRuntime(manifest: man, folder: m.folder, dataDir: Self.dataRoot.appendingPathComponent(man.id, isDirectory: true), workerURL: worker)
        rt.onRender = { [weak m] node, overview in
            guard let m else { return }
            if m.node != node { m.node = node }
            if m.overview != overview { m.overview = overview }
        }
        rt.onStatus = { [weak m] s in m?.status = s }
        rt.onLog = { [weak m] line in
            guard let m else { return }
            m.logs.append(line)
            if m.logs.count > 400 { m.logs.removeFirst(m.logs.count - 400) }
        }
        rt.onCounters = { [weak m] c in
            guard let m, m.counters != c else { return }
            m.counters = c
            m.trust = m.trustBase.adding(c, seconds: Date().timeIntervalSince(m.sessionStart))
        }
        m.codeHash = ModuleCode.collect(m.folder).hash
        let name = man.name, mid = man.id
        rt.onNotify = { title, body in
            Notifier.shared.send(id: "module-\(mid)-\(UUID().uuidString)", title: "\(name): \(title)", body: body, cooldown: 0)
        }
        m.status = .starting
        m.runtime = rt
        pumpHostData()
        rt.start()
    }

    func reload(_ m: UserModule) {
        m.logs.append(ModuleLogLine(level: "info", text: String(localized: "Reloaded")))
        m.reloads += 1
        run(m)
    }

    func stopAll() {
        for m in modules where m.trustLoaded { m.trust = m.trustBase.adding(m.counters, seconds: Date().timeIntervalSince(m.sessionStart)) }
        saveTrust()
        for m in modules { m.runtime?.stop() }
    }

    // MARK: Figures for the modules (main thread, once a second while one may read them)

    func pumpHostData() {
        let running = modules.compactMap(\.manifest)
        let wantsSystem = running.contains { $0.perms.system == true }
        let wantsProcs = running.contains { $0.perms.processes == true }
        guard wantsSystem || wantsProcs else { return }
        let app = AppModel.shared
        let s = app.system.snapshot
        let root = app.storage.rootVolume
        let sys: JSONValue = [
            "cpu": .number(s.cpuTotal), "cpuPerformance": .number(s.pCoreLoad), "cpuEfficiency": .number(s.eCoreLoad),
            "cores": .number(CPUScale.cores),
            "memoryUsed": .number(Double(s.memory.used)), "memoryTotal": .number(Double(s.memory.total)),
            "memoryPressure": .string(app.system.memoryPressureText),
            "swapUsed": .number(Double(s.memory.swapUsed)),
            "gpu": .number(s.gpu.utilization), "gpuModel": .string(s.gpu.model),
            "diskFree": .number(Double(root?.available ?? 0)), "diskTotal": .number(Double(root?.total ?? 0)),
            "diskRead": .number(s.diskReadRate), "diskWrite": .number(s.diskWriteRate),
            "battery": s.battery.present ? .object(["percent": .number(s.battery.percent), "charging": .bool(s.battery.isCharging),
                                                     "health": .number(s.battery.healthPercent), "cycles": .number(Double(s.battery.cycleCount))]) : .null,
            "uptime": .number(Date().timeIntervalSince(s.bootTime)),
            "chip": .string(app.system.chipName), "os": .string(OSInfo.display),
            "thermal": .string(["nominal", "fair", "serious", "critical"][min(3, s.thermal.rawValue)]),
        ]
        var procs: String?
        if wantsProcs {
            let list: [JSONValue] = app.processes.groups.sorted { $0.cpu > $1.cpu }.prefix(200).map { g in
                ["name": .string(g.name), "bundleId": g.bundleID.map(JSONValue.string) ?? .null, "cpu": .number(CPUScale.share(g.cpu)),
                 "memory": .number(Double(g.memory)), "energy": .number(g.power), "processes": .number(Double(g.pids.count))]
            }
            procs = (try? String(data: JSONEncoder().encode(list), encoding: .utf8)) ?? "[]"
        }
        let sysText = (try? String(data: JSONEncoder().encode(sys), encoding: .utf8)) ?? "{}"
        ModuleHostData.shared.set(system: sysText, processes: procs)
    }

    // MARK: Development folders: reload on save

    private func rewatch() {
        watcher = nil
        let dev = modules.filter(\.isDev).map(\.folder.path)
        guard !dev.isEmpty else { return }
        watcher = FolderWatcher(paths: dev) { [weak self] changed in
            MainActor.assumeIsolated { self?.changed(changed) }
        }
    }

    private func changed(_ paths: [String]) {
        for m in modules where m.isDev {
            let root = m.folder.path + "/"
            guard paths.contains(where: { $0.hasPrefix(root) && !$0.contains("/.") }) else { continue }
            pendingReload[m.id]?.cancel()
            let w = DispatchWorkItem { [weak self, weak m] in
                MainActor.assumeIsolated { if let m { self?.reload(m) } }
            }
            pendingReload[m.id] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
        }
    }

    // MARK: Create

    /// Writes the template into a new folder and adds it as a development module.
    func create(name: String, in parent: URL, category: ModuleKind = .tools) throws -> UserModule {
        let slug = ModuleTemplate.slug(name)
        var folder = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(name) \(n)", isDirectory: true); n += 1
        }
        let id = "local.\(NSUserName().lowercased().filter { $0.isLetter || $0.isNumber }.ifEmpty("me")).\(slug)"
        try ModuleTemplate.write(to: folder, id: uniqueID(id), name: name, category: category)
        return link(folder: folder)!
    }

    private func uniqueID(_ base: String) -> String {
        var id = base, n = 2
        while modules.contains(where: { $0.id == id }) { id = "\(base)-\(n)"; n += 1 }
        return id
    }

    /// Adds a folder as a development module (also an existing module someone works on).
    @discardableResult
    func link(folder: URL) -> UserModule? {
        guard case .success(let man) = ModuleManifest.load(folder: folder) else { return nil }
        if let old = module(man.id) { remove(old, deleteData: false) }
        let m = UserModule(id: man.id, folder: folder, isDev: true)
        modules.append(m)
        save()
        run(m)
        rewatch()
        return m
    }

    // MARK: Install from a file or folder

    struct Candidate: Identifiable {
        var id: String { manifest.id }
        var manifest: ModuleManifest
        /// A folder with the module (a temporary copy for an archive).
        var folder: URL
        var isArchive: Bool
        var files: Int
        var size: Int64
        /// The installed version, when this is an update.
        var installed: ModuleManifest?
        /// Hosts and other uses found in the code (shown in the review; the permissions are what is enforced).
        var codeHosts: [String]
        /// Addresses found in the native (Swift) code: NOT limited by the permissions.
        var nativeHosts: [String] = []
        /// A built program came with the module.
        var hasBinary = false
        /// This Mac can build the native part from its source.
        var canBuild = false
        /// "library" when it was downloaded from the community library.
        var source: String?
    }

    /// Reads a folder, `.lhmodule` or `.zip` for the review sheet. Nothing is installed yet.
    func inspect(_ url: URL) -> Result<Candidate, ModuleProblem> {
        var folder = url
        var archive = false
        let ext = url.pathExtension.lowercased()
        if ext == "lhmodule" || ext == "zip" {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lh-module-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            let r = Shell.runFull("/usr/bin/ditto", ["-x", "-k", url.path, tmp.path], timeout: 60)
            guard r.status == 0 else { return .failure(ModuleProblem(String(localized: "The file could not be opened: \(r.err)"))) }
            folder = Self.moduleFolder(in: tmp) ?? tmp
            archive = true
        }
        switch ModuleManifest.load(folder: folder) {
        case .failure(let p): return .failure(p)
        case .success(let man):
            var files = 0
            var size: Int64 = 0
            var hosts = Set<String>()
            var nativeHosts = Set<String>()
            if let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) {
                for case let f as URL in e {
                    if (try? f.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                        return .failure(ModuleProblem(String(localized: "The module contains a link (\(f.lastPathComponent)); links are not allowed.")))
                    }
                    let s = Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    files += 1
                    size += s
                    if ["js", "mjs", "cjs"].contains(f.pathExtension.lowercased()), s < 2_000_000, let t = try? String(contentsOf: f, encoding: .utf8) {
                        hosts.formUnion(Self.hosts(in: t))
                    }
                    if f.pathExtension.lowercased() == "swift", s < 2_000_000, let t = try? String(contentsOf: f, encoding: .utf8) {
                        nativeHosts.formUnion(Self.hosts(in: t))
                    }
                }
            }
            if size > 50_000_000 { return .failure(ModuleProblem(String(localized: "The module is larger than 50 MB."))) }
            let installed = module(man.id).flatMap { $0.isDev ? nil : $0.manifest }
            let native = man.perms.native == true
            return .success(Candidate(manifest: man, folder: folder, isArchive: archive, files: files, size: size,
                                      installed: installed, codeHosts: hosts.sorted(), nativeHosts: nativeHosts.sorted(),
                                      hasBinary: native && FileManager.default.isExecutableFile(atPath: ModuleBuilder.binary(folder).path),
                                      canBuild: native && ModuleBuilder.compilerAvailable))
        }
    }

    /// Copies the module into Lighthouse (an update replaces the old copy; its data stays).
    func install(_ c: Candidate) throws {
        let dest = Self.root.appendingPathComponent(c.manifest.id, isDirectory: true)
        if let old = module(c.manifest.id) {
            old.runtime?.stop()
            modules.removeAll { $0.id == old.id }
        }
        let fm = FileManager.default
        try fm.createDirectory(at: Self.root, withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.copyItem(at: c.folder, to: dest)
        // A native part is built here from its source whenever this Mac can: a binary that came with the module is used
        // only without a compiler (and then marked in the review and on the module). The user reviewed and accepted the
        // module, so the download mark is removed (macOS would refuse an unnotarized program that carries it).
        if c.manifest.perms.native == true, ModuleBuilder.compilerAvailable {
            try? fm.removeItem(at: dest.appendingPathComponent(".build"))
        }
        _ = Shell.runFull("/usr/bin/xattr", ["-r", "-d", "com.apple.quarantine", dest.path], timeout: 20)
        if c.isArchive { try? fm.removeItem(at: c.folder.deletingLastPathComponent()) }
        let m = UserModule(id: c.manifest.id, folder: dest, isDev: false)
        m.source = c.source
        modules.append(m)
        save()
        run(m)
        rewatch()
    }

    /// Removes a module: an installed copy goes to the Trash; a development folder stays where it is.
    /// Removes a module and what Lighthouse keeps for it: the installed copy goes to the Trash (a development folder is
    /// never touched), its trust card and review are deleted, its data folder (its vault) goes to the Trash unless kept.
    func remove(_ m: UserModule, deleteData: Bool) {
        let data = Self.dataRoot.appendingPathComponent(m.id, isDirectory: true)
        removeFromList(m)
        if !m.isDev { try? FileManager.default.trashItem(at: m.folder, resultingItemURL: nil) }
        if deleteData {
            try? FileManager.default.trashItem(at: data, resultingItemURL: nil)
        } else {
            for f in ["trust.json", "review.json"] { try? FileManager.default.removeItem(at: data.appendingPathComponent(f)) }
        }
    }

    /// Stops it and takes it off the list (demo: only this).
    func removeFromList(_ m: UserModule) {
        if studio?.moduleID == m.id { stopStudio() }
        m.runtime?.stop()
        m.runtime = nil
        m.trustLoaded = false
        modules.removeAll { $0.id == m.id }
        reviewsRequested.remove(m.id)
        if AppModel.shared.section == .custom && AppModel.shared.userModuleID == m.id { AppModel.shared.section = .overview }
        if WT.isDemo { return }
        save()
        rewatch()
    }

    /// A shareable `.lhmodule` file (a zip): the module's files without editor/VCS leftovers; of `.build` only the built
    /// native program and its source stamp (for Macs without Command Line Tools; others rebuild it from the source).
    func export(_ m: UserModule, to url: URL) -> String? {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("lh-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let copy = tmp.appendingPathComponent(m.folder.lastPathComponent, isDirectory: true)
        do {
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            try fm.copyItem(at: m.folder, to: copy)
        } catch { return error.localizedDescription }
        for junk in [".git", "node_modules", ".vscode", ".idea"] { try? fm.removeItem(at: copy.appendingPathComponent(junk)) }
        if let e = fm.enumerator(at: copy, includingPropertiesForKeys: nil) {
            for case let f as URL in e where f.lastPathComponent == ".DS_Store" { try? fm.removeItem(at: f) }
        }
        let build = copy.appendingPathComponent(".build")
        if m.manifest?.perms.native == true, ModuleBuilder.isCurrent(m.folder) {
            for f in (try? fm.contentsOfDirectory(at: build, includingPropertiesForKeys: nil)) ?? []
            where !["lighthouse-worker", "sources.sha256"].contains(f.lastPathComponent) { try? fm.removeItem(at: f) }
        } else {
            try? fm.removeItem(at: build)
        }
        try? fm.removeItem(at: url)
        let r = Shell.runFull("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", copy.path, url.path], timeout: 120)
        return r.status == 0 ? nil : r.err
    }

    private static func moduleFolder(in dir: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent(ModuleManifest.fileName).path) { return dir }
        let subs = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.filter { !$0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.hasPrefix("__MACOSX") } ?? []
        return subs.first { fm.fileExists(atPath: $0.appendingPathComponent(ModuleManifest.fileName).path) }
    }

    static func hosts(in text: String) -> Set<String> {
        guard let re = try? NSRegularExpression(pattern: #"[a-zA-Z][a-zA-Z0-9+.-]*://([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})"#) else { return [] }
        var out = Set<String>()
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range(at: 1), in: text) { out.insert(text[r].lowercased()) }
        }
        return out
    }
}

/// FSEvents on a few folders (file-level events), reported on the main queue.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    init(paths: [String], onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, pathsPtr, _, _ in
            guard let info else { return }
            let me = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(pathsPtr, to: NSArray.self) as? [String] ?? []
            me.onChange(Array(arr.prefix(count)))
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2, flags) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    deinit {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }
}
