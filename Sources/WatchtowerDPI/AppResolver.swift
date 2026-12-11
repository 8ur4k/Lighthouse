import Foundation
import Darwin
import WatchtowerKit

/// Finds which process owns the app side of a relayed connection, and which app that process belongs to.
///
/// The relay only sees the app's address and port. The sockets of all processes are listed with libproc (root can read
/// every process) and kept in a table by local port; a port that is not in the table triggers a new scan. The same
/// table also gives the app socket's remote address, which is the connection's original destination (a fallback when
/// pf cannot be asked).
final class AppResolver: @unchecked Sendable {
    struct Owner: Sendable {
        var pid: Int32
        var local: SockAddr
        var remote: SockAddr?
    }

    struct AppInfo: Sendable {
        /// The app's grouping key: outermost .app bundle, or the app responsible for the process, or the executable.
        var key: String
        var name: String
        /// Every path the per-app lists may name for this process.
        var candidates: [String]
    }

    private let queue = DispatchQueue(label: "wt.dpi.resolver", qos: .userInitiated)
    private var byPort: [UInt16: [Owner]] = [:]
    private var lastScan = Date.distantPast
    private var lastFullScan = Date.distantPast
    private var appCache: [Int32: (start: UInt64, info: AppInfo)] = [:]
    private var bundleNames: [String: String] = [:]
    private(set) var scans = 0
    private(set) var lastScanMs = 0.0
    private var userUID: uid_t = consoleUID()

