import AppKit
import WatchtowerKit

/// The one-time setup of the clean lab Mac, in three starts:
/// 1. the person creates the made-up account in Apple's Setup Assistant (the window says exactly what to type);
/// 2. with the lab Mac off, photos and documents are written into its disk from here, plus a one-time login script;
///    the lab Mac starts again, the script sets it up (name, no sleep, auto login, the lab certificate, some browsing)
///    and shuts it down;
/// 3. a quiet run without any file: what macOS changes by itself in a run, left out of every report later.
final class LabSetup {
    private var session: LabSession?
    private var state = LabState.load()
    private var stage = 0
    private var steps: [String] = []

    static let stages = ["assistant", "provision", "quiet"]
    private var stageFile: URL { Lab.dir.appendingPathComponent("setup-stage.txt") }

    func start() {
        if state.account.isEmpty {
            state.account = Lab.defaultAccount
            state.fullName = Lab.defaultFullName
            state.password = Self.makePassword()
        }
        let saved = (try? String(contentsOf: stageFile, encoding: .utf8)).flatMap { Self.stages.firstIndex(of: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        stage = saved
        state.phase = .settingUp
        state.save()
        run()
    }

    private func setStage(_ n: Int) {
        stage = n
        try? Self.stages[min(n, Self.stages.count - 1)].write(to: stageFile, atomically: true, encoding: .utf8)
    }

    private func run() {
        do {
            switch stage {
            case 0: try assistant()
            case 1: try provision()
            default: try quietRun()
            }
        } catch {
            state = LabState.load()
            state.phase = .needsSetup
            state.message = error.localizedDescription
            state.save()
            exit(1)
        }
    }

    // 1. Setup Assistant (by hand).
    private func assistant() throws {
        state.message = String(localized: "Waiting for the lab Mac's Setup Assistant.")
        state.save()
        let s = try newSession(LabMachine.Files(dir: Lab.base), ca: false, title: String(localized: "Analysis Lab — one-time setup"))
        s.setStatus(String(localized: "Set up the lab Mac once (1 of 3)"),
                    String(localized: "In Setup Assistant: name \(state.fullName), account \(state.account), password \(state.password). Do not sign in with an Apple Account. Skip everything optional."))
        _ = s.addButton(String(localized: "Done, Continue"), symbol: "checkmark.circle", prominent: true) { [weak self] in
            guard let self else { return }
            self.session?.setStatus(String(localized: "Shutting the lab Mac down…"))
            self.session?.shutDown { self.next(1) }
        }
        s.onStopped = { [weak self] err in self?.stopped(err) }
        s.onCloseRequest = { [weak self] in self?.quit(); return false }
        s.start()
    }

    // 2. Life from the outside, then the login script inside.
    private func provision() throws {
        state.message = String(localized: "Giving the lab Mac a lived-in life…")
        state.save()
        let mnt = Lab.dir.appendingPathComponent("mnt-setup", isDirectory: true)
        let m = try LabDisk.mount(LabMachine.Files(dir: Lab.base).disk, at: mnt, writable: true)
        defer { LabDisk.unmount(m) }
        let home = m.root.appendingPathComponent("Users/\(state.account)")
        guard FileManager.default.fileExists(atPath: home.path) else {
            throw NSError(domain: "lab", code: 3, userInfo: [NSLocalizedDescriptionKey: String(localized: "The lab Mac has no account \(state.account) yet: finish Setup Assistant first.")])
        }
        let lifeScript = FileManager.default.temporaryDirectory.appendingPathComponent("lab-life-\(UUID().uuidString).sh")
        try LabProvision.life(fullName: state.fullName).write(to: lifeScript, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: lifeScript) }
        let (st, _, err) = LabDisk.run("/bin/bash", [lifeScript.path, home.path])
        if st != 0 { NSLog("lab life script: %@", err) }
        // The one-time login script.
        let script = home.appendingPathComponent(".lab-firstrun.sh")
        try LabProvision.script(account: state.account, fullName: state.fullName, password: state.password).write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o700)
        let agents = home.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["Label": "io.lab.firstrun", "ProgramArguments": ["/bin/bash", "/Users/\(state.account)/.lab-firstrun.sh"], "RunAtLoad": true]
        let pd = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try pd.write(to: agents.appendingPathComponent("io.lab.firstrun.plist"))
        chmod(agents.appendingPathComponent("io.lab.firstrun.plist").path, 0o644)
        LabDisk.unmount(m)

        let s = try newSession(LabMachine.Files(dir: Lab.base), ca: true, title: String(localized: "Analysis Lab — one-time setup"))
        s.setStatus(String(localized: "Preparing the lab Mac (2 of 3)"),
                    String(localized: "If it asks, log in as \(state.account) with the password \(state.password). The rest happens by itself and the lab Mac shuts down (a few minutes)."))
        s.stack.onRouterRequest = { [weak self] path in
            DispatchQueue.main.async { self?.routerStep(path) }
        }
        s.onStopped = { [weak self] err in
            guard let self else { return }
            if err == nil, self.steps.contains("done") { self.next(2) } else { self.stopped(err) }
        }
        s.onCloseRequest = { [weak self] in self?.quit(); return false }
        s.start()
    }

