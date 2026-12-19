import Foundation
import Darwin
import LighthouseKit

struct SocketInfo {
    var tcp: Bool
    var localPort: Int
    var remoteIP: String?
    var remotePort: Int
}

/// Local ports of one rule's sockets, ready to be rendered as pf rules.
struct RuleSockets {
    var action: NetPolicyRule.Action
    var tcp: [Int]
    var udp: [Int]
    var upPipe: Int?
    var downPipe: Int?
    /// A limit of 0 in a direction: that direction is blocked outright (dummynet reads bw 0 as "unlimited").
    var upBlocked = false
    var downBlocked = false
}

/// Applies the app's NetPolicy.
/// - Per-app block / bandwidth limit: every second the sockets of the matching processes are listed and their
///   local ports are written into the pf anchor `com.apple/250.Watchtower` (block rules, or dummynet pipes for limits).
///   Loopback traffic is never touched, so apps keep talking to each other locally.
/// - Domain block list: a marked section of /etc/hosts; subdomains seen in DNS traffic are learned and added.
final class Enforcer: @unchecked Sendable {
    static let skipPorts: Set<Int> = [53, 67, 68, 123, 137, 138, 1900, 3702, 5353, 5355]
    static let maxPorts = 2500
    static let broadRoots: Set<String> = ["/System/Library", "/System/Applications", "/usr/bin", "/usr/sbin", "/usr/libexec", "/usr/lib",
                                          "/Library/Apple", "/Applications/Utilities", "/System/Library/CoreServices"]

    private let queue = DispatchQueue(label: "wt.enforcer", qos: .utility)
    private var policy = NetPolicy()
    private var timer: DispatchSourceTimer?
    private var lastText = ""
    private var pipes: [String: (up: Int, down: Int)] = [:]
    private var pipeKbps: [Int: Int] = [:]
    private var nextPipe = 61_001
    private var pfToken: String?
    private var mainRulesetChecked = false
    private var learned: Set<String> = []
    private var hostsWritePending = false
    private var blocked = 0
    private var limited = 0
    private var ruleCount = 0
    private var pfError: String?
    private var hostsError: String?

    var hostLookup: ((String) -> String?)?
    var onChange: (() -> Void)?

    private var stateFile: String { WT.helperStateDir + "/policy.json" }
    private var tokenFile: String { WT.helperStateDir + "/pf.token" }

    struct Snapshot {
        var blocked: Int
        var limited: Int
        var rules: Int
        var domains: Int
        var learned: Int
        var error: String?
    }

    func snapshot() -> Snapshot {
        queue.sync {
            Snapshot(blocked: blocked, limited: limited, rules: ruleCount, domains: policy.blockedDomains.count,
                     learned: learned.count, error: pfError ?? hostsError)
        }
    }

    // MARK: Lifecycle