    /// The logged-in user changed (their processes are scanned first).
    func setUserUID(_ uid: uid_t) { queue.async { self.userUID = uid } }

    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    private let responsibleFn: RespFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: RespFn.self)
    }()

    private struct Pending {
        var local: SockAddr
        var remote: SockAddr?
        var attempts: Int
        var urgent: Bool
        var completion: (Owner?) -> Void
    }
    private var pending: [Pending] = []
    private var scanScheduled = false

    /// Looks up the socket bound to `local` (the app's address). Calls back on the resolver queue.
    ///
    /// Sockets created since the last scan need a new one; lookups wait and share it. `urgent`: a decision waits for
    /// the answer (per-app lists), so scans may follow each other after 20 ms; otherwise (statistics only) at most
    /// every 250 ms, which keeps the cost low while a browser opens dozens of connections.
    func owner(of local: SockAddr, remote: SockAddr?, urgent: Bool = false, completion: @escaping (Owner?) -> Void) {
        queue.async {
            if let o = self.match(local: local, remote: remote, strict: remote != nil) { completion(o); return }
            self.pending.append(Pending(local: local, remote: remote, attempts: urgent ? 4 : 2, urgent: urgent, completion: completion))
            self.scheduleScan()
        }
    }

    private func scheduleScan() {
        guard !scanScheduled, !pending.isEmpty else { return }
        scanScheduled = true
        let gap = pending.contains { $0.urgent } ? 0.02 : 0.25
        let wait = max(0, gap - Date().timeIntervalSince(lastScan))
        queue.asyncAfter(deadline: .now() + wait) { self.runPending() }
    }

    private func runPending() {
        scanScheduled = false
        // The console user's processes first: almost every redirected connection belongs to them.
        scan(onlyUser: true)
        if pending.contains(where: { match(local: $0.local, remote: $0.remote, strict: $0.remote != nil) == nil }),
           Date().timeIntervalSince(lastFullScan) > 0.2 {
            scan(onlyUser: false)
        }
        var keep: [Pending] = []
        for var p in pending {
            // An entry with another remote may be a stale socket that used the same port: accepted on the last try only.
            if let o = match(local: p.local, remote: p.remote, strict: p.remote != nil && p.attempts > 1) {
                p.completion(o)
                continue
            }
            p.attempts -= 1
            if p.attempts <= 0 { p.completion(nil) } else { keep.append(p) }
        }
        pending = keep
        scheduleScan()
    }

    func appInfo(pid: Int32, completion: @escaping (AppInfo) -> Void) {
        queue.async { completion(self.appInfoSync(pid: pid)) }
    }

    func appInfoSync(pid: Int32) -> AppInfo {
        var bsd = proc_bsdinfo()
        let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size))
        let start = got > 0 ? UInt64(bsd.pbi_start_tvsec) &* 1_000_000 &+ UInt64(bsd.pbi_start_tvusec) : 0
        if let c = appCache[pid], c.start == start { return c.info }
        let info = resolveApp(pid: pid)
        appCache[pid] = (start, info)
        if appCache.count > 4000 { appCache.removeAll(keepingCapacity: true) }
        return info
    }

    // MARK: Internals

    private func match(local: SockAddr, remote: SockAddr?, strict: Bool) -> Owner? {
        guard let list = byPort[local.port] else { return nil }
        // The same port can be bound on several addresses (IPv4 and IPv6): prefer the exact address and remote.
        let sameIP = list.filter { $0.local.ip == local.ip || $0.local.isUnspecified }
        if let remote, let exact = sameIP.first(where: { $0.remote == remote }) { return exact }
        if strict { return nil }
        return sameIP.first(where: { $0.remote != nil }) ?? sameIP.first
    }

    private func scan(onlyUser: Bool) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var pids: [Int32]
        if onlyUser {
            let count = proc_listpids(UInt32(PROC_UID_ONLY), userUID, nil, 0)
            pids = [Int32](repeating: 0, count: max(0, Int(count) / MemoryLayout<Int32>.size) + 64)
            let n = pids.withUnsafeMutableBufferPointer { proc_listpids(UInt32(PROC_UID_ONLY), userUID, $0.baseAddress, Int32($0.count * MemoryLayout<Int32>.size)) }
            pids = Array(pids.prefix(max(0, Int(n) / MemoryLayout<Int32>.size)))
        } else {
            pids = ProcKit.allPids()
        }
        let me = getpid()
        var table = onlyUser ? byPort : [:]
        if onlyUser {
            // Drop what these pids had before; other users' entries stay until the next full scan.
            let set = Set(pids)
            for (port, list) in table { table[port] = list.filter { !set.contains($0.pid) } }
        }
        for pid in pids where pid > 0 && pid != me {
            for o in Self.tcpSockets(of: pid) { table[o.local.port, default: []].append(o) }
        }
        byPort = table
        lastScan = Date()
        if !onlyUser { lastFullScan = lastScan }
        scans += 1
        lastScanMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    }

    /// TCP sockets of one process with their local and remote addresses.
    static func tcpSockets(of pid: Int32) -> [Owner] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var out: [Owner] = []
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for fd in fds.prefix(Int(got) / stride) where Int(fd.proc_fdtype) == Int(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, size) == size else { continue }
            guard Int(si.psi.soi_kind) == Int(SOCKINFO_TCP) else { continue }
            let ini = si.psi.soi_proto.pri_tcp.tcpsi_ini
            let lport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
            let rport = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
            guard lport != 0 else { continue }
            var local: SockAddr
            var remote: SockAddr?
            if ini.insi_vflag & UInt8(INI_IPV4) != 0 {
                var l = ini.insi_laddr.ina_46.i46a_addr4
                var f = ini.insi_faddr.ina_46.i46a_addr4
                local = SockAddr(family: AF_INET, ip: withUnsafeBytes(of: &l) { Array($0) }, port: lport)
                let fip = withUnsafeBytes(of: &f) { Array($0) }
                remote = fip.allSatisfy { $0 == 0 } ? nil : SockAddr(family: AF_INET, ip: fip, port: rport)
            } else if ini.insi_vflag & UInt8(INI_IPV6) != 0 {
                var l = ini.insi_laddr.ina_6
                var f = ini.insi_faddr.ina_6
                local = SockAddr(family: AF_INET6, ip: withUnsafeBytes(of: &l) { Array($0) }, port: lport)
                let fip = withUnsafeBytes(of: &f) { Array($0) }
                remote = fip.allSatisfy { $0 == 0 } ? nil : SockAddr(family: AF_INET6, ip: fip, port: rport)
                // Dual-stack sockets talking IPv4 report a mapped address.
                if let r = remote, r.ip[0..<10].allSatisfy({ $0 == 0 }) && r.ip[10] == 0xff && r.ip[11] == 0xff {
                    remote = SockAddr(family: AF_INET, ip: Array(r.ip[12..<16]), port: rport)
                    if local.ip[0..<10].allSatisfy({ $0 == 0 }) && local.ip[10] == 0xff {
                        local = SockAddr(family: AF_INET, ip: Array(local.ip[12..<16]), port: lport)
                    }
                }
            } else {
                continue
            }
            out.append(Owner(pid: pid, local: local, remote: remote))
        }
        return out
    }

    private func responsiblePid(_ pid: Int32) -> Int32? {
        guard let fn = responsibleFn else { return nil }
        let r = fn(pid)
        return r > 0 && r != pid ? r : nil
    }

    private func resolveApp(pid: Int32) -> AppInfo {
        let path = ProcKit.path(of: pid)
        var candidates: [String] = []
        if let path { candidates.append(path) }
        var key: String?
        if let path, let outer = ProcKit.outermostAppBundle(of: path) {
            candidates.append(outer)
            key = outer
        }
        if let rp = responsiblePid(pid), let rpath = ProcKit.path(of: rp) {
            candidates.append(rpath)
            if let rApp = ProcKit.outermostAppBundle(of: rpath) {
                candidates.append(rApp)
                if key == nil { key = rApp }
            }
        }
        let k = key ?? path ?? "pid:\(pid)"
        return AppInfo(key: k, name: displayName(k), candidates: candidates)
    }

    private func displayName(_ key: String) -> String {
        if let n = bundleNames[key] { return n }
        var name = (key as NSString).lastPathComponent
        if key.hasSuffix(".app") {
            if let b = Bundle(path: key) {
                name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? name
            }
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        }
        bundleNames[key] = name
        return name
    }

    /// Whether a per-app list entry names this process.
    static func matches(_ info: AppInfo, _ apps: [DPIApp]) -> Bool {
        for a in apps {
            let p = a.path
            let prefix = p.hasSuffix("/") ? p : p + "/"
            for c in info.candidates where c == p || c.hasPrefix(prefix) { return true }
            if info.key == p { return true }
        }
        return false
    }
}
