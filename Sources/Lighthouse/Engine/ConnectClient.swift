import AppKit
import Foundation
import Observation

/// Connection to the PharOS Connect service (user launchd agent `io.lighthouse.connect`). The service works on its own:
/// this shows what it knows, passes on what the user wants and installs or removes it. Everything lives in the user's
/// folders, so none of it needs an administrator prompt.
@MainActor
@Observable
final class ConnectClient {
    enum ServiceState: Equatable {
        case notInstalled, installing, connecting, running, failed(String)
        var title: String {
            switch self {
            case .notInstalled: return String(localized: "Not installed")
            case .installing: return String(localized: "Installing…")
            case .connecting: return String(localized: "Connecting…")
            case .running: return String(localized: "Running")
            case .failed(let m): return m
            }
        }
    }

    var state: ServiceState = .connecting
    var status = ConnectStatus()
    var actionError: String?
    var busy: Bool { state == .installing }
    var isRunning: Bool { state == .running }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: Connect.plistURL.path) }
    var updateAvailable: Bool { isRunning && status.build < Connect.serviceBuild }
    /// The service is there but may not touch mouse and keyboard yet.
    var needsPermission: Bool { isRunning && status.enabled && !status.accessibility }

    @ObservationIgnored private var conn: LineConnection?
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var unreachableSince: Date?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored var onEvent: ((String, String) -> Void)?

    /// The devices of the other computers in Core Audio: nil when they are not set up. Read again after every change.
    private(set) var soundBuild = ConnectClient.installedSound()
    var settingUpSound = false
    /// Sharing sound was turned down ("Don't Use") or taken away again: then nothing asks for it any more.
    var soundDeclined = UserDefaults.standard.bool(forKey: "connect.soundDeclined") {
        didSet { if !WT.isDemo { UserDefaults.standard.set(soundDeclined, forKey: "connect.soundDeclined") } }
    }
    /// The devices are missing, or an older build of them is there, and nobody said that they are not wanted.
    var needsSound: Bool { isRunning && status.enabled && status.speaker != nil && !settingUpSound && (soundBuild == nil ? !soundDeclined : soundUpdateAvailable) }
    var needsMicrophone: Bool { isRunning && status.enabled && status.microphone == true && status.hearing == false }
    /// Only PharOS can use the camera of another computer.
    var knowsPharOS: Bool { status.known.contains { $0.kind != "mac" } }
    var needsCamera: Bool { isRunning && status.enabled && knowsPharOS && status.camera == true && status.seeing == false }
    var soundUpdateAvailable: Bool { soundBuild.map { $0 < Connect.soundBuild } ?? false }

    // MARK: Connection

    func start() {
        guard retryTimer == nil else { return }
        connect()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.connect() } }
        // "PharOS Connect Settings…" in the service's menu.
        observer = DistributedNotificationCenter.default().addObserver(forName: .init(Connect.openSettingsNotification), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppModel.shared.section = .connect
                NSApp.activate()
                NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// The module was removed: stop watching the service (it is uninstalled separately).
    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        conn?.close()
        conn = nil
        state = .notInstalled
    }

    private func connect() {
        guard state != .installing, conn == nil else { return }
        guard let fd = UnixSocket.connect(path: Connect.socketPath) else { unreachable(); return }
        unreachableSince = nil
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "connect.client"))
        c.onLine = { [weak self] data in
            guard let s = JSONValue.parse(data).flatMap({ try? $0.decode(ConnectStatus.self) }) else { return }
            DispatchQueue.main.async { self?.apply(s) }
        }
        c.onClose = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.conn === c else { return }
                self.conn = nil
                if self.state == .running { self.state = .connecting }
            }
        }
        conn = c
        c.start()
        send(.status)
    }

    private func apply(_ s: ConnectStatus) {
        if status != s { status = s }
        if state == .connecting { state = .running }
    }

    private func unreachable() {
        let next: ServiceState
        if !isInstalled {
            next = .notInstalled
            unreachableSince = nil
        } else {
            let since = unreachableSince ?? Date()
            unreachableSince = since
            next = Date().timeIntervalSince(since) < 12 ? .connecting : .failed(String(localized: "The service can't be reached"))
        }
        if state != next { state = next }
    }

    // MARK: What the user wants

    func send(_ r: ConnectRequest, _ id: String = "", on: Bool = false) {
        if WT.isDemo { demo(r, id, on: on); return }
        conn?.send(json: ["do": .string(r.rawValue), "id": .string(id), "on": .bool(on)])
    }

    func place(_ id: String, _ side: ConnectSide, _ offset: Int) {
        // Shown at once; the service answers with the same.
        if let i = status.known.firstIndex(where: { $0.id == id }) { status.known[i].side = side; status.known[i].offset = offset }
        conn?.send(json: ["do": .string(ConnectRequest.place.rawValue), "id": .string(id), "side": .string(side.rawValue), "offset": .num(offset)])
    }

    /// It would stand there: lines on both screens show where they meet.
    func mark(_ id: String, _ side: ConnectSide, _ offset: Int) {
        conn?.send(json: ["do": .string(ConnectRequest.mark.rawValue), "id": .string(id), "side": .string(side.rawValue), "offset": .num(offset)])
    }

    func demoWithoutSound() { soundBuild = nil; status.hearing = false; status.seeing = false }

    private func demo(_ r: ConnectRequest, _ id: String, on: Bool) {
        switch r {
        case .enable: status.enabled = on
        case .clipboard: status.clipboard = on
        case .awake: status.awake = on
        case .real: status.real = on
        case .speaker: status.speaker = on
        case .microphone: status.microphone = on
        case .camera: status.camera = on
        case .follow: status.follow = on
        case .link, .unlink: if let i = status.known.firstIndex(where: { $0.id == id }) { status.known[i].linked = r == .link }
        case .unblock: status.blocked.removeAll { $0.id == id }
        default: break
        }
    }

    // MARK: Sound

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func installedSound() -> Int? {
        if WT.isDemo { return Connect.soundBuild }
        guard let d = NSDictionary(contentsOfFile: Connect.soundPath + "/Contents/Info.plist") else { return nil }
        return (d["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
    }

    /// Core Audio loads plug-ins only from a folder of the system, and only when it starts; both need the administrator.
    func installSound() async {
        guard !settingUpSound, !WT.isDemo else { return }
        let src = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Lighthouse Connect Audio.driver").path
        guard let leaf = CodeSign.ownLeafCertificateHash() else {
            actionError = String(localized: "The service's signature could not be verified.")
            return
        }
        // Copied to a folder only root can write to, checked there, and only then put in its place.
        await changeSound("""
        #!/bin/sh
        set -e
        T="$(/usr/bin/mktemp -d /private/var/root/lighthouse.XXXXXX)"
        trap '/bin/rm -rf "$T"' EXIT
        /usr/bin/ditto \(Self.quoted(src)) "$T/new.driver"
        /usr/sbin/chown -R root:wheel "$T/new.driver"
        /bin/chmod -R go-w "$T/new.driver"
        /usr/bin/codesign --verify --strict -R='identifier "\(Connect.soundID)" and certificate leaf = H"\(leaf)"' "$T/new.driver"
        /bin/mkdir -p /Library/Audio/Plug-Ins/HAL
        /bin/rm -rf \(Self.quoted(Connect.soundPath))
        /bin/mv "$T/new.driver" \(Self.quoted(Connect.soundPath))
        /usr/bin/killall coreaudiod
        """, String(localized: "Lighthouse wants to add the speakers and microphones of your other computers to this Mac. Sound stops for a moment."))
    }

    func removeSound() async {
        await changeSound("""
        #!/bin/sh
        /bin/rm -rf \(Self.quoted(Connect.soundPath))
        /usr/bin/killall coreaudiod
        """, String(localized: "Lighthouse wants to remove the speakers and microphones of your other computers from this Mac. Sound stops for a moment."))
    }

    private func changeSound(_ script: String, _ prompt: String) async {
        settingUpSound = true
        let r = await AppModel.shared.helper.runPrivilegedResult(script: script, prompt: prompt)
        settingUpSound = false
        soundBuild = Self.installedSound()
        if r.status == 0 { soundDeclined = soundBuild == nil }
        // -128: the person did not want to.
        actionError = r.status == 0 || r.err.contains("-128") ? nil : String(localized: "The sound devices could not be changed: \(r.err)")
    }

    // MARK: Install / update / remove

    private var plist: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(Connect.label)</string>
          <key>ProgramArguments</key><array><string>\(Connect.executableURL.path)</string></array>
          <key>AssociatedBundleIdentifiers</key><array><string>\(WT.appBundleID)</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
          <key>LimitLoadToSessionType</key><string>Aqua</string>
          <key>ProcessType</key><string>Interactive</string>
          <key>ThrottleInterval</key><integer>5</integer>
          <key>StandardErrorPath</key><string>\(Connect.stderrURL.path)</string>
        </dict></plist>
        """
    }

    private nonisolated static var job: String { "gui/\(getuid())/\(Connect.label)" }

    /// Installs or updates the service. Its key, its settings and the computers it knows are kept.
    @discardableResult
    func install() async -> Bool {
        guard state != .installing else { return false }
        let src = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Lighthouse Connect.app")
        guard FileManager.default.fileExists(atPath: src.path) else {
            actionError = String(localized: "The PharOS Connect service was not found in the app bundle.")
            return false
        }
        state = .installing
        send(.quit)
        let plist = self.plist
        let leaf = CodeSign.ownLeafCertificateHash()
        let error: String? = await Task.detached {
            let fm = FileManager.default
            _ = Shell.runFull("/bin/launchctl", ["bootout", Self.job])
            do {
                for dir in [Connect.supportDir, Connect.plistURL.deletingLastPathComponent(), Connect.stderrURL.deletingLastPathComponent()] {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                let staged = Connect.supportDir.appendingPathComponent("Lighthouse Connect.app.new")
                try? fm.removeItem(at: staged)
                let copy = Shell.runFull("/usr/bin/ditto", [src.path, staged.path])
                guard copy.status == 0 else { return String(localized: "The service could not be copied: \(copy.err)") }
                if let leaf {
                    let req = "identifier \"\(Connect.label)\" and certificate leaf = H\"\(leaf)\""
                    guard Shell.runFull("/usr/bin/codesign", ["--verify", "--strict", "-R=\(req)", staged.path]).status == 0 else {
                        try? fm.removeItem(at: staged)
                        return String(localized: "The service's signature could not be verified.")
                    }
                }
                try? fm.removeItem(at: Connect.bundleURL)
                try fm.moveItem(at: staged, to: Connect.bundleURL)
                try plist.write(to: Connect.plistURL, atomically: true, encoding: .utf8)
            } catch {
                return error.localizedDescription
            }
            var r = Shell.runFull("/bin/launchctl", ["bootstrap", "gui/\(getuid())", Connect.plistURL.path])
            if r.status != 0 {
                usleep(800_000)
                r = Shell.runFull("/bin/launchctl", ["bootstrap", "gui/\(getuid())", Connect.plistURL.path])
            }
            return r.status == 0 ? nil : String(localized: "The service could not be started: \(r.err)")
        }.value
        conn?.close()
        conn = nil
        state = .connecting
        actionError = error
        guard error == nil else { unreachable(); return false }
        for _ in 0..<30 where conn == nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
            connect()
        }
        onEvent?(String(localized: "PharOS Connect service installed"), String(localized: "The service starts on its own when you log in; it also runs while Lighthouse is closed."))
        return true
    }

    /// Removes the service and every trace of it: program, launchd job, key, known computers, logs, permissions.
    func uninstall() async {
        // The others forget this Mac too: its key is gone afterwards.
        for d in status.known where d.online { send(.forget, d.id) }
        send(.quit)
        if soundBuild != nil { await removeSound() }
        state = .installing
        await Task.detached {
            let fm = FileManager.default
            try? await Task.sleep(nanoseconds: 500_000_000)
            _ = Shell.runFull("/bin/launchctl", ["bootout", Self.job])
            let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.fileExists(atPath: Connect.bundleURL.path) { _ = Shell.runFull(lsregister, ["-u", Connect.bundleURL.path]) }
            for u in [Connect.plistURL, Connect.supportDir, Connect.stderrURL] + Connect.traces { try? fm.removeItem(at: u) }
            _ = Shell.runFull("/usr/bin/tccutil", ["reset", "All", Connect.label])
        }.value
        conn?.close()
        conn = nil
        status = ConnectStatus()
        state = .notInstalled
        onEvent?(String(localized: "PharOS Connect service removed"), String(localized: "The program, its settings and the known computers were removed."))
    }
}