    func start() {
        queue.async {
            self.releaseStaleToken()
            self.loadPolicy()
            self.writeHosts()
            self.refresh(force: true)
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.refresh() }
            t.resume()
            self.timer = t
        }
    }

    func setPolicy(_ p: NetPolicy) {
        queue.async {
            self.policy = Self.sanitize(p)
            let domains = self.policy.blockedDomains
            self.learned = self.learned.filter { name in domains.contains { name.hasSuffix("." + $0) } }
            self.savePolicy()
            self.writeHosts()
            self.refresh(force: true)
            Log.write("policy: \(self.policy.rules.count) rules, \(domains.count) blocked domains")
        }
    }

    /// Called for every DNS query seen on the wire: subdomains of blocked domains are added to the block list.
    func noteQueried(_ name: String) {
        queue.async {
            guard !self.policy.blockedDomains.isEmpty, self.learned.count < 1000, !self.learned.contains(name) else { return }
            guard self.policy.blockedDomains.contains(where: { name != $0 && name != "www." + $0 && name.hasSuffix("." + $0) }) else { return }
            self.learned.insert(name)
            Log.write("learned blocked subdomain \(name)")
            guard !self.hostsWritePending else { return }
            self.hostsWritePending = true
            self.queue.asyncAfter(deadline: .now() + 1.5) {
                self.hostsWritePending = false
                self.writeHosts()
            }
        }
    }

    /// On exit: removes the port rules, pipes and our pf reference. Domain blocks stay in /etc/hosts.
    func shutdown() {
        queue.sync {
            timer?.cancel()
            timer = nil
            if !lastText.isEmpty { loadAnchor("") }
            lastText = ""
            removePipes(keeping: [])
            releaseToken()
        }
    }

    /// Uninstall: removes everything Lighthouse changed.
    func clearAll() {
        queue.sync {
            timer?.cancel()
            timer = nil
            policy = NetPolicy()
            learned = []
            writeHosts()
            loadAnchor("")
            lastText = ""
            removePipes(keeping: [])
            releaseToken()
            try? FileManager.default.removeItem(atPath: stateFile)
        }
    }

    static func sanitize(_ p: NetPolicy) -> NetPolicy {
        var out = p
        out.rules = p.rules.compactMap { rule -> NetPolicyRule? in
            var r = rule
            r.matchPaths = r.matchPaths.compactMap { Paths.normalize($0) }.filter { path in
                path.split(separator: "/").count >= 2 && !broadRoots.contains(path)
            }
            let hadScope = !(r.hostSuffixes ?? []).isEmpty || !(r.remoteAddrs ?? []).isEmpty
            r.hostSuffixes = r.hostSuffixes?.map { $0.lowercased().trimmed }.filter(validHostname)
            r.remoteAddrs = r.remoteAddrs?.map { $0.lowercased().trimmed }.filter(validIPLiteral)
            // A scoped rule whose scope was all invalid must not widen into an app-wide rule.
            if hadScope && (r.hostSuffixes ?? []).isEmpty && (r.remoteAddrs ?? []).isEmpty { return nil }
            r.downKbps = r.downKbps.map { $0 <= 0 ? 0 : max(1, min($0, 10_000_000)) }
            r.upKbps = r.upKbps.map { $0 <= 0 ? 0 : max(1, min($0, 10_000_000)) }
            return r.matchPaths.isEmpty ? nil : r
        }
        var seen = Set<String>()
        out.blockedDomains = p.blockedDomains.map { $0.lowercased().trimmed }.filter { validHostname($0) && seen.insert($0).inserted }
        return out
    }

    // MARK: Rules

    private func refresh(force: Bool = false) {
        let rules = policy.rules.filter { $0.enabled }
        ruleCount = rules.count
        if rules.isEmpty {
            if !lastText.isEmpty || force {
                if !lastText.isEmpty || pfToken != nil { loadAnchor("") }
                lastText = ""
                pipes.removeAll()
                removePipes(keeping: [])
                releaseToken()
            }
            setCounts(0, 0)
            return
        }

        var socketsByRule: [String: [SocketInfo]] = [:]
        let me = getpid()
        for pid in ProcKit.allPids() where pid > 1 && pid != me {
            guard let path = ProcKit.path(of: pid) else { continue }
            let matching = rules.filter { $0.matches(executablePath: path) }
            guard !matching.isEmpty else { continue }
            let socks = Self.sockets(of: pid)
            guard !socks.isEmpty else { continue }
            for r in matching { socketsByRule[r.id, default: []].append(contentsOf: socks) }
        }

        var items: [RuleSockets] = []
        var blockedSet = Set<String>(), limitedSet = Set<String>()
        var usedPipes = Set<Int>()
        let lookup = hostLookup
        // With `quick` the first matching dummynet rule wins, so target-scoped rules go before app-wide ones.
        for r in rules.filter({ !$0.isAppWide }) + rules.filter(\.isAppWide) {
            let socks = (socketsByRule[r.id] ?? []).filter { s in
                guard s.localPort > 0, !Self.skipPorts.contains(s.localPort) else { return false }
                let suffixes = r.hostSuffixes ?? [], addrs = r.remoteAddrs ?? []
                if suffixes.isEmpty && addrs.isEmpty { return true }
                guard let ip = s.remoteIP?.lowercased() else { return false }
                if addrs.contains(ip) { return true }
                guard !suffixes.isEmpty, let host = lookup?(ip) else { return false }
                return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
            }
            let tcp = Array(Set(socks.filter { $0.tcp }.map(\.localPort))).sorted()
            let udp = Array(Set(socks.filter { !$0.tcp }.map(\.localPort))).sorted()
            guard !tcp.isEmpty || !udp.isEmpty else { continue }
            var item = RuleSockets(action: r.action, tcp: tcp, udp: udp, upPipe: nil, downPipe: nil)
            switch r.action {
            case .limit:
                let pair = pipePair(for: r.id)
                if let up = r.upKbps, up > 0, configurePipe(pair.up, kbps: up) { item.upPipe = pair.up; usedPipes.insert(pair.up) }
                if let down = r.downKbps, down > 0, configurePipe(pair.down, kbps: down) { item.downPipe = pair.down; usedPipes.insert(pair.down) }
                item.upBlocked = r.upKbps == 0
                item.downBlocked = r.downKbps == 0
                tcp.forEach { limitedSet.insert("t\($0)") }
                udp.forEach { limitedSet.insert("u\($0)") }
            case .block:
                tcp.forEach { blockedSet.insert("t\($0)") }
                udp.forEach { blockedSet.insert("u\($0)") }
            }
            items.append(item)
        }
        let ids = Set(rules.map(\.id))
        for id in Array(pipes.keys) where !ids.contains(id) { pipes.removeValue(forKey: id) }
        removePipes(keeping: usedPipes)

        let desired = items.isEmpty ? "" : Self.render(items)
        if !items.isEmpty { ensureEnabled() }
        if desired != lastText || force {
            if loadAnchor(desired) { lastText = desired }
        }
        setCounts(blockedSet.count, limitedSet.count)
    }

    private func setCounts(_ b: Int, _ l: Int) {
        guard b != blocked || l != limited else { return }
        blocked = b
        limited = l
        let cb = onChange
        DispatchQueue.global(qos: .utility).async { cb?() }
    }

    /// Dummynet rules must be `quick`: measured on macOS 27 (2026-12), a non-quick dummynet rule counts the packets but
    /// the pipe never queues them, so nothing is slowed down. With `quick` the same pipe holds 800 Kbit/s to ~90 KB/s.
    static func render(_ items: [RuleSockets]) -> String {
        var dummynet: [String] = []
        var filter: [String] = []
        for it in items {
            for (proto, ports) in [("tcp", it.tcp), ("udp", it.udp)] where !ports.isEmpty {
                let list = portList(ports)
                switch it.action {
                case .block:
                    filter.append("block return out quick on ! lo0 proto \(proto) from any port \(list) to any")
                    filter.append("block drop in quick on ! lo0 proto \(proto) from any to any port \(list)")
                case .limit:
                    if it.upBlocked { filter.append("block return out quick on ! lo0 proto \(proto) from any port \(list) to any") }
                    if it.downBlocked {
                        filter.append("block drop in quick on ! lo0 proto \(proto) from any to any port \(list)")
                        if proto == "tcp" {
                            filter.append("block drop in quick on lo0 inet proto tcp from ! 127.0.0.0/8 to any port \(list)")
                            filter.append("block drop in quick on lo0 inet6 proto tcp from ! ::1 to any port \(list)")
                        }
                    }
                    if let up = it.upPipe { dummynet.append("dummynet out quick on ! lo0 proto \(proto) from any port \(list) to any pipe \(up)") }
                    if let down = it.downPipe {
                        dummynet.append("dummynet in quick on ! lo0 proto \(proto) from any to any port \(list) pipe \(down)")
                        // With DPI Bypass on, an app's web traffic comes back from the local relay over lo0, already
                        // carrying the real remote address; genuine loopback traffic (127.0.0.1 / ::1) is left alone.
                        if proto == "tcp" {
                            dummynet.append("dummynet in quick on lo0 inet proto tcp from ! 127.0.0.0/8 to any port \(list) pipe \(down)")
                            dummynet.append("dummynet in quick on lo0 inet6 proto tcp from ! ::1 to any port \(list) pipe \(down)")
                        }
                    }
                }
            }
        }
        return (["# Watchtower - generated every second, do not edit"] + dummynet + filter).joined(separator: "\n") + "\n"
    }

    static func portList(_ ports: [Int]) -> String {
        let p = Array(ports.prefix(maxPorts))
        return p.count == 1 ? "\(p[0])" : "{ " + p.map(String.init).joined(separator: ", ") + " }"
    }

    static func pfMessages(_ s: String) -> String {
        let noise = ["Use of -f option", "present in the main ruleset", "See /etc/pf.conf", "ALTQ"]
        return s.split(separator: "\n").filter { line in !noise.contains { line.contains($0) } }.joined(separator: " ").trimmed
    }

    /// Lists the TCP/UDP sockets of a process (root can read every process).
    static func sockets(of pid: Int32) -> [SocketInfo] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 32)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var out: [SocketInfo] = []
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for fd in fds.prefix(Int(got) / stride) where Int(fd.proc_fdtype) == Int(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, size) == size else { continue }
            let kind = Int(si.psi.soi_kind)
            let ini: in_sockinfo
            if kind == Int(SOCKINFO_TCP) {
                ini = si.psi.soi_proto.pri_tcp.tcpsi_ini
            } else if kind == Int(SOCKINFO_IN) {
                ini = si.psi.soi_proto.pri_in
            } else {
                continue
            }
            let proto = si.psi.soi_protocol
            guard proto == IPPROTO_TCP || proto == IPPROTO_UDP else { continue }
            let lport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport)))
            let rport = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport)))
            out.append(SocketInfo(tcp: proto == IPPROTO_TCP, localPort: lport, remoteIP: remoteAddress(ini), remotePort: rport))
        }
        return out
    }

    private static func remoteAddress(_ ini: in_sockinfo) -> String? {
        var buf = [CChar](repeating: 0, count: 64)
        if ini.insi_vflag & UInt8(INI_IPV4) != 0 {
            var a = ini.insi_faddr.ina_46.i46a_addr4
            guard a.s_addr != 0, inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count)) != nil else { return nil }
        } else if ini.insi_vflag & UInt8(INI_IPV6) != 0 {
            var a = ini.insi_faddr.ina_6
            let isZero = withUnsafeBytes(of: &a) { raw in raw.allSatisfy { $0 == 0 } }
            guard !isZero, inet_ntop(AF_INET6, &a, &buf, socklen_t(buf.count)) != nil else { return nil }
        } else {
            return nil
        }
        return buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    // MARK: pf / dummynet

    @discardableResult
    private func loadAnchor(_ text: String) -> Bool {
        let r = run("/sbin/pfctl", ["-a", WT.pfAnchor, "-f", "-"], input: text.isEmpty ? "# empty\n" : text, timeout: 15)
        guard r.status == 0 else {
            let msg = Self.pfMessages(r.err)
            pfError = "Firewall rules could not be loaded: \(msg)"
            Log.write("pfctl load failed (\(r.status)): \(msg)")
            return false
        }
        pfError = nil
        return true
    }

    private func ensureEnabled() {
        if !mainRulesetChecked {
            mainRulesetChecked = true
            let rules = run("/sbin/pfctl", ["-s", "rules"], timeout: 10)
            if rules.status == 0 && !rules.out.contains("com.apple/*") {
                Log.write("main pf ruleset lacks the com.apple anchors; loading /etc/pf.conf")
                run("/sbin/pfctl", ["-f", "/etc/pf.conf"], timeout: 20)
            }
        }
        guard pfToken == nil else { return }
        let r = run("/sbin/pfctl", ["-E"], timeout: 10)
        let all = r.out + "\n" + r.err
        if let range = all.range(of: #"Token\s*:\s*[0-9]+"#, options: .regularExpression) {
            let token = String(all[range].filter(\.isNumber))
            pfToken = token
            try? token.write(toFile: tokenFile, atomically: true, encoding: .utf8)
            Log.write("pf enabled (reference \(token))")
        } else {
            pfError = "The firewall (pf) could not be enabled: \(Self.pfMessages(r.err))"
            Log.write("pfctl -E failed: \(r.err.trimmed)")
        }
    }

    private func releaseToken() {
        guard let t = pfToken else { return }
        run("/sbin/pfctl", ["-X", t], timeout: 10)
        pfToken = nil
        try? FileManager.default.removeItem(atPath: tokenFile)
    }

    private func releaseStaleToken() {
        guard let t = (try? String(contentsOfFile: tokenFile, encoding: .utf8))?.trimmed, !t.isEmpty, t.allSatisfy(\.isNumber) else { return }
        run("/sbin/pfctl", ["-X", t], timeout: 10)
        try? FileManager.default.removeItem(atPath: tokenFile)
    }

    private func pipePair(for id: String) -> (up: Int, down: Int) {
        if let p = pipes[id] { return p }
        let p = (up: nextPipe, down: nextPipe + 1)
        nextPipe = nextPipe >= 64_990 ? 61_001 : nextPipe + 2
        pipes[id] = p
        return p
    }

    private func configurePipe(_ n: Int, kbps: Int) -> Bool {
        if pipeKbps[n] == kbps { return true }
        let r = run("/usr/sbin/dnctl", ["pipe", "\(n)", "config", "bw", "\(kbps)Kbit/s"], timeout: 10)
        guard r.status == 0 else {
            pfError = "The speed limit could not be applied: \(r.err.trimmed)"
            Log.write("dnctl pipe \(n) failed: \(r.err.trimmed)")
            return false
        }
        pipeKbps[n] = kbps
        return true
    }

    private func removePipes(keeping keep: Set<Int>) {
        for n in Array(pipeKbps.keys) where !keep.contains(n) {
            run("/usr/sbin/dnctl", ["pipe", "delete", "\(n)"], timeout: 10)
            pipeKbps.removeValue(forKey: n)
        }
    }

    // MARK: /etc/hosts

    private func writeHosts() {
        let path = "/private/etc/hosts"
        let current = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var kept: [Substring] = []
        var inBlock = false
        for line in current.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.contains(WT.hostsBeginMarker) { inBlock = true; continue }
            if line.contains(WT.hostsEndMarker) { inBlock = false; continue }
            if !inBlock { kept.append(line) }
        }
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        var text = kept.joined(separator: "\n") + "\n"
        let domains = policy.blockedDomains
        if !domains.isEmpty {
            var names: [String] = []
            for d in domains {
                names.append(d)
                if !d.hasPrefix("www.") { names.append("www." + d) }
            }
            names.append(contentsOf: learned.sorted())
            var seen = Set<String>()
            text += "\n" + WT.hostsBeginMarker + "\n"
            for n in names where seen.insert(n).inserted { text += "0.0.0.0 \(n)\n:: \(n)\n" }
            text += WT.hostsEndMarker + "\n"
        }
        guard text != current else { return }
        guard getuid() == 0 else { return }
        let tmp = path + ".watchtower-tmp"
        do {
            try Data(text.utf8).write(to: URL(fileURLWithPath: tmp))
            chmod(tmp, 0o644)
            chown(tmp, 0, 0)
            guard rename(tmp, path) == 0 else { throw HelperFailure(errnoMessage()) }
            hostsError = nil
            Log.write("/etc/hosts updated: \(domains.count) domains, \(learned.count) learned subdomains")
            flushDNSCache()
        } catch {
            try? FileManager.default.removeItem(atPath: tmp)
            hostsError = "The domain block could not be written: \(error)"
            Log.write("hosts write failed: \(error)")
        }
    }

    // MARK: Persistence

    private func loadPolicy() {
        guard let d = FileManager.default.contents(atPath: stateFile), let p = try? JSONDecoder().decode(NetPolicy.self, from: d) else { return }
        policy = Self.sanitize(p)
        Log.write("restored policy: \(policy.rules.count) rules, \(policy.blockedDomains.count) domains")
    }

    private func savePolicy() {
        guard getuid() == 0, let d = try? JSONEncoder().encode(policy) else { return }
        ensureDir(WT.helperStateDir, mode: 0o755)
        FileManager.default.createFile(atPath: stateFile, contents: d, attributes: [.posixPermissions: 0o600])
    }
}
