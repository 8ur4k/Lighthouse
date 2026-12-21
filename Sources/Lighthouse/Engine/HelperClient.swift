import Foundation
import Observation
import AppKit

struct DNSQueryEvent: Identifiable, Sendable {
    let id = UUID()
    var time: Date
    var pid: Int32
    var process: String
    var name: String
    var type: String
}

struct PacketEvent: Identifiable, Sendable {
    let id = UUID()
    var time: Date
    var pid: Int32
    var process: String
    var direction: String
    var proto: String
    var src: String
    var dst: String
    var length: Int
    var info: String
    /// The IP packet as captured (headers + up to 1 KB of payload); nil from older helpers.
    var raw: Data?

    var srcPort: Int { Self.port(src) }
    var dstPort: Int { Self.port(dst) }
    var srcHost: String { Self.address(src) }
    var dstHost: String { Self.address(dst) }
    /// The far end of the packet (the remote side for this Mac).
    var remote: String { direction == "in" ? src : dst }
    var remoteAddress: String { direction == "in" ? srcHost : dstHost }
    var localPort: Int { direction == "in" ? dstPort : srcPort }
    var remotePort: Int { direction == "in" ? srcPort : dstPort }

    static func port(_ endpoint: String) -> Int {
        guard let i = endpoint.lastIndex(of: ":"), !endpoint.hasSuffix("]") else { return 0 }
        if !endpoint.hasPrefix("[") && endpoint.filter({ $0 == ":" }).count > 1 { return 0 }
        return Int(endpoint[endpoint.index(after: i)...]) ?? 0
    }

    static func address(_ endpoint: String) -> String {
        if endpoint.hasPrefix("["), let close = endpoint.firstIndex(of: "]") {
            return String(endpoint[endpoint.index(after: endpoint.startIndex)..<close])
        }
        if endpoint.filter({ $0 == ":" }).count == 1, let i = endpoint.lastIndex(of: ":") { return String(endpoint[..<i]) }
        return endpoint
    }
}

struct FSActivityEvent: Identifiable, Sendable {
    let id = UUID()
    var time: Date
    var pid: Int32
    var process: String
    var op: String
    var path: String
    var bytes: Int64
    /// Endpoint Security only: the exact writer, where it came from and the installed program it belongs to.
    var writer: InstallWriter? = nil
    var origin: InstallOrigin? = nil
    var owner: InstallWriter? = nil
}

/// Connection to the privileged helper daemon (root): firewall, packet attribution, privileged actions.
@MainActor
@Observable
final class HelperClient {
    enum Status: Equatable {
        case notInstalled, installing, connecting, connected, outdated, failed(String)
        var title: String {
            switch self {
            case .notInstalled: return String(localized: "Not installed")
            case .installing: return String(localized: "Installing…")
            case .connecting: return String(localized: "Connecting…")
            case .connected: return String(localized: "Running")
            case .outdated: return String(localized: "Update needed")
            case .failed(let m): return String(localized: "Error: \(m)")
            }
        }
    }

    var status: Status = .connecting
    var helperVersion: Int?
    /// The running helper's build (nil = before builds were reported, i.e. build 1).
    var helperBuild: Int?
    /// A newer helper build is bundled but not required: offered quietly, installed with the next required update.
    var helperImprovementAvailable: Bool { status == .connected && (helperBuild ?? 1) < WT.helperBuild }
    /// Why the last install did not finish (nil after success).
    var installError: String?
    var helperInfo: JSONValue = .null
    var blockedFlows = 0
    var limitedFlows = 0
    var enforcementError: String?
    var captureActive = false
    var captureError: String?
    var dnsLog: [DNSQueryEvent] = []
    var packetLog: [PacketEvent] = []
    /// The app (NetAppUsage id) whose packets are streamed, and its processes.
    var watchingApp: String?
    var watchingPids: [Int32] = []
    @ObservationIgnored private var watchSince = Date.distantPast
    /// Packet lists show plain-language descriptions instead of raw header summaries.
    var readablePackets: Bool = UserDefaults.standard.object(forKey: "readablePackets") as? Bool ?? true {
        didSet { UserDefaults.standard.set(readablePackets, forKey: "readablePackets") }
    }
    var fsEvents: [FSActivityEvent] = []
    /// The Storage screen's live file activity list is on.
    var fsWatching = false
    /// The install detective is recording (it needs the same fs_usage stream).
    @ObservationIgnored private var fsDetective = false
    /// Every fs batch also goes here (install detective).
    @ObservationIgnored var fsSink: (([FSActivityEvent]) -> Void)?
    /// Endpoint Security (helper build 5): the install detective's stream when it works, fs_usage otherwise.
    @ObservationIgnored var esSink: (([ESEvent]) -> Void)?
    var esActive = false
    /// Why eslogger could not run (no Full Disk Access for the helper…); fs_usage is used instead.
    var esError: String?
    @ObservationIgnored var esLost = 0
    @ObservationIgnored var esCapped = 0
    var supportsES: Bool { isConnected && (helperBuild ?? 1) >= 5 }

