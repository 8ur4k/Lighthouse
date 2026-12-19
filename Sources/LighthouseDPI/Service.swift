import Foundation
import Darwin
import LighthouseKit

/// Kept across runs of the service.
struct ServiceState: Codable {
    /// Boot time of the last run: a different value means the Mac was restarted ("start at boot" applies).
    var lastBoot = 0
    /// Recent starts that followed an unclean exit (crash-loop protection).
    var starts: [Double] = []
    var cleanExit = true
}

/// The DPI bypass service (root launchd daemon `io.watchtower.dpi`): keeps the pf rules in step with the configuration,
/// runs the relay and the DNS forwarder, and answers the Lighthouse app on its control socket.
final class DPIService: @unchecked Sendable {
    enum StartResult { case run, exitQuietly }

    let allowedUID: uid_t
    let leafHash: String?
    private let q = DispatchQueue(label: "wt.dpi.service", qos: .userInitiated)
    private let statusQueue = DispatchQueue(label: "wt.dpi.status", qos: .utility)

    // Touched on `q` only.
    private var config = DPIConfig()
    private var state = ServiceState()
    private let pf = PFManager()
    private var nat: NATLookup?
    private let resolver = AppResolver()
    private var relay: RelayEngine?
    private var dns: DNSForwarder?
    private var server: UnixSocketServer?
    private var active = false
    private var safeMode = false
    private var safeReason: String?
    private var lastError: String?
    private var verification: (ok: Bool?, message: String, time: Date)?
    private var verifying = false
    /// The last check failed inside the redirect and is being repeated once before the safe mode.
    private var verifyRetried = false
    private var verifyWaiters: [(JSONValue) -> Void] = []
    private var stopping = false
    private var timers: [DispatchSourceTimer] = []
    private let startedAt = Date()

    // Touched on `statusQueue` only.
    private var lastStatusText = ""
    private var lastStatusTime = Date.distantPast

    private let clientLock = NSLock()
    private var clients: [ObjectIdentifier: Client] = [:]

    final class Client {
        let conn: LineConnection
        var subscribed = false
        init(conn: LineConnection) { self.conn = conn }
    }

    private var configFile: String { DPI.stateDir + "/config.json" }
    private var stateFile: String { DPI.stateDir + "/state.json" }
    /// Sites found blocked automatically by builds 2–4 (no longer kept: they also caught ordinary servers).
    private var oldLearnedFile: String { DPI.stateDir + "/learned.json" }

    init(allowedUID: uid_t) {
        self.allowedUID = allowedUID
        leafHash = CodeSign.ownLeafCertificateHash()
    }

    // MARK: Lifecycle

    func start() -> StartResult {
        ensureDir(DPI.stateDir, mode: 0o755)
        ensureDir(DPI.socketDir, mode: 0o755)
        if FileManager.default.fileExists(atPath: DPI.disabledMarker) {
            // Switched off with "Disable": nothing to do until the app enables the service again.
            Log.write("service is disabled (marker present); exiting")
            pf.flush()
            pf.releaseStale()
            return .exitQuietly
        }
        return q.sync { startOnQueue() }
    }

