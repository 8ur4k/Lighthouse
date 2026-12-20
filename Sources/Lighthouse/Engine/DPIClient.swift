import Foundation
import Observation
import AppKit

struct DPIAppStat: Identifiable, Equatable, Sendable {
    var id: String { key }
    var key: String
    var name: String
    var connections: Int
    var desynced: Int
    var bytes: Double
}

struct DPIRecentItem: Identifiable, Equatable, Sendable {
    var id: String { "\(time.timeIntervalSince1970)|\(host)|\(appKey)" }
    var time: Date
    var app: String
    var appKey: String
    var host: String
    var method: String
}

/// What the service reports once a second.
struct DPIStatus: Equatable, Sendable {
    var version = 0
    var startedAt: Date?
    var enabled = false
    var active = false
    var safeMode = false
    var safeReason: String?
    var error: String?
    var warnings: [String] = []
    var relayActive = 0
    var total = 0
    var desynced = 0
    var untouched = 0
    var failed = 0
    var bytesUp: Double = 0
    var bytesDown: Double = 0
    var fakeSent = 0
    var fakeErrors = 0
    /// Connections whose first try got no answer and were tried again with another technique, and how many of them opened.
    var retries = 0
    var retryWins = 0
    var learnedHosts = 0
    var dnsRunning = false
    var dnsQueries = 0
    var dnsViaDoH = 0
    var dnsFallbacks = 0
    var dnsFailures = 0
    var dnsAvgMs = 0
    var dnsOK: Bool?
    var dnsError: String?
    var dnsDegraded = false
    var apps: [DPIAppStat] = []
    var recent: [DPIRecentItem] = []
    var verificationOK: Bool?
    var verificationMessage: String?
    var verificationTime: Date?
    var verifying = false

    init() {}

    init(_ j: JSONValue) {
        version = j["version"]?.intValue ?? 0
        startedAt = j["startedAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
        enabled = j["enabled"]?.boolValue ?? false
        active = j["active"]?.boolValue ?? false
        safeMode = j["safeMode"]?.boolValue ?? false
        safeReason = j["safeReason"]?.stringValue
        error = j["error"]?.stringValue
        warnings = j["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let r = j["relay"] ?? [:]
        relayActive = r["active"]?.intValue ?? 0
        total = r["total"]?.intValue ?? 0
        desynced = r["desynced"]?.intValue ?? 0
        untouched = r["untouched"]?.intValue ?? 0
        failed = r["failed"]?.intValue ?? 0
        bytesUp = r["bytesUp"]?.doubleValue ?? 0
        bytesDown = r["bytesDown"]?.doubleValue ?? 0
        fakeSent = r["fakeSent"]?.intValue ?? 0
        fakeErrors = r["fakeErrors"]?.intValue ?? 0
        retries = r["retries"]?.intValue ?? 0
        retryWins = r["retryWins"]?.intValue ?? 0
        learnedHosts = r["learnedHosts"]?.intValue ?? 0
        let d = j["dns"] ?? [:]
        dnsRunning = d["running"]?.boolValue ?? false
        dnsQueries = d["queries"]?.intValue ?? 0
        dnsViaDoH = d["viaDoH"]?.intValue ?? 0
        dnsFallbacks = d["fallbacks"]?.intValue ?? 0
        dnsFailures = d["failures"]?.intValue ?? 0
        dnsAvgMs = d["avgMs"]?.intValue ?? 0
        dnsOK = d["ok"]?.boolValue
        dnsError = d["lastError"]?.stringValue
        dnsDegraded = d["degraded"]?.boolValue ?? false
        apps = (j["apps"]?.arrayValue ?? []).compactMap { a in
            guard let key = a["key"]?.stringValue else { return nil }
            return DPIAppStat(key: key, name: a["name"]?.stringValue ?? key, connections: a["connections"]?.intValue ?? 0,
                              desynced: a["desynced"]?.intValue ?? 0, bytes: a["bytes"]?.doubleValue ?? 0)
        }
        recent = (j["recent"]?.arrayValue ?? []).compactMap { e in
            guard let host = e["host"]?.stringValue else { return nil }
            return DPIRecentItem(time: Date(timeIntervalSince1970: e["t"]?.doubleValue ?? 0), app: e["app"]?.stringValue ?? "",
                                 appKey: e["appKey"]?.stringValue ?? "", host: host, method: e["method"]?.stringValue ?? "")
        }
        if let v = j["verification"], !v.isNull {
            verificationOK = v["ok"]?.boolValue
            verificationMessage = v["message"]?.stringValue
            verificationTime = v["time"]?.doubleValue.map { Date(timeIntervalSince1970: $0) }
        }
        verifying = j["verifying"]?.boolValue ?? false
    }
}

struct DPISiteTest: Equatable, Sendable {
    var host: String
    var ok: Bool
    var message: String
    var time: Date
}

/// Connection to the DPI bypass service (root launchd daemon `io.lighthouse.dpi`). The service works on its own: this
/// only shows its state, changes its settings, and installs, disables or removes it (administrator prompt).
@MainActor
@Observable
final class DPIClient {
    enum ServiceState: Equatable {
        case notInstalled, disabled, installing, connecting, running, outdated, failed(String)
        var title: String {
            switch self {
            case .notInstalled: return String(localized: "Not installed")
            case .disabled: return String(localized: "Disabled")
            case .installing: return String(localized: "Installing…")
            case .connecting: return String(localized: "Connecting…")
            case .running: return String(localized: "Running")
            case .outdated: return String(localized: "Update needed")
            case .failed(let m): return m
            }
        }
    }

    var state: ServiceState = .connecting
    var status = DPIStatus()
    var config = DPIConfig()
    var configLoaded = false
    /// The installed service is an older build than the one inside this app (works, but "Update" is offered).
    var updateAvailable = false
    /// Build of the installed service. Before build 2 there were no site lists: the strong techniques went to every site.
    var installedBuild = 0
    var hasSiteLists: Bool { installedBuild >= 2 }
    var busy = false
    var actionError: String?
    var siteTest: DPISiteTest?
    var testingSite = false

    var isRunning: Bool { state == .running }
    /// The bypass is on and its rules are loaded.
    var isActive: Bool { isRunning && status.active }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: DPI.plistPath) || FileManager.default.fileExists(atPath: DPI.installPath) }
    var isDisabled: Bool { FileManager.default.fileExists(atPath: DPI.disabledMarker) }

