import AppKit
import WatchtowerKit

/// The one-time setup of the clean lab Mac: the person creates the made-up account in Apple's Setup Assistant (the
/// window says exactly what to type), then the lab gives the Mac a lived-in life on its own.
final class LabSetup {
    private var session: LabSession?
    private var state = LabState.load()

    func start() {
        if state.account.isEmpty {
            state.account = Lab.defaultAccount
            state.fullName = Lab.defaultFullName
            state.password = Self.makePassword()
        }
        state.phase = .settingUp
        state.message = String(localized: "Waiting for the lab Mac's Setup Assistant.")
        state.save()
        do {
            let log = LabNetLog(url: Lab.dir.appendingPathComponent("setup-network.jsonl"))
            let stack = LabStack(config: LabNetConfig(mode: .mediated, tls: .passthrough, timeOffset: 0), log: log, tls: nil)
            let s = try LabSession(files: LabMachine.Files(dir: Lab.base), stack: stack, title: String(localized: "Analysis Lab — one-time setup"))
            session = s
            s.setStatus(String(localized: "Set up the lab Mac once"),
                        String(localized: "In Setup Assistant: name \(state.fullName), account \(state.account), password \(state.password). Do not sign in with an Apple Account. Skip everything optional."))
            _ = s.addButton(String(localized: "Finish Setup"), symbol: "checkmark.circle", prominent: true) { [weak self] in self?.finish() }
            s.onStopped = { [weak self] err in self?.stopped(err) }
            s.onCloseRequest = { [weak self] in self?.finish(); return false }
            s.start()
        } catch {
            state.phase = .needsSetup
            state.message = error.localizedDescription
            state.save()
            exit(1)
        }
    }

    static func makePassword() -> String {
        let words = ["kartal", "deniz", "bulut", "nehir", "orman", "yildiz", "toprak", "ruzgar"]
        return words.randomElement()!.capitalized + String(Int.random(in: 10...99)) + ["!", ".", "*"].randomElement()!
    }

    private func finish() {
        session?.setStatus(String(localized: "Shutting the lab Mac down…"))
        session?.shutDown { [weak self] in self?.stopped(nil) }
    }

    private func stopped(_ err: Error?) {
        state = LabState.load()
        if let err { state.message = err.localizedDescription }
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