    private func startOnQueue() -> StartResult {
        loadConfig()
        loadState()
        let boot = bootTime()
        if state.lastBoot != 0 && state.lastBoot != boot {
            // A fresh boot: the bypass switches itself on (or stays off) as "start at boot" says.
            if config.enabled != config.startAtBoot {
                config.enabled = config.startAtBoot
                saveConfig()
            }
            state.starts = []
            Log.write("fresh boot: bypass \(config.enabled ? "on" : "off") (start at boot: \(config.startAtBoot))")
        }
        state.lastBoot = boot
        if state.cleanExit { state.starts = [] }
        let now = Date().timeIntervalSince1970
        state.starts = state.starts.filter { now - $0 < 120 } + [now]
        state.cleanExit = false
        if state.starts.count >= 5 {
            safeMode = true
            safeReason = "The service restarted several times in a short while. DPI Bypass was started in safe mode (off) so your internet isn't affected."
            Log.write("crash loop (\(state.starts.count) starts in 2 minutes): safe mode, rules not loaded")
        }
        saveState()

        pf.releaseStale()
        nat = NATLookup()
        if nat == nil { Log.write("cannot open /dev/pf (\(errnoMessage())): destinations come from the socket table") }

        let r = RelayEngine(mode: .transparent, nat: nat, resolver: resolver)
        r.policy = RelayPolicy(config)
        if FileManager.default.fileExists(atPath: oldLearnedFile) {
            try? FileManager.default.removeItem(atPath: oldLearnedFile)
            Log.write("automatically found blocked sites forgotten (sites are now listed by hand only)")
        }
        if r.start(preferred: DPI.defaultProxyPort) != nil {
            relay = r
        } else {
            lastError = "The local relay could not be opened (port \(DPI.defaultProxyPort) and the following ones are busy)."
            Log.write("relay could not listen near port \(DPI.defaultProxyPort)")
        }
        let d = DNSForwarder(nat: nat)
        d.provider = config.dnsProvider
        if d.start(preferred: DPI.defaultDNSPort) != nil {
            dns = d
        } else {
            Log.write("DNS forwarder could not listen near port \(DPI.defaultDNSPort); DNS stays untouched")
        }
        startControlServer()
        reconcile(old: nil)
        if !active { pf.flush() }      // rules left behind by a crashed run

        let wd = DispatchSource.makeTimerSource(queue: q)
        wd.schedule(deadline: .now() + 15, repeating: 15)
        wd.setEventHandler { [weak self] in self?.watchdogTick() }
        wd.resume()
        let bs = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "wt.dpi.blocksync", qos: .utility))
        bs.schedule(deadline: .now() + 2, repeating: 2)
        bs.setEventHandler { [weak self] in self?.syncBlockedApps() }
        bs.resume()
        let st = DispatchSource.makeTimerSource(queue: statusQueue)
        st.schedule(deadline: .now() + 1, repeating: 1)
        st.setEventHandler { [weak self] in self?.pushStatus(force: false) }
        st.resume()
        timers = [wd, st, bs]
        Log.write("Lighthouse DPI v\(DPI.version) started — pid \(getpid()), uid \(allowedUID), relay \(relay?.port ?? 0), dns \(dns?.port ?? 0), enabled \(config.enabled), active \(active), signed \(leafHash != nil)")
        return .run
    }

    /// SIGTERM (shutdown, bootout): the rules go first, so no connection is sent to a relay that is about to stop.
    func shutdown() {
        q.sync {
            stopping = true
            if active || !pf.loadedText.isEmpty { pf.flush() }
            pf.release()
            active = false
            state.cleanExit = true
            saveState()
        }
        server?.stop()
        Log.write("service stopped")
        Log.flush()
    }

    // MARK: Persistence

    private func loadConfig() {
        if let d = FileManager.default.contents(atPath: configFile), let c = try? JSONDecoder().decode(DPIConfig.self, from: d) {
            config = c.migrated().sanitized()
            if c.revision < DPIConfig.currentRevision {
                Log.write("settings brought from revision \(c.revision) to \(DPIConfig.currentRevision) (TLS record split \(config.tlsRecordSplit))")
                saveConfig()
            }
        } else {
            config = DPIConfig()
            saveConfig()
        }
    }

    private func saveConfig() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? enc.encode(config) else { return }
        try? d.write(to: URL(fileURLWithPath: configFile), options: .atomic)
        chmod(configFile, 0o644)
    }

    private func loadState() {
        if let d = FileManager.default.contents(atPath: stateFile), let s = try? JSONDecoder().decode(ServiceState.self, from: d) {
            state = s
        }
    }

    private func saveState() {
        guard let d = try? JSONEncoder().encode(state) else { return }
        try? d.write(to: URL(fileURLWithPath: stateFile), options: .atomic)
    }

    // MARK: Rules

    /// Brings pf in line with the configuration.
    private func reconcile(old: DPIConfig?) {
        dispatchPrecondition(condition: .onQueue(q))
        relay?.policy = RelayPolicy(config)
        dns?.provider = config.dnsProvider
        guard config.enabled, !safeMode, !stopping, let relay else {
            setInactive()
            return
        }
        guard pf.ensureEnabled() else {
            lastError = pf.lastError
            setInactive()
            return
        }
        let text = PFManager.render(proxyPort: relay.port, dnsPort: config.secureDNS ? dns?.port : nil,
                                    blockQUIC: config.blockQUIC && config.scope == .all)
        if text != pf.loadedText {
            guard pf.load(text) else {
                lastError = pf.lastError
                setInactive()
                return
            }
            Log.write("rules loaded: relay \(relay.port), dns \(config.secureDNS ? String(dns?.port ?? 0) : "off"), QUIC blocked \(config.blockQUIC && config.scope == .all)")
        }
        lastError = nil
        let wasActive = active
        active = true
        if !wasActive || old?.secureDNS != config.secureDNS || old?.dnsProvider != config.dnsProvider {
            // Answers cached before (possibly forged ones) must not outlive the switch.
            DispatchQueue.global(qos: .utility).async { flushSystemDNSCache() }
        }
        if !wasActive {
            Log.write("bypass on")
            verifyRetried = false
            q.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startVerification(nil) }
        } else if let old, Self.methods(old) != Self.methods(config) {
            // A new technique may not suit this network: check it at once.
            q.asyncAfter(deadline: .now() + 1) { [weak self] in self?.startVerification(nil) }
        }
    }

    private static func methods(_ c: DPIConfig) -> [String] {
        [String(c.splitTLS), String(c.tlsRecordSplit), String(c.disorder), String(c.fakeClientHello), c.fakeHost,
         String(c.fakeTTL), String(c.fakeBadSeq), c.scope.rawValue]
    }

    private func setInactive() {
        if active || !pf.loadedText.isEmpty { pf.flush() }
        pf.release()
        if active { Log.write("bypass off") }
        active = false
    }

    private func watchdogTick() {
        resolver.setUserUID(consoleUID())
        if server == nil { startControlServer() }
        guard active, !stopping else { return }
        if !PFManager.isEnabled() {
            Log.write("pf was switched off by another program; enabling it again")
            _ = pf.ensureEnabled()
        }
        if PFManager.anchorRuleCount() == 0 {
            Log.write("rules were removed by another program; loading them again")
            pf.rescanMainRuleset()
            if !pf.reloadCurrent() { lastError = pf.lastError }
        }
    }

    // MARK: Lighthouse's per-app block rules

    private var blockedPorts: Set<UInt16> = []

    /// Lighthouse's helper blocks an app with pf rules on its sockets' local ports (anchor com.apple/250.Watchtower).
    /// pf meets only the first packet of a relayed connection, so connections that were already relayed when the block
    /// came would carry on: the relay resets them itself. (Runs on its own queue; `blockedPorts` is used only there.)
    private func syncBlockedApps() {
        guard let relay, q.sync(execute: { active }) else {
            blockedPorts = []
            return
        }
        let r = run("/sbin/pfctl", ["-a", WT.pfAnchor, "-s", "rules"], timeout: 5)
        guard r.status == 0 else { return }
        let ports = Self.blockedPorts(fromRules: r.out)
        let added = ports.subtracting(blockedPorts)
        blockedPorts = ports
        relay.closeConnections(fromPorts: added)
    }

    /// Local ports of `block ... out ... proto tcp from any port = N` rules (pfctl lists every port of a set on its own).
    static func blockedPorts(fromRules text: String) -> Set<UInt16> {
        var out = Set<UInt16>()
        for line in text.split(separator: "\n") where line.hasPrefix("block") && line.contains(" out ") && line.contains("proto tcp") {
            guard let r = line.range(of: "from any port = ") else { continue }
            let rest = line[r.upperBound...]
            if let n = UInt16(rest.prefix { $0.isNumber }) { out.insert(n) }
        }
        return out
    }

    // MARK: Self-check

    private static func executablePath() -> String {
        ProcKit.path(of: getpid()) ?? CommandLine.arguments[0]
    }

    private func startVerification(_ completion: ((JSONValue) -> Void)?) {
        dispatchPrecondition(condition: .onQueue(q))
        if let completion { verifyWaiters.append(completion) }
        guard !verifying else { return }
        guard active, let relay else {
            verification = (nil, safeMode ? (safeReason ?? "Safe mode.") : "DPI Bypass is off; nothing to verify.", Date())
            finishVerification()
            return
        }
        verifying = true
        let exe = Self.executablePath()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let r = run(exe, ["--probe"], timeout: 25)
            let finish: (String?) -> Void = { outcome in
                // Called on the relay's thread: the direct check (blocking connects) runs elsewhere.
                DispatchQueue.global(qos: .utility).async {
                    let o = outcome ?? ""
                    let failedInside = r.status != 0 && r.status != 4 && !o.contains("+up") && !o.hasPrefix("nodst")
                    let direct: Bool? = failedInside ? Probe.directReachable() : nil
                    self?.q.async { self?.evaluateProbe(status: r.status, output: r.out, outcome: outcome, direct: direct) }
                }
            }
            if let port = Probe.localPort(in: r.out) { relay.outcome(peerPort: port, completion: finish) } else { finish(nil) }
        }
    }

    /// - Parameter direct: for a probe that failed before reaching a server through the relay, whether the service
    ///   itself reaches the same servers directly.
    private func evaluateProbe(status: Int32, output: String, outcome: String?, direct: Bool?) {
        verifying = false
        let o = outcome ?? ""
        let routed = o.hasPrefix("nat") || o.hasPrefix("fallback")
        var again = false
        if status == 0 && routed {
            verifyRetried = false
            verification = (true, o.hasPrefix("fallback")
                ? "Verified: traffic goes through DPI Bypass (destinations are found from the process table)."
                : "Verified: traffic goes through DPI Bypass.", Date())
        } else if status == 0 {
            verification = (false, "Redirection isn't working: the test connection went out without passing DPI Bypass. The rules were reloaded.", Date())
            pf.rescanMainRuleset()
            pf.reloadCurrent()
        } else if o.hasPrefix("nodst") {
            safeMode = true
            safeReason = "The real destination of redirected connections could not be found. DPI Bypass was stopped so your internet doesn't break."
            reconcile(old: config)
            verification = (false, safeReason ?? "", Date())
        } else if direct == true {
            // The test connection died on its way through the redirect while a direct one works: web traffic is
            // probably broken for every app. Reload the rules and check once more, then stand down.
            if verifyRetried {
                verifyRetried = false
                safeMode = true
                safeReason = o.isEmpty
                    ? "Redirected connections don't reach DPI Bypass. DPI Bypass was stopped so your internet doesn't break."
                    : "DPI Bypass can't connect to servers. DPI Bypass was stopped so your internet doesn't break."
                reconcile(old: config)
                verification = (false, safeReason ?? "", Date())
            } else {
                verifyRetried = true
                pf.rescanMainRuleset()
                pf.reloadCurrent()
                verification = (nil, "The test connection could not pass through DPI Bypass; the rules were renewed, testing again…", Date())
                again = true
            }
        } else if o.contains("+up") {
            verification = (false, "The test connection was made but the server didn't answer. The chosen method may break connections on this network; try the “Standard” level.", Date())
        } else if status == 4 {
            verification = (nil, "Verification could not be started.", Date())
        } else {
            verification = (nil, "The internet could not be reached; verification could not run.", Date())
        }
        Log.write("self-check: \(verification?.message ?? "") [probe \(status), \(o.isEmpty ? "not seen" : o)\(direct.map { $0 ? ", direct ok" : ", direct failed" } ?? "")]")
        finishVerification()
        if again { q.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startVerification(nil) } }
    }

    private func verificationJSON() -> JSONValue {
        guard let v = verification else { return .null }
        return ["ok": v.ok.map { .bool($0) } ?? .null, "message": .string(v.message), "time": .num(v.time.timeIntervalSince1970)]
    }

    private func finishVerification() {
        let json = verificationJSON()
        let waiters = verifyWaiters
        verifyWaiters = []
        for w in waiters { w(json) }
        statusQueue.async { self.pushStatus(force: true) }
    }

    // MARK: Status

    private func statusJSON() -> JSONValue {
        dispatchPrecondition(condition: .onQueue(q))
        let r = relay?.snapshot() ?? RelaySnapshot()
        let d = dns?.snapshot() ?? DNSSnapshot()
        let apps: [JSONValue] = r.apps.sorted { $0.connections > $1.connections }.prefix(60).map { a in
            ["key": .string(a.key), "name": .string(a.name), "connections": .num(a.connections), "desynced": .num(a.desynced),
             "bytes": .num(Double(a.bytes)), "lastSeen": .num(a.lastSeen.timeIntervalSince1970)]
        }
        let recent: [JSONValue] = r.recent.suffix(40).reversed().map { e in
            ["t": .num(e.time.timeIntervalSince1970), "app": .string(e.app), "appKey": .string(e.appKey), "host": .string(e.host),
             "method": .string(e.method)]
        }
        var warnings: [JSONValue] = []
        if active && nat == nil { warnings.append("The pf destination lookup can't be used; connection destinations are found from the process table.") }
        if active && config.secureDNS && d.degraded {
            warnings.append(.string("The secure DNS server can't be reached (\(d.lastError ?? "unknown error")); lookups temporarily go to normal DNS."))
        }
        if active && config.secureDNS && dns == nil { warnings.append("The DNS forwarder could not be started; Secure DNS isn't working.") }
        if active && config.fakeClientHello && r.fakeErrors > 0 && r.fakeSent == 0 {
            warnings.append(.string("A fake ClientHello can't be sent: \(r.lastFakeError ?? "unknown error")."))
        }
        return [
            "version": .num(DPI.version), "pid": .num(getpid()), "startedAt": .num(startedAt.timeIntervalSince1970),
            "enabled": .bool(config.enabled), "active": .bool(active), "safeMode": .bool(safeMode), "safeReason": .str(safeReason),
            "error": .str(lastError), "warnings": .array(warnings), "proxyPort": .num(relay?.port ?? 0), "dnsPort": .num(dns?.port ?? 0),
            "relay": [
                "active": .num(r.active), "total": .num(r.total), "desynced": .num(r.desynced), "untouched": .num(r.untouched),
                "failed": .num(r.failed), "natFailures": .num(r.natFailures), "natFallbacks": .num(r.natFallbacks),
                "bytesUp": .num(Double(r.bytesUp)), "bytesDown": .num(Double(r.bytesDown)), "fakeSent": .num(r.fakeSent),
                "fakeErrors": .num(r.fakeErrors), "lastFakeError": .str(r.lastFakeError),
                "fakeAuto": .num(r.fakeAuto), "fakeNear": .num(r.fakeNear),
                "retries": .num(r.retries), "retryWins": .num(r.retryWins), "learnedHosts": .num(r.learnedHosts),
            ],
            "dns": [
                "running": .bool(dns != nil), "queries": .num(d.queries), "viaDoH": .num(d.viaDoH), "viaOriginal": .num(d.viaOriginal),
                "fallbacks": .num(d.fallbacks), "failures": .num(d.failures), "avgMs": .num(d.avgMs.rounded()),
                "ok": d.dohOK.map { .bool($0) } ?? .null, "lastError": .str(d.lastError), "degraded": .bool(d.degraded),
            ],
            "apps": .array(apps), "recent": .array(recent),
            "verification": verificationJSON(), "verifying": .bool(verifying),
        ]
    }

    private func pushStatus(force: Bool) {
        clientLock.lock()
        let subs = clients.values.filter { $0.subscribed }
        clientLock.unlock()
        guard !subs.isEmpty else { return }
        let s = q.sync { statusJSON() }
        let text = s.compactString(sorted: true)
        let now = Date()
        guard force || text != lastStatusText || now.timeIntervalSince(lastStatusTime) > 10 else { return }
        lastStatusText = text
        lastStatusTime = now
        let line = Data((["event": .string(DPIEvent.status), "data": s] as JSONValue).compactString().utf8)
        for c in subs { c.conn.send(line) }
    }

    // MARK: Control socket

    private func startControlServer() {
        let s = UnixSocketServer(path: DPI.socketPath, mode: 0o600, owner: allowedUID)
        s.onAccept = { [weak self] conn in self?.accept(conn) }
        if s.start() {
            server = s
        } else {
            Log.write("cannot listen on \(DPI.socketPath): \(errnoMessage())")
        }
    }

    private func accept(_ conn: LineConnection) {
        let uid = conn.peerUID
        let pid = conn.peerPID
        let path = ProcKit.path(of: pid) ?? "?"
        guard uid == allowedUID || uid == 0 else {
            Log.write("rejected connection from uid \(uid) (\(path))")
            conn.close()
            return
        }
        if let leaf = leafHash {
            // Only the Lighthouse app itself.
            guard let token = conn.peerAuditToken, CodeSign.validate(auditToken: token, leafHash: leaf, identifier: WT.appBundleID) else {
                Log.write("rejected unsigned/foreign client pid \(pid) (\(path))")
                conn.close()
                return
            }
        } else if getuid() == 0 {
            guard path.hasSuffix("/Contents/MacOS/Lighthouse") || path.hasSuffix("/Contents/MacOS/Watchtower") else {
                Log.write("rejected client pid \(pid) (\(path)): the service is unsigned, only Lighthouse is allowed")
                conn.close()
                return
            }
        }
        let c = Client(conn: conn)
        let key = ObjectIdentifier(c)
        clientLock.lock()
        clients[key] = c
        clientLock.unlock()
        conn.onLine = { [weak self, weak c] data in
            guard let self, let c, let msg = JSONValue.parse(data) else { return }
            self.handle(c, msg)
        }
        conn.onClose = { [weak self] in
            guard let self else { return }
            self.clientLock.lock()
            self.clients.removeValue(forKey: key)
            self.clientLock.unlock()
        }
        conn.start()
    }

    private func handle(_ c: Client, _ msg: JSONValue) {
        guard let cmd = msg["cmd"]?.stringValue else { return }
        let id = msg["id"] ?? .null
        let args = msg["args"] ?? [:]
        let reply: (JSONValue) -> Void = { result in c.conn.send(json: ["id": id, "ok": true, "result": result]) }
        let fail: (String) -> Void = { m in c.conn.send(json: ["id": id, "ok": false, "error": .string(m)]) }
        switch cmd {
        case DPICmd.hello:
            reply(["version": .num(DPI.version), "build": .num(DPI.serviceBuild), "pid": .num(getpid())])
        case DPICmd.subscribe:
            clientLock.lock()
            c.subscribed = true
            clientLock.unlock()
            reply(true)
            statusQueue.async { self.pushStatus(force: true) }
        case DPICmd.getConfig:
            reply(q.sync { JSONValue.from(config) })
        case DPICmd.setConfig:
            guard let new = args["config"]?.decode(DPIConfig.self) else { fail("Settings could not be read."); return }
            q.async {
                let old = self.config
                // An older app sends settings of revision 1: they get the same update as a saved file.
                self.config = new.migrated().sanitized()
                if self.config.enabled && (self.safeMode || !old.enabled) {
                    // The user switched it on: that also ends the safe mode.
                    self.safeMode = false
                    self.safeReason = nil
                    self.state.starts = []
                    self.saveState()
                }
                self.saveConfig()
                if old != self.config { Log.write("settings changed by the app") }
                self.reconcile(old: old)
                reply(self.statusJSON())
                self.statusQueue.async { self.pushStatus(force: true) }
            }
        case DPICmd.status:
            reply(q.sync { statusJSON() })
        case DPICmd.flushDNS:
            DispatchQueue.global(qos: .utility).async {
                flushSystemDNSCache()
                reply(true)
            }
        case DPICmd.verify:
            q.async { self.startVerification(reply) }
        case DPICmd.disableService:
            c.conn.sendSync(json: ["id": id, "ok": true, "result": true])
            q.async { self.disableService() }
        case DPICmd.uninstall:
            c.conn.sendSync(json: ["id": id, "ok": true, "result": true])
            q.async { self.uninstall() }
        case DPICmd.forgetSite:
            var host: String?
            if let raw = args["host"]?.stringValue {
                guard let h = DPIConfig.siteName(raw) else { fail("Invalid site name."); return }
                host = h
            }
            relay?.forgetSite(host)
            Log.write(host.map { "forgot what was learned about \($0)" } ?? "forgot everything learned about sites")
            reply(true)
        default:
            fail("Unknown command: \(cmd)")
        }
    }

    // MARK: Disable / remove

    /// Switches the service off for good (also after restarts) but keeps its files; the app enables it again with
    /// an administrator prompt.
    private func disableService() {
        Log.write("service disabled from the app")
        stopping = true
        FileManager.default.createFile(atPath: DPI.disabledMarker, contents: Data(), attributes: [.posixPermissions: 0o644])
        setInactive()
        state.cleanExit = true
        saveState()
        run("/bin/launchctl", ["disable", "system/\(DPI.label)"], timeout: 10)
        server?.stop()
        Log.flush()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            run("/bin/launchctl", ["bootout", "system/\(DPI.label)"], timeout: 10)
            exit(0)
        }
    }

    /// Removes everything the service installed (fixed locations only) and stops it.
    private func uninstall() {
        Log.write("uninstalling the service")
        stopping = true
        setInactive()
        server?.stop()
        Log.stopFileLogging()
        let fm = FileManager.default
        for path in [DPI.plistPath, DPI.installPath, DPI.stateDir, DPI.socketDir, DPI.logPath, DPI.logPath + ".1", DPI.stderrPath] {
            try? fm.removeItem(atPath: path)
        }
        DispatchQueue.global().async {
            flushSystemDNSCache()
            run("/bin/launchctl", ["bootout", "system/\(DPI.label)"], timeout: 10)
            exit(0)
        }
    }
}
