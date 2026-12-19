import Foundation

/// Maps remote IP addresses (and individual connections) to host names.
/// Sources, best first: TLS SNI / HTTP Host (per connection, from the helper), DNS answers (from the
/// helper's packet tap), then reverse DNS (PTR) lookups done locally as a fallback.
final class HostResolver: @unchecked Sendable {
    static let shared = HostResolver()

    enum Source: String, Sendable { case sni, http, dns, ptr, quic }

    struct Entry: Sendable {
        var host: String
        var source: Source
        var time: Date
    }

    private let lock = NSLock()
    private var byIP: [String: Entry] = [:]
    private var byConnection: [String: Entry] = [:]   // "lport|rip|rport"
    private var pending: Set<String> = []
    private var failed: [String: Date] = [:]
    private let ptrQueue = DispatchQueue(label: "wt.ptr", qos: .utility, attributes: .concurrent)
    private let ptrSlots = DispatchSemaphore(value: 6)
    var ptrEnabled = true

    func host(ip: String, localPort: Int = 0, remotePort: Int = 0) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        if localPort > 0, let c = byConnection["\(localPort)|\(ip)|\(remotePort)"] { return c }
        return byIP[ip]
    }

    func ingest(ip: String, host: String, source: Source, localPort: Int = 0, remotePort: Int = 0) {
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        guard !h.isEmpty, !ip.isEmpty else { return }
        lock.lock()
        let e = Entry(host: h, source: source, time: Date())
        if localPort > 0 {
            byConnection["\(localPort)|\(ip)|\(remotePort)"] = e
            if byConnection.count > 50_000 { byConnection.removeAll(keepingCapacity: true) }
        }
        if let existing = byIP[ip], existing.source != .ptr, source == .ptr {
            // keep better data
        } else {
            byIP[ip] = e
        }
        if byIP.count > 100_000 { byIP.removeAll(keepingCapacity: true) }
        lock.unlock()
    }

    /// Schedules a reverse-DNS lookup when nothing better is known.
    func requestPTR(_ ip: String) {
        guard ptrEnabled, !IPKit.isLocal(ip) else { return }
        lock.lock()
        if byIP[ip] != nil || pending.contains(ip) { lock.unlock(); return }
        if let f = failed[ip], Date().timeIntervalSince(f) < 1800 { lock.unlock(); return }
        pending.insert(ip)
        lock.unlock()
        ptrQueue.async { [weak self] in
            guard let self else { return }
            self.ptrSlots.wait()
            defer { self.ptrSlots.signal() }
            let name = HostResolver.reverseLookup(ip)
            self.lock.lock()
            self.pending.remove(ip)
            if let name { if self.byIP[ip] == nil { self.byIP[ip] = Entry(host: name, source: .ptr, time: Date()) } }
            else { self.failed[ip] = Date() }
            self.lock.unlock()
        }
    }

    static func reverseLookup(_ ip: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(ip, nil, &hints, &res) == 0, let ai = res else { return nil }
        defer { freeaddrinfo(res) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let r = getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
        guard r == 0 else { return nil }
        let s = String(cString: host)
        return s == ip ? nil : s
    }

    var knownCount: Int { lock.lock(); defer { lock.unlock() }; return byIP.count }
}