    private func routerStep(_ path: String) {
        guard path.hasPrefix("/step/") else { return }
        let step = String(path.dropFirst(6))
        steps.append(step)
        let names = ["start": String(localized: "starting"), "settings": String(localized: "settings"), "cert-ok": String(localized: "certificate trusted"),
                     "cert-failed": String(localized: "certificate NOT trusted"), "terminal": String(localized: "Terminal history"),
                     "browsing": String(localized: "browsing"), "done": String(localized: "done, shutting down")]
        session?.setStatus(String(localized: "Preparing the lab Mac (2 of 3)"), String(localized: "Step: \(names[step] ?? step)"))
        if step == "cert-ok" { state.hasRootCertificate = true; state.save() }
        if step == "cert-failed" { state.hasRootCertificate = false; state.save() }
    }

    // 3. A quiet run: started and left alone for a while, then compared by the app.
    private func quietRun() throws {
        state.message = String(localized: "Measuring what macOS changes by itself…")
        state.save()
        let dir = Lab.dir.appendingPathComponent("quiet-run", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        let files = try LabMachine.cloneBase(to: dir)
        let s = try newSession(files, ca: false, title: String(localized: "Analysis Lab — one-time setup"))
        s.setStatus(String(localized: "Last step (3 of 3)"), String(localized: "The lab Mac runs untouched for 4 minutes, so later reports can leave out what macOS changes by itself."))
        s.onStopped = { [weak self] err in self?.finished(err) }
        s.onCloseRequest = { [weak self] in self?.quit(); return false }
        s.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 240) { [weak self] in
            self?.session?.setStatus(String(localized: "Shutting the lab Mac down…"))
            self?.session?.shutDown { self?.finished(nil) }
        }
    }

    private func newSession(_ files: LabMachine.Files, ca: Bool, title: String) throws -> LabSession {
        session?.window.orderOut(nil)
        session = nil
        let log = LabNetLog(url: Lab.dir.appendingPathComponent("setup-network.jsonl"))
        let stack = LabStack(config: LabNetConfig(mode: .mediated, tls: .passthrough, timeOffset: 0), log: log, tls: nil)
        if ca {
            let tls = try LabTLS(dir: Lab.caDir, queue: stack.q)
            stack.routerFiles = ["/ca.pem": try Data(contentsOf: tls.caCert)]
        }
        let s = try LabSession(files: files, stack: stack, title: title)
        session = s
        return s
    }

    private func next(_ n: Int) {
        session?.stack.stop()
        setStage(n)
        run()
    }

    static func makePassword() -> String {
        let words = ["kartal", "deniz", "bulut", "nehir", "orman", "yildiz", "toprak", "ruzgar"]
        return words.randomElement()!.capitalized + String(Int.random(in: 10...99)) + ["!", ".", "*"].randomElement()!
    }

    private func finished(_ err: Error?) {
        session?.stack.stop()
        state = LabState.load()
        if let err {
            state.phase = .needsSetup; state.message = err.localizedDescription
        } else {
            state.phase = .ready; state.message = ""
            try? FileManager.default.removeItem(at: stageFile)
            // The clean Mac changed: the app lists it again.
            try? FileManager.default.removeItem(at: Lab.dir.appendingPathComponent("base-index.tsv"))
        }
        state.save()
        exit(err == nil ? 0 : 1)
    }

    /// Closed half way: it continues at the same stage next time.
    private func quit() {
        session?.setStatus(String(localized: "Shutting the lab Mac down…"))
        session?.shutDown { [weak self] in self?.stopped(nil) }
    }

    private func stopped(_ err: Error?) {
        session?.stack.stop()
        state = LabState.load()
        if let err { state.message = err.localizedDescription } else { state.message = String(localized: "The setup stopped half way; it continues where it stopped.") }
        state.phase = .needsSetup
        state.save()
        exit(err == nil ? 0 : 1)
    }
}

/// One analysis of a file in a fresh copy of the clean lab Mac.
final class LabRun {
    let id: String
    private var session: LabSession?
    private var status = LabRunStatus()

    init(id: String) { self.id = id }