    @ObservationIgnored private var conn: LineConnection?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var waiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var unreachableSince: Date?
    @ObservationIgnored private var pendingConfig: DPIConfig?
    @ObservationIgnored private var configTask: Task<Void, Never>?
    @ObservationIgnored var onEvent: ((String, String) -> Void)?

    struct DPIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    var bundledServicePath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LighthouseDPI").path }

    // MARK: Connection

    func start() {
        guard retryTimer == nil else { return }
        connect()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.conn == nil || self.conn?.isClosed == true { self.connect() }
            }
        }
    }

    /// The DPI Bypass module was removed: stop watching the service (it is uninstalled separately).
    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        conn?.close()
        conn = nil
        state = .notInstalled
    }

    func connect() {
        guard conn == nil || conn?.isClosed == true else { return }
        guard let fd = UnixSocket.connect(path: DPI.socketPath) else {
            unreachable()
            return
        }
        unreachableSince = nil
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "wt.dpi-client"))
        c.onLine = { [weak self] data in
            guard let msg = JSONValue.parse(data) else { return }
            DispatchQueue.main.async { self?.handle(msg) }
        }
        c.onClose = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.conn = nil
                for (_, w) in self.waiters { w.resume(throwing: DPIError(message: String(localized: "Service connection closed"))) }
                self.waiters.removeAll()
                if self.state == .running || self.state == .outdated { self.state = .connecting }
            }
        }
        conn = c
        c.start()
        if state != .installing { state = .connecting }
        Task {
            do {
                let hello = try await request(DPICmd.hello, timeout: 6)
                let version = hello["version"]?.intValue ?? 0
                let build = hello["build"]?.intValue ?? 0
                updateAvailable = build < DPI.serviceBuild
                installedBuild = build
                state = version < DPI.version ? .outdated : .running
                if let cfg = try? await request(DPICmd.getConfig, timeout: 6).decode(DPIConfig.self) {
                    if pendingConfig == nil { config = cfg }
                    configLoaded = true
                }
                _ = try? await request(DPICmd.subscribe, timeout: 6)
            } catch {
                state = .failed(String(localized: "The service is not responding"))
            }
        }
    }

    /// The socket cannot be opened: tell "not installed", "switched off" and "starting / broken" apart.
    private func unreachable() {
        guard state != .installing else { return }
        let next: ServiceState
        if !isInstalled {
            next = .notInstalled
            unreachableSince = nil
        } else if isDisabled {
            next = .disabled
            unreachableSince = nil
        } else {
            let since = unreachableSince ?? Date()
            unreachableSince = since
            next = Date().timeIntervalSince(since) < 12 ? .connecting : .failed(String(localized: "The service can't be reached"))
        }
        if state != next { state = next }
        if next == .notInstalled || next == .disabled, status != DPIStatus() { status = DPIStatus() }
    }

    private func handle(_ msg: JSONValue) {
        if let id = msg["id"]?.intValue, let w = waiters.removeValue(forKey: id) {
            if msg["ok"]?.boolValue == true {
                w.resume(returning: msg["result"] ?? .null)
            } else {
                w.resume(throwing: DPIError(message: msg["error"]?.stringValue ?? String(localized: "Unknown error")))
            }
            return
        }
        guard msg["event"]?.stringValue == DPIEvent.status, let data = msg["data"] else { return }
        // With the other monitors' results on the next beat: one window update a second, not two.
        UIBeat.shared.post { [weak self] in self?.apply(status: data) }
    }

    private func apply(status data: JSONValue) {
        let s = DPIStatus(data)
        if s != status {
            if status.version != 0 && s.active != status.active {
                onEvent?(s.active ? String(localized: "DPI Bypass turned on") : String(localized: "DPI Bypass turned off"),
                         s.active ? String(localized: "Web connections are sent with DPI bypass techniques.") : (s.safeReason ?? s.error ?? String(localized: "Connections go directly.")))
            }
            status = s
        }
    }

    func request(_ cmd: String, _ args: JSONValue = [:], timeout: Double = 15) async throws -> JSONValue {
        guard let conn, !conn.isClosed else { throw DPIError(message: String(localized: "The DPI Bypass service is not connected")) }
        let id = nextID
        nextID += 1
        let msg: JSONValue = ["id": .num(id), "cmd": .string(cmd), "args": args]
        return try await withCheckedThrowingContinuation { cont in
            waiters[id] = cont
            conn.send(json: msg)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let w = self?.waiters.removeValue(forKey: id) { w.resume(throwing: DPIError(message: String(localized: "Timed out"))) }
            }
        }
    }

    // MARK: Settings

    /// Applies a change at once in the UI and sends it to the service (the last of quick successive changes wins).
    func update(_ change: (inout DPIConfig) -> Void) {
        var c = config
        change(&c)
        c = c.sanitized()
        guard c != config else { return }
        config = c
        send(c)
    }

    /// Sends the settings to the service (the last of quick successive changes wins).
    private func send(_ c: DPIConfig) {
        pendingConfig = c
        guard configTask == nil else { return }
        configTask = Task { [weak self] in
            while let self, let next = self.pendingConfig {
                self.pendingConfig = nil
                do {
                    let r = try await self.request(DPICmd.setConfig, ["config": .from(next)])
                    self.apply(status: r)
                    self.actionError = nil
                } catch {
                    self.actionError = String(localized: "The setting could not be applied: \(error.localizedDescription)")
                    if let cfg = try? await self.request(DPICmd.getConfig, timeout: 5).decode(DPIConfig.self), self.pendingConfig == nil {
                        self.config = cfg
                    }
                }
            }
            self?.configTask = nil
        }
    }

    func setEnabled(_ on: Bool) {
        // In safe mode the setting itself is still "on": sending it again is what ends the safe mode.
        if on && config.enabled && status.safeMode {
            send(config)
            return
        }
        update { $0.enabled = on }
    }

    func verify() async {
        do {
            _ = try await request(DPICmd.verify, timeout: 45)
        } catch {
            actionError = String(localized: "The check could not run: \(error.localizedDescription)")
        }
    }

    func flushDNS() async {
        _ = try? await request(DPICmd.flushDNS, timeout: 20)
    }

    // MARK: Site test (from this app: a user process, so it goes through the bypass like any other app)

    func testSite(_ raw: String) async {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where host.hasPrefix(p) { host = String(host.dropFirst(p.count)) }
        host = String(host.split(separator: "/").first ?? "")
        guard DPIConfig.isPlainHostname(host), let url = URL(string: "https://\(host)/") else {
            siteTest = DPISiteTest(host: raw, ok: false, message: String(localized: "Enter a valid site address (e.g. discord.com)."), time: Date())
            return
        }
        testingSite = true
        defer { testingSite = false }
        let cfg = URLSessionConfiguration.ephemeral
        // Long enough for the relay to try other techniques on a site that does not answer the first one.
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 30
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let t0 = Date()
        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            siteTest = DPISiteTest(host: host, ok: true, message: String(localized: "Opened — response \(String(code)), \(String(ms)) ms"), time: Date())
        } catch {
            var message = Self.describe(error)
            if isActive && !config.listsStrong(host) {
                message += String(localized: " If it doesn't open, add the site to the “Sites added by hand” list and try again in 1–2 minutes.")
            }
            siteTest = DPISiteTest(host: host, ok: false, message: message, time: Date())
        }
    }

    static func describe(_ error: Error) -> String {
        let e = error as NSError
        switch e.code {
        case NSURLErrorTimedOut: return String(localized: "Timed out: the site did not answer (it may be blocked).")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return String(localized: "The address could not be resolved: possibly a DNS block (turn on Secure DNS).")
        case NSURLErrorNetworkConnectionLost: return String(localized: "The connection dropped: possibly a DPI block (try a stronger method).")
        case NSURLErrorCannotConnectToHost: return String(localized: "Could not reach the server: its IP address may be blocked (DPI Bypass can't get past that).")
        case NSURLErrorNotConnectedToInternet: return String(localized: "No internet connection.")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid:
            return String(localized: "A secure connection could not be made: something may be in the middle (DPI block).")
        default: return String(localized: "Could not open: \(e.localizedDescription)")
        }
    }

    // MARK: Install / update / enable

    /// Installs (or updates, or enables again) the service. Settings in its own folder are kept.
    static let installPrompt = String(localized: "Lighthouse wants to install the DPI Bypass service. The service also runs while Lighthouse is closed and starts on its own when the Mac starts.")
    private var installPrevious: ServiceState = .connecting

    @discardableResult
    func install() async -> Bool {
        guard let script = await prepareInstall() else { return false }
        let ok = await runPrivileged(script: script, prompt: Self.installPrompt)
        return await finishInstall(ok: ok)
    }

    /// Checks the bundled service and returns the root install script (nil = cannot; `actionError` says why).
    func prepareInstall() async -> String? {
        guard !busy else { return nil }
        guard FileManager.default.fileExists(atPath: bundledServicePath) else {
            actionError = String(localized: "The DPI Bypass service was not found in the app bundle.")
            return nil
        }
        let path = bundledServicePath
        let probe = await Task.detached { Shell.runFull(path, ["--version"], timeout: 5) }.value
        guard (Int(probe.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) >= DPI.version else {
            actionError = String(localized: "The DPI Bypass service in this version can't be used.")
            return nil
        }
        // Root checks its own copy against our certificate, so a binary swapped in the (user-writable) app bundle in the
        // meantime never runs as root.
        guard let leaf = CodeSign.ownLeafCertificateHash() else {
            actionError = String(localized: "Lighthouse's signature could not be read; the service can't be installed.")
            return nil
        }
        let requirement = "identifier \"\(DPI.label)\" and certificate leaf = H\"\(leaf)\""
        installPrevious = state
        state = .installing
        busy = true
        let uid = getuid()
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(DPI.label)</string>
          <key>ProgramArguments</key><array><string>\(DPI.installPath)</string><string>--uid</string><string>\(uid)</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
          <key>ThrottleInterval</key><integer>3</integer>
          <key>ProcessType</key><string>Interactive</string>
          <key>SoftResourceLimits</key><dict><key>NumberOfFiles</key><integer>65536</integer></dict>
          <key>HardResourceLimits</key><dict><key>NumberOfFiles</key><integer>65536</integer></dict>
          <key>StandardErrorPath</key><string>\(DPI.stderrPath)</string>
        </dict></plist>
        """
        let script = """
        #!/bin/sh
        set -e
        mkdir -p /Library/PrivilegedHelperTools /Library/Logs/Lighthouse
        \(LegacyCleanup.rootScript)
        launchctl bootout system/\(DPI.label) 2>/dev/null || true
        cp -f '\(path)' '\(DPI.installPath).new'
        chown root:wheel '\(DPI.installPath).new'
        chmod 755 '\(DPI.installPath).new'
        if ! /usr/bin/codesign --verify --strict -R='\(requirement)' '\(DPI.installPath).new'; then
          rm -f '\(DPI.installPath).new'
          echo "Lighthouse: the DPI service signature could not be verified" >&2
          exit 3
        fi
        mv -f '\(DPI.installPath).new' '\(DPI.installPath)'
        cat > '\(DPI.plistPath)' <<'WTPLIST'
        \(plist)
        WTPLIST
        chown root:wheel '\(DPI.plistPath)'
        chmod 644 '\(DPI.plistPath)'
        rm -f '\(DPI.disabledMarker)'
        launchctl enable system/\(DPI.label) 2>/dev/null || true
        launchctl bootstrap system '\(DPI.plistPath)' || { sleep 1; launchctl bootstrap system '\(DPI.plistPath)'; }
        """
        return script
    }

    /// Applies the outcome of the install script (also when it ran as part of a joint update).
    func finishInstall(ok: Bool) async -> Bool {
        let previous = installPrevious
        defer { busy = false }
        if ok {
            conn?.close()
            conn = nil
            state = .connecting
            actionError = nil
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                connect()
                if conn != nil { break }
            }
            onEvent?(String(localized: "DPI Bypass service installed"), String(localized: "The service runs with administrator rights and will start on its own at startup."))
        } else {
            state = previous == .installing ? .notInstalled : previous
            unreachable()
            actionError = String(localized: "Installation not completed (cancelled, or administrator permission was not given).")
        }
        return ok
    }

    /// Stops the service and keeps it from starting at boot; files and settings stay ("Enable" brings it back).
    @discardableResult
    func disableService() async -> Bool {
        busy = true
        defer { busy = false }
        if isRunning || state == .outdated {
            do {
                _ = try await request(DPICmd.disableService, timeout: 10)
                for _ in 0..<15 where !isDisabled { try? await Task.sleep(nanoseconds: 200_000_000) }
                conn?.close()
                conn = nil
                state = .disabled
                status = DPIStatus()
                onEvent?(String(localized: "DPI Bypass service disabled"), String(localized: "The service is stopped and won't start when the Mac starts either."))
                return true
            } catch {
                // Fall through to the administrator route.
            }
        }
        let script = """
        #!/bin/sh
        mkdir -p '\(DPI.stateDir)'
        touch '\(DPI.disabledMarker)'
        launchctl disable system/\(DPI.label) 2>/dev/null || true
        launchctl bootout system/\(DPI.label) 2>/dev/null || true
        /sbin/pfctl -a '\(DPI.pfAnchor)' -F all 2>/dev/null || true
        """
        let ok = await runPrivileged(script: script, prompt: String(localized: "Lighthouse wants to disable the DPI Bypass service."))
        if ok {
            conn?.close()
            conn = nil
            state = .disabled
            status = DPIStatus()
        } else {
            actionError = String(localized: "The service could not be disabled.")
        }
        return ok
    }

    /// Removes the service completely (program, launchd job, settings, logs, firewall rules).
    @discardableResult
    func uninstall() async -> Bool {
        busy = true
        defer { busy = false }
        if isRunning || state == .outdated {
            if (try? await request(DPICmd.uninstall, timeout: 10)) != nil {
                for _ in 0..<25 where isInstalled { try? await Task.sleep(nanoseconds: 200_000_000) }
                if !isInstalled {
                    finishUninstall()
                    return true
                }
            }
        }
        let token = DPI.stateDir + "/pf.token"
        let script = """
        #!/bin/sh
        launchctl bootout system/\(DPI.label) 2>/dev/null || true
        /sbin/pfctl -a '\(DPI.pfAnchor)' -F all 2>/dev/null || true
        if [ -f '\(token)' ]; then /sbin/pfctl -X "$(cat '\(token)')" 2>/dev/null || true; fi
        launchctl enable system/\(DPI.label) 2>/dev/null || true
        rm -f '\(DPI.plistPath)' '\(DPI.installPath)' '\(DPI.logPath)' '\(DPI.logPath).1' '\(DPI.stderrPath)'
        rm -rf '\(DPI.stateDir)' '\(DPI.socketDir)'
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        """
        let ok = await runPrivileged(script: script, prompt: String(localized: "Lighthouse wants to remove the DPI Bypass service from the system."))
        if ok { finishUninstall() } else { actionError = String(localized: "The service could not be removed.") }
        return ok
    }

    private func finishUninstall() {
        conn?.close()
        conn = nil
        state = .notInstalled
        status = DPIStatus()
        config = DPIConfig()
        configLoaded = false
        updateAvailable = false
        onEvent?(String(localized: "DPI Bypass service removed"), String(localized: "The program, settings and firewall rules were deleted from the system."))
    }

    /// Same route as the helper: the script travels base64-encoded in osascript's arguments, never through a file.
    private func runPrivileged(script: String, prompt: String) async -> Bool {
        let encoded = Data(script.utf8).base64EncodedString()
        let safePrompt = prompt.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'")
        let apple = "do shell script \"/bin/echo \(encoded) | /usr/bin/base64 -D | /bin/sh\" with administrator privileges with prompt \"\(safePrompt)\""
        let result = await Task.detached { Shell.runFull("/usr/bin/osascript", ["-e", apple], timeout: 300) }.value
        return result.status == 0
    }
}