    var isConnected: Bool { status == .connected }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: WT.helperInstallPath) }

    @ObservationIgnored private var conn: LineConnection?
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var waiters: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored var onConnected: (() -> Void)?

    struct HelperError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func start() {
        connect()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.conn == nil || self.conn?.isClosed == true { self.connect() }
            }
        }
    }

    func connect() {
        guard conn == nil || conn?.isClosed == true else { return }
        guard let fd = UnixSocket.connect(path: WT.helperSocketPath) else {
            let next: Status = isInstalled ? .failed(String(localized: "the service could not be reached")) : .notInstalled
            if status != .installing && status != next { status = next }
            return
        }
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "wt.helper-client"))
        c.onLine = { [weak self] data in
            guard let msg = JSONValue.parse(data) else { return }
            DispatchQueue.main.async { self?.handle(msg) }
        }
        c.onClose = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.conn = nil
                for (_, w) in self.waiters { w.resume(throwing: HelperError(message: String(localized: "Helper connection closed"))) }
                self.waiters.removeAll()
                if self.status == .connected { self.status = .connecting }
            }
        }
        conn = c
        c.start()
        status = .connecting
        Task {
            do {
                let hello = try await request(HelperCmd.hello, timeout: 6)
                helperInfo = hello
                helperVersion = hello["version"]?.intValue
                helperBuild = hello["build"]?.intValue
                if (helperVersion ?? 0) < WT.helperVersion {
                    // Updating a root service always goes through the administrator prompt (Settings › Reinstall).
                    status = .outdated
                } else {
                    status = .connected
                }
                captureActive = hello["capture"]?["running"]?.boolValue ?? false
                captureError = hello["capture"]?["error"]?.stringValue
                esActive = false
                esError = nil
                _ = try? await request(HelperCmd.subscribe, ["topics": ["hosts", "dns", "enforcement", "packets", "fs", "es"]])
                onConnected?()
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    private func handle(_ msg: JSONValue) {
        if let id = msg["id"]?.intValue, let w = waiters.removeValue(forKey: id) {
            if msg["ok"]?.boolValue == true {
                w.resume(returning: msg["result"] ?? .null)
            } else {
                w.resume(throwing: HelperError(message: msg["error"]?.stringValue ?? String(localized: "Unknown error")))
            }
            return
        }
        guard let event = msg["event"]?.stringValue, let data = msg["data"] else { return }
        switch event {
        case HelperEvent.hosts:
            for item in data["map"]?.arrayValue ?? [] {
                guard let a = item.arrayValue, a.count >= 3, let ip = a[0].stringValue, let host = a[1].stringValue else { continue }
                let src = HostResolver.Source(rawValue: a[2].stringValue ?? "dns") ?? .dns
                let lp = a.count > 3 ? (a[3].intValue ?? 0) : 0
                let rp = a.count > 4 ? (a[4].intValue ?? 0) : 0
                HostResolver.shared.ingest(ip: ip, host: host, source: src, localPort: lp, remotePort: rp)
            }
        case HelperEvent.dns:
            for item in data["q"]?.arrayValue ?? [] {
                guard let a = item.arrayValue, a.count >= 6 else { continue }
                dnsLog.append(DNSQueryEvent(time: Date(timeIntervalSince1970: a[0].doubleValue ?? 0), pid: Int32(a[2].intValue ?? a[1].intValue ?? 0),
                                            process: a[3].stringValue ?? "", name: a[4].stringValue ?? "", type: a[5].stringValue ?? ""))
            }
            if dnsLog.count > 2000 { dnsLog.removeFirst(dnsLog.count - 2000) }
        case HelperEvent.packets:
            for item in data["p"]?.arrayValue ?? [] {
                guard watchingApp != nil, let a = item.arrayValue, a.count >= 9 else { continue }
                let time = Date(timeIntervalSince1970: a[0].doubleValue ?? 0)
                // A batch flushed just before a switch belongs to the previous app.
                guard time >= watchSince else { continue }
                let raw = a.count >= 10 ? a[9].stringValue.flatMap { $0.isEmpty ? nil : Data(base64Encoded: $0) } : nil
                packetLog.append(PacketEvent(time: time, pid: Int32(a[1].intValue ?? 0),
                                             process: a[2].stringValue ?? "", direction: a[3].stringValue ?? "", proto: a[4].stringValue ?? "",
                                             src: a[5].stringValue ?? "", dst: a[6].stringValue ?? "", length: a[7].intValue ?? 0, info: a[8].stringValue ?? "",
                                             raw: raw))
            }
            if packetLog.count > 3000 { packetLog.removeFirst(packetLog.count - 3000) }
        case HelperEvent.fs:
            var batch: [FSActivityEvent] = []
            for item in data["e"]?.arrayValue ?? [] {
                guard let a = item.arrayValue, a.count >= 6 else { continue }
                batch.append(FSActivityEvent(time: Date(timeIntervalSince1970: a[0].doubleValue ?? 0), pid: Int32(a[1].intValue ?? 0),
                                             process: a[2].stringValue ?? "", op: a[3].stringValue ?? "", path: a[4].stringValue ?? "", bytes: a[5].int64Value ?? 0))
            }
            if fsWatching {
                fsEvents.append(contentsOf: batch)
                if fsEvents.count > 4000 { fsEvents.removeFirst(fsEvents.count - 4000) }
            }
            if !batch.isEmpty { fsSink?(batch) }
        case HelperEvent.es:
            esLost = data["lost"]?.intValue ?? esLost
            esCapped = data["capped"]?.intValue ?? esCapped
            let batch = (data["e"]?.arrayValue ?? []).compactMap { $0.arrayValue.flatMap(ESEvent.init) }
            if !batch.isEmpty { esSink?(batch) }
            if data["stopped"]?.boolValue == true, esActive {
                esActive = false
                esError = data["error"]?.stringValue ?? String(localized: "Endpoint Security stopped")
                Task { await self.syncFS() }   // carry on with fs_usage
            }
        case HelperEvent.enforcement:
            blockedFlows = data["blocked"]?.intValue ?? 0
            limitedFlows = data["limited"]?.intValue ?? 0
            enforcementError = data["lastError"]?.stringValue
            if let cap = data["capture"]?.boolValue { captureActive = cap }
            if let ce = data["captureError"]?.stringValue { captureError = ce }
        default: break
        }
    }

    func request(_ cmd: String, _ args: JSONValue = [:], timeout: Double = 20) async throws -> JSONValue {
        guard let conn, !conn.isClosed else { throw HelperError(message: String(localized: "The helper service is not connected")) }
        let id = nextID
        nextID += 1
        let msg: JSONValue = ["id": .num(id), "cmd": .string(cmd), "args": args]
        return try await withCheckedThrowingContinuation { cont in
            waiters[id] = cont
            conn.send(json: msg)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if let w = self?.waiters.removeValue(forKey: id) { w.resume(throwing: HelperError(message: String(localized: "Timed out (\(cmd))"))) }
            }
        }
    }

    func procCounters(pids: [Int32]) async -> [Int32: ProcCounters]? {
        guard let r = try? await request(HelperCmd.procStats, ["pids": .array(pids.map { .num($0) })], timeout: 4),
              let arr = r.arrayValue else { return nil }
        var out: [Int32: ProcCounters] = [:]
        for item in arr { if let a = item.arrayValue, let c = ProcCounters(array: a) { out[c.pid] = c } }
        return out
    }

    // MARK: Install / uninstall
    var bundledHelperPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LighthouseHelper").path }

    static let installPrompt = String(localized: "Lighthouse wants to install its helper service to manage the network firewall, packet analysis and system processes.")

    func install() async -> Bool {
        guard let script = await prepareInstall() else { return false }
        let result = await runPrivilegedResult(script: script, prompt: Self.installPrompt)
        return await finishInstall(status: result.status, err: result.err)
    }

    /// Checks the bundled helper and returns the root install script (nil = cannot install; `status` says why).
    /// `ModuleUpdates` joins it with other services' scripts so one password prompt updates them all.
    func prepareInstall() async -> String? {
        guard status != .installing else { return nil }
        guard FileManager.default.fileExists(atPath: bundledHelperPath) else {
            status = .failed(String(localized: "The helper was not found in the app bundle"))
            return nil
        }
        // Never install a helper build that does not report a compatible protocol version.
        let helperPath = bundledHelperPath
        let probe = await Task.detached { Shell.runFull(helperPath, ["--version"], timeout: 5) }.value
        guard (Int(probe.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) >= WT.helperVersion else {
            status = .failed(String(localized: "The administrator service is not ready yet in this version"))
            return nil
        }
        // Root re-checks its own copy against our certificate before installing it, so a binary swapped inside the
        // (user-writable) app bundle in the meantime is never run as root.
        guard let leaf = CodeSign.ownLeafCertificateHash() else {
            status = .failed(String(localized: "Lighthouse's signature could not be read; the service can't be installed"))
            return nil
        }
        let requirement = "identifier \"\(WT.helperLabel)\" and certificate leaf = H\"\(leaf)\""
        status = .installing
        let uid = getuid()
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(WT.helperLabel)</string>
          <key>ProgramArguments</key><array><string>\(WT.helperInstallPath)</string><string>--uid</string><string>\(uid)</string></array>
          <key>RunAtLoad</key><true/>
          <key>KeepAlive</key><true/>
          <key>ProcessType</key><string>Adaptive</string>
          <key>StandardErrorPath</key><string>/Library/Logs/Lighthouse/helper.err</string>
        </dict></plist>
        """
        let script = """
        #!/bin/sh
        set -e
        mkdir -p /Library/PrivilegedHelperTools /Library/Logs/Lighthouse
        \(LegacyCleanup.rootScript)
        launchctl bootout system/\(WT.helperLabel) 2>/dev/null || true
        # bootout returns before a busy old helper has exited; bootstrapping before that fails ("Input/output error").
        i=0
        while launchctl print system/\(WT.helperLabel) >/dev/null 2>&1; do
          i=$((i+1))
          if [ $i -eq 20 ]; then launchctl kill SIGKILL system/\(WT.helperLabel) 2>/dev/null || true; fi
          if [ $i -ge 40 ]; then break; fi
          sleep 0.5
        done
        cp -f '\(bundledHelperPath)' '\(WT.helperInstallPath).new'
        chown root:wheel '\(WT.helperInstallPath).new'
        chmod 755 '\(WT.helperInstallPath).new'
        if ! /usr/bin/codesign --verify --strict -R='\(requirement)' '\(WT.helperInstallPath).new'; then
          rm -f '\(WT.helperInstallPath).new'
          echo "Lighthouse: the service signature could not be verified" >&2
          exit 3
        fi
        mv -f '\(WT.helperInstallPath).new' '\(WT.helperInstallPath)'
        cat > '\(WT.helperPlistPath)' <<'WTPLIST'
        \(plist)
        WTPLIST
        chown root:wheel '\(WT.helperPlistPath)'
        chmod 644 '\(WT.helperPlistPath)'
        n=0
        until launchctl bootstrap system '\(WT.helperPlistPath)' 2>/dev/null; do
          n=$((n+1))
          if [ $n -ge 8 ]; then echo "Lighthouse: the service could not be started" >&2; exit 5; fi
          launchctl bootout system/\(WT.helperLabel) 2>/dev/null || true
          sleep 1
        done
        launchctl enable system/\(WT.helperLabel) 2>/dev/null || true
        """
        return script
    }

    /// Applies the outcome of the install script (also when it ran as part of a joint update).
    func finishInstall(status exitStatus: Int32, err: String) async -> Bool {
        let result = (status: exitStatus, err: err)
        let ok = result.status == 0
        installError = nil
        if !ok {
            let cancelled = result.err.contains("-128")
            installError = cancelled ? nil
                : (result.err.components(separatedBy: "Lighthouse: ").last.map { String($0.prefix { !$0.isNewline }) } ?? String(localized: "Installation could not be completed"))
            status = cancelled ? (isInstalled ? .failed(String(localized: "Installation cancelled")) : .notInstalled)
                               : .failed(installError ?? String(localized: "Installation could not be completed"))
            // The old helper is usually still running (always when the prompt was cancelled): keep working with it, so
            // its update stays offered instead of the helper looking broken.
            if let c = conn, !c.isClosed, helperVersion != nil {
                status = (helperVersion ?? 0) < WT.helperVersion ? .outdated : .connected
            } else if isInstalled {
                connect()
            }
        }
        if ok {
            status = .connecting
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                connect()
                if conn != nil { break }
            }
        }
        return ok
    }

    /// Removes the helper and everything it left as root: its rules (an empty policy first clears the /etc/hosts block
    /// and the speed-limit pipes; the script flushes what may remain), its folder, logs and privacy grants. Install
    /// Detective's undo copies in its folder stay only when `keepInstallBackups` (the user keeps those reports).
    func uninstall(keepInstallBackups: Bool = false) async -> Bool {
        _ = try? await request(HelperCmd.setPolicy, ["policy": .from(NetPolicy())], timeout: 5)
        let state = WT.helperStateDir
        let clearState = keepInstallBackups
            ? "[ -d '\(state)' ] && /usr/bin/find '\(state)' -mindepth 1 -maxdepth 1 ! -name install-backups -exec rm -rf {} + 2>/dev/null || true"
            : "rm -rf '\(state)'"
        let script = """
        #!/bin/sh
        launchctl bootout system/\(WT.helperLabel) 2>/dev/null || true
        /sbin/pfctl -a '\(WT.pfAnchor)' -F all 2>/dev/null || true
        if [ -f '\(state)/pf.token' ]; then /sbin/pfctl -X "$(/bin/cat '\(state)/pf.token')" 2>/dev/null || true; fi
        /usr/sbin/dnctl pipe list 2>/dev/null | /usr/bin/awk -F: '/^[0-9]+:/ { n = $1 + 0; if (n >= 61001 && n <= 64992) print n }' | /usr/bin/sort -u | while read n; do /usr/sbin/dnctl pipe delete "$n" 2>/dev/null; done
        /sbin/umount -f '\(WT.helperSocketDir)/snapshot' 2>/dev/null || true
        rm -f '\(WT.helperPlistPath)' '\(WT.helperInstallPath)'
        rm -rf '\(WT.helperSocketDir)'
        \(clearState)
        rm -f '\(WT.helperLogPath)' '\(WT.helperLogPath).1' /Library/Logs/Lighthouse/helper.err /Library/Logs/DiagnosticReports/LighthouseHelper* 2>/dev/null || true
        rmdir /Library/Logs/Lighthouse 2>/dev/null || true
        /usr/bin/tccutil reset All \(WT.helperLabel) >/dev/null 2>&1 || true
        exit 0
        """
        let ok = await runPrivileged(script: script, prompt: String(localized: "Lighthouse wants to remove its helper service."))
        if ok { conn?.close(); conn = nil; status = .notInstalled }
        return ok
    }

    /// Runs a shell script as root through the standard macOS administrator prompt. The script travels inside
    /// osascript's own arguments (base64), never through a file another process could rewrite before root runs it.
    func runPrivileged(script: String, prompt: String) async -> Bool {
        await runPrivilegedResult(script: script, prompt: prompt).status == 0
    }

    func runPrivilegedResult(script: String, prompt: String) async -> (status: Int32, out: String, err: String) {
        let encoded = Data(script.utf8).base64EncodedString()
        let safePrompt = prompt.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'")
        let apple = "do shell script \"/bin/echo \(encoded) | /usr/bin/base64 -D | /bin/sh\" with administrator privileges with prompt \"\(safePrompt)\""
        let result = await Task.detached { Shell.runFull("/usr/bin/osascript", ["-e", apple], timeout: 300) }.value
        return (result.status, result.out, result.err)
    }

    // MARK: Convenience
    func setPolicy(_ policy: NetPolicy) async throws {
        // An outdated helper does not know newer rule fields (e.g. `remoteAddrs`) and would read a rule for one
        // target as a rule for the whole app; it gets the policy once it has been updated and connects.
        guard isConnected else { throw HelperError(message: String(localized: "The helper service is not connected or not up to date")) }
        _ = try await request(HelperCmd.setPolicy, ["policy": .from(policy)])
    }

    func signal(pid: Int32, signal: Int32) async throws {
        _ = try await request(HelperCmd.signal, ["pid": .num(pid), "signal": .num(signal)])
    }

    /// Streams the packets of every process of one app (nil stops). Switching apps clears the log.
    func watchPackets(app key: String?, pids: [Int32]) async {
        let list = key == nil ? [] : Array(Set(pids)).sorted()
        if key != watchingApp { packetLog.removeAll() }
        watchingApp = list.isEmpty ? nil : key
        watchingPids = list
        watchSince = Date().addingTimeInterval(-0.05)
        if list.isEmpty { packetLog.removeAll() }
        _ = try? await request(HelperCmd.watchPackets, ["pids": .array(list.map { .num($0) }), "pid": list.first.map { .num($0) } ?? .null])
    }

    func setFSWatch(_ on: Bool) async {
        fsWatching = on
        if on { fsEvents.removeAll() }
        await syncFS()
    }

    /// The install detective's own switch for the same stream (either user keeps it running).
    func setDetectiveFS(_ on: Bool) async {
        if on && !fsDetective { esError = nil }   // try Endpoint Security again (Full Disk Access may have been granted since)
        fsDetective = on
        await syncFS()
    }

    /// Sends the current fs_usage / Endpoint Security state again (after the helper restarted, both are off).
    func syncFS() async {
        if fsDetective && supportsES && esError == nil {
            if !esActive {
                esLost = 0
                esCapped = 0
                let res = try? await request(HelperCmd.esWatch, [
                    "enabled": true,
                    "drop": .array(InstallPaths.noisePrefixes.filter { !$0.hasPrefix("/Volumes/") }.map { .string($0) }),
                    "prefixes": .array((InstallPaths.focusPrefixes + ["/Volumes/"]).map { .string($0) }),
                    "cap": .num(8000),
                ], timeout: 10)
                esActive = res?["enabled"]?.boolValue == true
                if !esActive { esError = res?["error"]?.stringValue ?? String(localized: "Endpoint Security could not start") }
                if esActive { _ = try? await request(HelperCmd.subscribe, ["topics": ["hosts", "dns", "enforcement", "fs", "packets", "es"]]) }
            }
        } else if esActive {
            esActive = false
            _ = try? await request(HelperCmd.esWatch, ["enabled": false])
        }
        let on = fsWatching || (fsDetective && !esActive)
        var args: JSONValue = ["enabled": .bool(on)]
        if on && fsDetective && !esActive, case .object(var o) = args {
            // Helper 7: trace without the noisy system processes, drop noise paths, send install places first.
            o["focus"] = [
                "exclude": .array(InstallPaths.excludedProcesses.map { .string($0) }),
                "drop": .array(InstallPaths.noisePrefixes.map { .string($0) }),
                "prefixes": .array(InstallPaths.focusPrefixes.map { .string($0) }),
                "cap": .num(2500),
            ]
            args = .object(o)
        }
        _ = try? await request(HelperCmd.fsUsage, args)
        if on { _ = try? await request(HelperCmd.subscribe, ["topics": ["hosts", "dns", "enforcement", "fs", "packets", "es"]]) }
    }
}