    func start() {
        let dir = Lab.run(id)
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("run.json")), let cfg = try? JSONDecoder.lab.decode(LabRunConfig.self, from: d) else {
            fail("The analysis settings are missing."); return
        }
        do {
            status.phase = .preparing
            status.save(id)
            let files = try LabMachine.cloneBase(to: dir)
            try Self.place(URL(fileURLWithPath: cfg.file), in: files)
            let log = LabNetLog(url: dir.appendingPathComponent("network.jsonl"))
            let net = LabNetConfig(mode: cfg.internet == .fake ? .fake : .mediated, tls: cfg.https == .read ? .intercept : .passthrough, timeOffset: 0)
            let stack = LabStack(config: net, log: log, tls: nil)
            stack.tls = try LabTLS(dir: Lab.caDir, queue: stack.q)
            let name = (cfg.file as NSString).lastPathComponent
            let s = try LabSession(files: files, stack: stack, title: String(localized: "Analysis Lab — \(name)"))
            session = s
            s.setStatus(String(localized: "Analysing \(name)"),
                        String(localized: "Use the lab Mac as you would your own: the file is in Downloads. Nothing here can reach your Mac."))
            let jump = NSPopUpButton(frame: .zero, pullsDown: true)
            jump.addItem(withTitle: String(localized: "Move Clock Forward"))
            for (t, secs) in [(String(localized: "1 hour"), 3600.0), (String(localized: "1 day"), 86400), (String(localized: "1 week"), 7 * 86400), (String(localized: "1 month"), 30 * 86400)] {
                let item = NSMenuItem(title: t, action: #selector(JumpTarget.jump(_:)), keyEquivalent: "")
                item.representedObject = secs
                item.target = jumpTarget
                jump.menu?.addItem(item)
            }
            jumpTarget.run = self
            s.bar.addArrangedSubview(jump)
            _ = s.addButton(String(localized: "Finish and Report"), symbol: "doc.text.magnifyingglass", prominent: true) { [weak self] in self?.finish() }
            s.onStopped = { [weak self] err in self?.stopped(err) }
            s.onCloseRequest = { [weak self] in self?.finish(); return false }
            status.phase = .booting
            status.started = Date()
            status.save(id)
            s.start()
            status.phase = .running
            status.save(id)
        } catch { fail(error.localizedDescription) }
    }

    /// Puts the file into the lab Mac's Downloads folder (its disk mounted here while it is off), marked as downloaded
    /// by Safari a minute ago, as a real download would be (so Gatekeeper checks it like on the person's Mac).
    static func place(_ file: URL, in files: LabMachine.Files) throws {
        let account = LabState.load().account.isEmpty ? Lab.defaultAccount : LabState.load().account
        let mnt = files.dir.appendingPathComponent("mnt", isDirectory: true)
        let m = try LabDisk.mount(files.disk, at: mnt, writable: true)
        defer { LabDisk.unmount(m) }
        let downloads = m.root.appendingPathComponent("Users/\(account)/Downloads", isDirectory: true)
        let dst = downloads.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: dst)
        let (st, _, err) = LabDisk.run("/usr/bin/ditto", ["--norsrc", "--noextattr", "--noacl", file.path, dst.path])
        guard st == 0 else { throw NSError(domain: "lab", code: 4, userInfo: [NSLocalizedDescriptionKey: err]) }
        let t = Date().addingTimeInterval(-60)
        let q = String(format: "0083;%08x;Safari;%@", Int(t.timeIntervalSince1970), UUID().uuidString)
        _ = q.withCString { setxattr(dst.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        let from = ["https://download.example-files.com/" + (file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""), "https://www.google.com/"]
        if let d = try? PropertyListSerialization.data(fromPropertyList: from, format: .binary, options: 0) {
            _ = d.withUnsafeBytes { setxattr(dst.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, d.count, 0, 0) }
        }
        try? FileManager.default.setAttributes([.modificationDate: t, .creationDate: t], ofItemAtPath: dst.path)
    }

    private let jumpTarget = JumpTarget()
    final class JumpTarget: NSObject {
        weak var run: LabRun?
        @objc func jump(_ sender: NSMenuItem) {
            guard let secs = sender.representedObject as? Double, let run else { return }
            run.session?.jumpTime(secs)
            run.status.timeJumps.append(.init(at: Date(), seconds: secs))
            run.status.save(run.id)
        }
    }

    private func finish() {
        status.phase = .stopping
        status.save(id)
        session?.setStatus(String(localized: "Shutting the lab Mac down…"), String(localized: "The report is made from the lab Mac's disk, its own logs and the network record."))
        session?.shutDown { [weak self] in self?.stopped(nil) }
    }

    private func stopped(_ err: Error?) {
        session?.stack.stop()
        status.ended = Date()
        if let err { status.phase = .failed; status.message = err.localizedDescription } else { status.phase = .analysing }
        status.save(id)
        exit(err == nil ? 0 : 1)
    }

    private func fail(_ msg: String) {
        status.phase = .failed
        status.message = msg
        status.save(id)
        exit(1)
    }
}
