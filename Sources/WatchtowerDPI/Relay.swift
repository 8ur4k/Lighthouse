import Foundation
import Darwin
import WatchtowerKit

/// Which connections get the techniques, and which ones.
struct RelayPolicy: Sendable {
    var options = DesyncOptions()
    var scope: DPIScope = .all
    var excluded: [DPIApp] = []
    var included: [DPIApp] = []
    /// Try other techniques when a site's server side dies before answering.
    var autoFallback = true
    /// Sites listed for the strong techniques (built-in list and the user's), or all sites.
    var strongHosts: [String] = []
    var strongForAll = false
    var fakeEverySite = true
    /// A decision has to wait for the owning app only when the lists matter.
    var needsLookup: Bool { scope == .selected || !excluded.isEmpty }

    init() {}
    init(_ c: DPIConfig) {
        options = DesyncOptions(c)
        scope = c.scope
        excluded = c.excludedApps
        included = c.includedApps
        autoFallback = c.autoFallback
        strongHosts = c.strongHosts
        strongForAll = c.strongForAll
        fakeEverySite = c.fakeEverySite
    }

    func listsStrong(_ host: String) -> Bool {
        strongHosts.contains { DPI.domainMatches(host, $0) }
    }

    /// The ways to send a first flight, in the order they are tried when the server side dies before answering.
    /// A blocked site (`startStrong`) starts with the configured techniques, then the TLS record split, the same out of
    /// order, a fake ClientHello (root only: raw socket), the light technique (TCP split only: for a server that refuses
    /// a handshake split into records) and last no tricks at all. Any other site starts with the light technique and
    /// goes on with the strong ones (it may be blocked after all).
    /// `fakeEverySite`: other sites start with the light technique plus a fake ClientHello (sent only with a measured TTL).
    static func strategies(base: DesyncOptions, kind: Conn.Kind, canFake: Bool, startStrong: Bool,
                           fakeEverySite: Bool = false) -> [DesyncOptions] {
        var list: [DesyncOptions] = []
        func add(_ o: DesyncOptions) { if !list.contains(where: { $0.same(as: o, for: kind) }) { list.append(o) } }
        let light = base.light
        if !startStrong {
            if kind == .tls && canFake && fakeEverySite {
                // A server that refuses the fake may then refuse every trick for a while (www.turktelekom.com.tr resets
                // all but an untouched ClientHello for a minute): the light split, then no tricks at all, come next.
                add(base.lightFake)
                add(light)
                var plain = base
                plain.splitTLS = false; plain.tlsRecordSplit = false; plain.disorder = false; plain.fake = false
                plain.fakeMeasuredOnly = false
                add(plain)
            } else {
                add(light)
            }
        }
        add(base)
        switch kind {
        case .tls:
            var rec = base
            rec.splitTLS = true; rec.tlsRecordSplit = true; rec.disorder = false; rec.fake = false
            add(rec)
            var dis = rec
            dis.disorder = true
            add(dis)
            if canFake {
                var f = rec
                f.fake = true
                add(f)
            }
            add(light)
            var plain = base
            plain.splitTLS = false; plain.tlsRecordSplit = false; plain.disorder = false; plain.fake = false
            plain.fakeMeasuredOnly = false
            add(plain)
        case .http:
            var tricks = base
            tricks.splitHTTP = true; tricks.httpHostTricks = true
            add(tricks)
            add(light)
            var plain = base
            plain.splitHTTP = false; plain.httpHostTricks = false
            add(plain)
        case .plain:
            break
        }
        return list
    }
}

extension DesyncOptions {
    /// Only the TCP split (TLS) or the plain request split (HTTP): no server notices these.
    var light: DesyncOptions {
        var o = self
        o.tlsRecordSplit = false; o.disorder = false; o.fake = false; o.fakeMeasuredOnly = false; o.httpHostTricks = false
        return o
    }

    /// The light technique with a fake ClientHello at a measured TTL: no server sees the fake, so it is safe for every site.
    var lightFake: DesyncOptions {
        var o = light
        o.fake = true
        o.fakeMeasuredOnly = true
        return o
    }


    /// Uses a technique beyond the light ones (only blocked sites get these).
    func isStrong(for kind: Conn.Kind) -> Bool {
        switch kind {
        case .tls: return tlsRecordSplit || disorder || fake
        case .http: return httpHostTricks
        case .plain: return false
        }
    }

    /// Same effect on a first flight of this kind (the other protocol's switches do not matter).
    func same(as o: DesyncOptions, for kind: Conn.Kind) -> Bool {
        switch kind {
        case .tls:
            return splitTLS == o.splitTLS && tlsRecordSplit == o.tlsRecordSplit && disorder == o.disorder && fake == o.fake
                && fakeMeasuredOnly == o.fakeMeasuredOnly
                && (!fake || (fakeHost == o.fakeHost && fakeAutoTTL == o.fakeAutoTTL && fakeTTL == o.fakeTTL && fakeBadSeq == o.fakeBadSeq))
        case .http:
            return splitHTTP == o.splitHTTP && httpHostTricks == o.httpHostTricks
        case .plain:
            return true
        }
    }
}

struct RelayAppStat: Sendable {
    var key: String
    var name: String
    var connections = 0
    var desynced = 0
    var bytes: Int64 = 0
    var lastSeen = Date()
}

struct RelayRecent: Sendable {
    var time: Date
    var app: String
    var appKey: String
    var host: String
    var method: String
}

struct RelaySnapshot: Sendable {
    var active = 0
    var total = 0
    var desynced = 0
    var untouched = 0
    var failed = 0
    var natFailures = 0
    var natFallbacks = 0
    var bytesUp: Int64 = 0
    var bytesDown: Int64 = 0
    var fakeSent = 0
    var fakeErrors = 0
    var lastFakeError: String?
    /// Fakes sent with a TTL measured for their server, and fakes left out because the server was too near for one.
    var fakeAuto = 0
    var fakeNear = 0
    /// Connections sent again with another technique, and how many of those then got an answer.
    var retries = 0
    var retryWins = 0
    /// Sites with a remembered working technique.
    var learnedHosts = 0
    var apps: [RelayAppStat] = []
    var recent: [RelayRecent] = []
    var natWorks: Bool?
}

/// The local TCP relay. Every connection the pf rules redirect is accepted here, its original destination is looked up,
/// the relay connects there itself and copies both directions, sending the first data (the TLS ClientHello or the HTTP
/// request) with the configured techniques.
///
/// One thread runs a kqueue loop over all sockets (non-blocking, a shared read buffer, per-direction backlog only when
/// the receiver is slow). Lookups that take time (the owning app, test-mode DNS) run on other queues and come back
/// through `post`.
final class RelayEngine: @unchecked Sendable {
    enum Mode {
        /// Connections redirected by pf; the destination comes from the NAT state.
        case transparent
        /// Test mode without root: the destination is the TLS server name / HTTP Host of the first data.
        case sniRouting
    }

    let mode: Mode
    let nat: NATLookup?
    let resolver: AppResolver
    let injector = RawInjector()
    private let log = RateLimitedLog()

    private let kq: Int32
    private var listeners: Set<Int32> = []
    private(set) var port = 0
    private(set) var hasIPv6 = false
    private var conns: [Int: Conn] = [:]
    private var nextID = 1
    private let scratchSize = 256 * 1024
    private let scratch: UnsafeMutableRawPointer
    private var thread: Thread?
    var maxConnections = 12_000

    private let postLock = NSLock()
    private var posted: [() -> Void] = []

    private let policyLock = NSLock()
    private var _policy = RelayPolicy()
    private var policyGeneration = 0

    /// Per site (server name): the technique that worked after the configured one failed, and sites where every
    /// technique failed (not tried again for a while). Loop-local; cleared when the settings change.
    private var learned: [String: (options: DesyncOptions, until: UInt64)] = [:]
    private var hopeless: [String: UInt64] = [:]
    private var learnedGeneration = 0
    /// Raw sockets (fake ClientHello) need root.
    private let canFake = getuid() == 0
    /// Server sockets dropped for another try, closed once the current batch of events is handled: closed at once,
    /// the new socket could get the same number and inherit events meant for the old one.
    private var deferredCloses: [Int32] = []
    /// How long a TLS server may stay silent after the ClientHello before another technique is tried.
    static let firstAnswerTimeoutMs: UInt64 = 4000
    /// What the app may send after its first flight while a retry is still possible (kept to send again).
    static let retryKeepLimit = 64 * 1024

    private let snapLock = NSLock()
    private var published = RelaySnapshot()

    // Loop-local counters, published once a second.
    private var st = RelaySnapshot()
    private var appStats: [String: RelayAppStat] = [:]
    private var recent: [RelayRecent] = []
    /// How the last connections from each source port were handled (for the self-check): "nat" / "fallback" /
    /// "nodst", then "+up" once the server side connected.
    private var outcomes: [UInt16: String] = [:]

    init(mode: Mode, nat: NATLookup?, resolver: AppResolver) {
        self.mode = mode
        self.nat = nat
        self.resolver = resolver
        kq = kqueue()
        scratch = UnsafeMutableRawPointer.allocate(byteCount: scratchSize, alignment: 16)
    }

    var policy: RelayPolicy {
        get { policyLock.lock(); defer { policyLock.unlock() }; return _policy }
        set { policyLock.lock(); _policy = newValue; policyGeneration += 1; policyLock.unlock() }
    }

    private var currentGeneration: Int {
        policyLock.lock()
        defer { policyLock.unlock() }
        return policyGeneration
    }

    func snapshot() -> RelaySnapshot {
        snapLock.lock()
        defer { snapLock.unlock() }
        return published
    }

    // MARK: Start

    /// Listens on 127.0.0.1 (and ::1) at the first free port from `preferred`. Returns the port.
    func start(preferred: Int, ipv6: Bool = true) -> Int? {
        var chosen: Int?
        for p in preferred..<(preferred + 40) {
            guard let fd4 = Sock.listenLoopback(family: AF_INET, port: p) else { continue }
            var fd6: Int32?
            if ipv6 {
                fd6 = Sock.listenLoopback(family: AF_INET6, port: p)
                if fd6 == nil { close(fd4); continue }
            }
            listeners.insert(fd4)
            if let fd6 { listeners.insert(fd6) }
            hasIPv6 = fd6 != nil
            chosen = p
            break
        }
        guard let p = chosen else { return nil }
        port = p
        for fd in listeners { change(UInt(fd), EVFILT_READ, EV_ADD | EV_ENABLE) }
        change(1, EVFILT_USER, EV_ADD | EV_CLEAR)
        change(0, EVFILT_TIMER, EV_ADD | EV_ENABLE, data: 1000)
        let t = Thread { [weak self] in self?.loop() }
        t.name = "wt.dpi.relay"
        t.qualityOfService = .userInitiated
        t.stackSize = 1 << 20
        t.start()
        thread = t
        // Server distances for the fake ClientHello's TTL (raw sockets and packet capture need root).
        if canFake { HopWatch.shared.start() }
        return p
    }

    /// Runs `block` on the relay thread.
    func post(_ block: @escaping () -> Void) {
        postLock.lock()
        posted.append(block)
        postLock.unlock()
        var ev = kevent(ident: 1, filter: Int16(EVFILT_USER), flags: 0, fflags: UInt32(NOTE_TRIGGER), data: 0, udata: nil)
        _ = kevent(kq, &ev, 1, nil, 0, nil)
    }

    // MARK: Loop

    private func change(_ ident: UInt, _ filter: Int32, _ flags: Int32, data: Int = 0, udata: Int = 0) {
        var ev = kevent(ident: ident, filter: Int16(filter), flags: UInt16(flags), fflags: 0, data: data,
                        udata: UnsafeMutableRawPointer(bitPattern: udata))
        _ = kevent(kq, &ev, 1, nil, 0, nil)
    }

    private func loop() {
        var events: [kevent] = Array(repeating: kevent(), count: 512)
        while true {
            let n = kevent(kq, nil, 0, &events, Int32(events.count), nil)
            if n < 0 {
                if errno != EINTR { log.write("kevent", "kevent failed: \(errnoMessage())"); usleep(2000) }
                continue
            }
            for i in 0..<Int(n) { handle(events[i]) }
            if !deferredCloses.isEmpty {
                for fd in deferredCloses { Sock.closeWithReset(fd) }
                deferredCloses.removeAll(keepingCapacity: true)
            }
        }
    }

    private func handle(_ ev: kevent) {
        switch Int32(ev.filter) {
        case EVFILT_USER:
            postLock.lock()
            let blocks = posted
            posted.removeAll(keepingCapacity: true)
            postLock.unlock()
            for b in blocks { b() }
        case EVFILT_TIMER:
            if ev.ident == 0 { publish() } else if let c = conns[Int(ev.ident)] { timerFired(c) }
        case EVFILT_READ, EVFILT_WRITE:
            let fd = Int32(truncatingIfNeeded: ev.ident)
            if listeners.contains(fd) { acceptAll(fd); return }
            let id = Int(bitPattern: ev.udata)
            guard let c = conns[id], !c.closed else { return }
            let side: Conn.Side
            if fd == c.client { side = .client } else if fd == c.server { side = .server } else { return }
            if Int32(ev.filter) == EVFILT_READ { readable(c, side) } else { writable(c, side) }
        default:
            break
        }
    }

    // MARK: Accept

    private func acceptAll(_ lfd: Int32) {
        for _ in 0..<256 {
            var ss = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let fd = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(lfd, $0, &len) } }
            if fd < 0 {
                if errno == EMFILE || errno == ENFILE { log.write("emfile", "accept: too many open files (\(conns.count) connections)") }
                return
            }
            guard conns.count < maxConnections, let peer = SockAddr(storage: ss) else {
                Sock.closeWithReset(fd)
                continue
            }
            Sock.prepareStream(fd)
            let c = Conn(id: nextID, client: fd, peer: peer)
            nextID += 1
            conns[c.id] = c
            st.total += 1
            setup(c)
        }
    }

    private func setup(_ c: Conn) {
        c.options = policy.options
        setFilter(c, .client, EVFILT_READ, true)
        switch mode {
        case .sniRouting:
            scheduleTimer(c)       // waits for the first data, which names the destination
        case .transparent:
            guard let local = SockAddr.local(c.client) else { abort(c, reset: true); return }
            if let nat {
                switch nat.originalDestination(proto: IPPROTO_TCP, client: c.peer, local: local) {
                case .success(let dst):
                    st.natWorks = true
                    note(c, "nat")
                    proceed(c, dst)
                    return
                case .failure(let e):
                    st.natFailures += 1
                    log.write("nat", every: 300, "pf NAT lookup failed for \(c.peer): \(e); falling back to the socket table")
                }
            }
            // Fallback: the app's own socket still knows where it connected to.
            let id = c.id
            resolver.owner(of: c.peer, remote: nil, urgent: true) { [weak self] owner in
                self?.post {
                    guard let self, let c = self.conns[id], !c.closed else { return }
                    guard let dst = owner?.remote, !dst.isLoopback else {
                        self.log.write("nodst", "no original destination for \(c.peer); connection refused")
                        self.st.failed += 1
                        self.note(c, "nodst")
                        self.abort(c, reset: true)
                        return
                    }
                    self.st.natFallbacks += 1
                    self.note(c, "fallback")
                    if let o = owner { c.ownerPid = o.pid }
                    self.proceed(c, dst)
                }
            }
            scheduleTimer(c)
        }
    }

    private func proceed(_ c: Conn, _ dst: SockAddr) {
        guard !dst.isLoopback, !dst.isUnspecified else { abort(c, reset: true); return }
        c.dst = dst
        c.kind = dst.port == 443 ? .tls : (dst.port == 80 ? .http : .plain)
        let pol = policy
        c.options = pol.options
        if pol.needsLookup {
            c.decisionStart = Self.nowMs()
        } else {
            c.decision = true
        }
        // The owning app: needed now for the per-app lists, otherwise only for the statistics.
        let id = c.id
        let peer = c.peer
        let knownPid = c.ownerPid
        resolver.owner(of: peer, remote: dst, urgent: pol.needsLookup) { [weak self] owner in
            guard let self else { return }
            let pid = owner?.pid ?? knownPid
            let info = pid.map { self.resolver.appInfoSync(pid: $0) }
            self.post { self.gotApp(id, info) }
        }
        startConnect(c, bindToSource: mode == .transparent)
        scheduleTimer(c)
    }

    private func gotApp(_ id: Int, _ info: AppResolver.AppInfo?) {
        guard let c = conns[id], !c.closed else { return }
        c.app = info
        c.appKnown = true
        if c.decision == nil {
            let pol = policy
            switch pol.scope {
            case .all: c.decision = !(info.map { AppResolver.matches($0, pol.excluded) } ?? false)
            case .selected: c.decision = info.map { AppResolver.matches($0, pol.included) } ?? false
            }
            maybeFirstSend(c)
        }
        if c.firstSent { recordFirst(c) }
    }

    // MARK: Upstream

    private func startConnect(_ c: Conn, bindToSource: Bool) {
        guard let dst = c.dst else { return }
        let fd = socket(dst.family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { st.failed += 1; abort(c, reset: true); return }
        Sock.prepareStream(fd)
        c.server = fd
        c.boundIf = nil
        // Leave through the interface the app used (VPN tunnel or not, split tunnelling kept).
        if bindToSource, c.peer.family == dst.family, !c.peer.isLoopback, let ifx = InterfaceIndex.shared.index(for: c.peer.ip) {
            if dst.family == AF_INET { Sock.setInt(fd, IPPROTO_IP, IP_BOUND_IF, Int32(ifx)) }
            else { Sock.setInt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, Int32(ifx)) }
            if c.peer.with(port: 0).withSockaddr({ Darwin.bind(fd, $0, $1) }) == 0 { c.boundIf = ifx }
        }
        c.connectStart = Self.nowMs()
        let r = dst.withSockaddr { Darwin.connect(fd, $0, $1) }
        if r == 0 { connected(c); return }
        if errno == EINPROGRESS {
            c.connecting = true
            setFilter(c, .server, EVFILT_WRITE, true)
            return
        }
        connectFailed(c, errno)
    }

    private func connectFailed(_ c: Conn, _ err: Int32) {
        if c.boundIf != nil && !c.triedUnbound {
            // The interface may have gone away: try once more through the default route.
            c.triedUnbound = true
            c.serverRead = false
            c.serverWrite = false
            close(c.server)
            c.server = -1
            c.connecting = false
            startConnect(c, bindToSource: false)
            return
        }
        st.failed += 1
        log.write("connect-\(err)", "connect to \(c.dst?.description ?? "?") failed: \(errnoMessage(err))")
        abort(c, reset: true)
    }

    private func connected(_ c: Conn) {
        c.connecting = false
        c.connected = true
        if let o = outcomes[c.peer.port], !o.hasSuffix("+up") { outcomes[c.peer.port] = o + "+up" }
        setFilter(c, .server, EVFILT_WRITE, false)
        setFilter(c, .server, EVFILT_READ, true)
        maybeFirstSend(c)
    }

    // MARK: Events

    private func readable(_ c: Conn, _ side: Conn.Side) {
        if side == .client && !c.firstSent {
            readFirst(c)
        } else {
            pump(c, from: side)
        }
    }

    private func writable(_ c: Conn, _ side: Conn.Side) {
        if side == .server && c.connecting {
            let err = Sock.getInt(c.server, SOL_SOCKET, SO_ERROR) ?? EIO
            if err == 0 { connected(c) } else { connectFailed(c, err) }
            return
        }
        flush(c, to: side)
    }

    /// Collects the first data of the client (the ClientHello) until it is complete.
    private func readFirst(_ c: Conn) {
        let n = read(c.client, scratch, 64 * 1024)
        if n > 0 {
            c.first.append(contentsOf: UnsafeRawBufferPointer(start: scratch, count: n))
            if c.firstWaitStart == 0 { c.firstWaitStart = Self.nowMs() }
            // Hold further reads until the first send: the kernel buffers keep the rest.
            if c.first.count >= 256 * 1024 { setFilter(c, .client, EVFILT_READ, false) }
        } else if n == 0 {
            c.clientEOF = true
            setFilter(c, .client, EVFILT_READ, false)
        } else if errno != EAGAIN && errno != EINTR {
            abort(c, reset: true)
            return
        }
        if mode == .sniRouting && c.dst == nil && !c.resolving { routeByName(c) }
        maybeFirstSend(c)
        scheduleTimer(c)
    }

    private func firstComplete(_ c: Conn) -> Bool {
        let b = c.first
        switch c.kind {
        case .tls:
            if b[0] != 0x16 { return true }
            guard let len = TLSHello.firstRecordLength(b) else { return false }
            return b.count >= len
        case .http:
            if b.count >= 8 && !Desync.looksLikeHTTP(b) { return true }
            if b.count >= 16_384 { return true }
            return Self.contains(b, [13, 10, 13, 10])
        case .plain:
            return true
        }
    }

    private func maybeFirstSend(_ c: Conn) {
        guard !c.closed, !c.firstSent, c.connected else { return }
        guard c.decision != nil || c.decisionExpired else { return }
        if c.first.isEmpty {
            if c.clientEOF {
                c.firstSent = true
                shutDirection(c, from: .client)
            }
            return
        }
        guard firstComplete(c) || c.firstWaitExpired || c.clientEOF else { return }
        sendFirst(c)
    }

    private func sendFirst(_ c: Conn) {
        c.firstSent = true
        let data = c.first
        c.first = []
        let apply = c.decision ?? (policy.scope == .all)
        c.applied = apply
        if !c.strategiesChosen {
            c.strategiesChosen = true
            chooseStrategies(c, data, apply: apply)
        }
        if !c.firstCounted {
            c.firstCounted = true
            c.up += Int64(data.count)
            st.bytesUp += Int64(data.count)
        }
        if c.retryable { c.firstFlight = data }
        c.firstSentAt = Self.nowMs()
        var plan: DesyncPlan
        if apply && c.kind == .tls {
            plan = Desync.planTLS(data, c.options)
        } else if apply && c.kind == .http {
            plan = Desync.planHTTP(data, c.options)
        } else {
            plan = DesyncPlan(segments: [Segment(bytes: data[...])], method: [], host: nil)
            if c.kind == .tls, TLSHello.isClientHello(data), let s = TLSHello.serverName(data) { plan.host = TLSHello.hostString(data, s) }
            if c.kind == .http { plan.host = Desync.hostHeader(data)?.host }
        }
        if apply && c.kind == .tls && plan.isClientHello && c.options.fake {
            let fake = FakeHello.make(host: c.options.fakeHost)
            var ttl: Int? = c.options.fakeTTL
            var measured = false
            // The every-site fake never goes out with a guessed TTL, inside a tunnel or over IPv6 (the edge is measured
            // over IPv4, and IPv6 paths have other hops).
            var skip = c.options.fakeMeasuredOnly
            if c.options.fakeAutoTTL || c.options.fakeMeasuredOnly, let local = SockAddr.local(c.server), let remote = SockAddr.peer(c.server) {
                let m = HopWatch.shared.ttl(local: local, remote: remote, fallback: c.options.fakeTTL)
                ttl = m.ttl
                measured = m.edge != nil
                if c.options.fakeMeasuredOnly {
                    skip = m.edge == nil || local.family != AF_INET || InterfaceIndex.shared.isTunnel(local.ip)
                }
                if mode == .sniRouting {
                    log.write("fake-\(c.id)", every: 30, "\(remote): edge \(m.edge.map { String($0) } ?? "?"), SYN-ACK TTL \(m.observed.map { String($0) } ?? "?") → fake TTL \(ttl.map { String($0) } ?? "none (server too near)")")
                }
            }
            var ok = false
            if skip {
                // Sent as the light technique alone.
            } else if let ttl {
                ok = injector.inject(on: c.server, payload: fake, ttl: ttl, badSeq: c.options.fakeBadSeq, boundIf: c.boundIf)
                if ok { ok = injector.inject(on: c.server, payload: fake, ttl: ttl, badSeq: c.options.fakeBadSeq, boundIf: c.boundIf) }
            }
            if skip {
            } else if ttl == nil {
                // The server is only a router or two away: any fake that passes the censor would reach it too.
                st.fakeNear += 1
            } else if ok {
                plan.method.insert("fake", at: 0)
                st.fakeSent += 1
                if measured { st.fakeAuto += 1 }
            } else {
                st.fakeErrors += 1
                st.lastFakeError = injector.lastError
                log.write("fake", every: 300, "fake ClientHello not sent: \(injector.lastError ?? "?")")
            }
        }
        c.host = plan.host ?? c.host
        let m = plan.method.joined(separator: "+")
        c.method = c.attempt > 0 ? (m.isEmpty ? "none+auto" : m + "+auto") : m
        if c.attempt == 0 { if !plan.method.isEmpty { st.desynced += 1 } else { st.untouched += 1 } }

        let fd = c.server
        let v6 = c.dst?.family == AF_INET6
        // What the server cannot take yet goes before anything already waiting (data the app sent after its first
        // flight, when this is another try).
        var pending: [UInt8] = []
        for seg in plan.segments {
            if !pending.isEmpty { pending.append(contentsOf: seg.bytes); continue }
            var saved: Int32?
            if seg.lowTTL {
                saved = v6 ? Sock.getInt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS) : Sock.getInt(fd, IPPROTO_IP, IP_TTL)
                if v6 { Sock.setInt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, 1) } else { Sock.setInt(fd, IPPROTO_IP, IP_TTL, 1) }
            }
            let written = writeNow(fd, seg.bytes)
            if seg.lowTTL {
                let ttl = (saved ?? -1) > 0 ? saved! : 64
                if v6 { Sock.setInt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, ttl) } else { Sock.setInt(fd, IPPROTO_IP, IP_TTL, ttl) }
            }
            guard let written else {
                if !retryIfPossible(c, reason: "write \(errnoMessage())") { abort(c, reset: true) }
                return
            }
            if written < seg.bytes.count { pending.append(contentsOf: seg.bytes.dropFirst(written)) }
        }
        if !pending.isEmpty { c.c2s.insert(contentsOf: pending, at: 0) }
        if c.appKnown { recordFirst(c) }
        if !c.c2s.isEmpty {
            setFilter(c, .client, EVFILT_READ, false)
            setFilter(c, .server, EVFILT_WRITE, true)
        } else if c.clientEOF {
            shutDirection(c, from: .client)
        } else {
            setFilter(c, .client, EVFILT_READ, true)
        }
        scheduleTimer(c)
    }

    /// Writes as much of `bytes` as the socket takes now. Returns the count written, nil when the socket failed.
    private func writeNow(_ fd: Int32, _ bytes: ArraySlice<UInt8>) -> Int? {
        var off = bytes.startIndex
        while off < bytes.endIndex {
            let w = bytes[off...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if w > 0 { off += w; continue }
            if w < 0 && (errno == EAGAIN || errno == EINTR) { break }
            return nil
        }
        return off - bytes.startIndex
    }

    // MARK: Trying another technique

    /// Picks the techniques this connection may try (once, before its first flight): only for a recognised ClientHello
    /// or HTTP request that gets the techniques at all, with a technique remembered for the site first.
    private func chooseStrategies(_ c: Conn, _ data: [UInt8], apply: Bool) {
        let gen = currentGeneration
        if gen != learnedGeneration {
            learned.removeAll()
            hopeless.removeAll()
            learnedGeneration = gen
        }
        let host = Self.hostName(data, kind: c.kind)
        if c.host == nil { c.host = host }
        guard apply, c.kind != .plain else { return }
        let pol = policy
        var strong = pol.strongForAll
        if let host, !strong, pol.listsStrong(host) { strong = true }
        var list = RelayPolicy.strategies(base: c.options, kind: c.kind, canFake: canFake, startStrong: strong,
                                          fakeEverySite: pol.fakeEverySite && HopWatch.shared.edgeTTL != nil)
        c.options = list[0]
        guard pol.autoFallback, let host else { return }
        let now = Self.nowMs()
        if let until = hopeless[host] {
            if until > now { return }          // every technique failed lately: only the first one
            hopeless.removeValue(forKey: host)
        }
        if let l = learned[host] {
            if l.until > now {
                list.removeAll { $0.same(as: l.options, for: c.kind) }
                list.insert(l.options, at: 0)
            } else {
                learned.removeValue(forKey: host)
            }
        }
        c.strategies = list
        c.options = list[0]
        c.retryable = list.count > 1
    }

    /// The server name of a first flight (TLS SNI or HTTP Host without the port), lowercased.
    static func hostName(_ data: [UInt8], kind: Conn.Kind) -> String? {
        switch kind {
        case .tls:
            guard TLSHello.isClientHello(data), let s = TLSHello.serverName(data) else { return nil }
            return TLSHello.hostString(data, s)?.lowercased()
        case .http:
            guard let h = Desync.hostHeader(data)?.host else { return nil }
            return h.split(separator: ":").first.map { $0.lowercased() }
        case .plain:
            return nil
        }
    }

    private func shouldRetry(_ c: Conn) -> Bool {
        c.retryable && !c.closed && c.firstSent && c.down == 0 && !c.clientEOF && c.attempt + 1 < c.strategies.count
    }

    /// The server side failed before its first byte (reset, closed, unwritable, alert or silence). Returns true when
    /// the next technique is being tried on a new connection; the app's own connection simply keeps waiting.
    ///
    /// The new try goes out at once to the same address. (Türk Telekom, 2026: once it has reset a connection for a site
    /// it inspects that site strictly for a minute or more, on every address and with every technique, so no later try
    /// can win there: a blocked site must get a working technique on its first try, hence the site lists. A network
    /// without such a memory gives the next technique a fair chance, and a server that refuses a technique gets another.)
    private func retryIfPossible(_ c: Conn, reason: String, censorLike: Bool = true) -> Bool {
        if shouldRetry(c) {
            retry(c, reason: reason)
            return true
        }
        if c.retryable && c.down == 0 && !c.clientEOF && !c.closed, let host = c.host {
            hopeless[host] = Self.nowMs() + 600_000
            log.write("hopeless", every: 120, "\(host): no technique got an answer (last: \(c.method), \(reason))")
        }
        return false
    }

    private func retry(_ c: Conn, reason: String) {
        let before = c.method
        c.attempt += 1
        st.retries += 1
        c.options = c.strategies[c.attempt]
        c.first = c.firstFlight
        c.firstFlight = []
        c.c2s = c.afterFirst
        c.firstSent = false
        c.firstSentAt = 0
        c.firstWaitExpired = true
        // Test mode logs every try; the service one line per 30 s.
        log.write(mode == .sniRouting ? "retry-\(c.id)-\(c.attempt)" : "retry", every: 30,
                  "\(c.host ?? c.dst?.description ?? "?"): \(reason) after \(before.isEmpty ? "no technique" : before); trying another")
        // Nothing of the old server connection reached the app: drop it and connect again.
        if c.server >= 0 {
            setFilter(c, .server, EVFILT_READ, false)
            setFilter(c, .server, EVFILT_WRITE, false)
            deferredCloses.append(c.server)
        }
        c.server = -1
        c.serverRead = false
        c.serverWrite = false
        c.connected = false
        c.connecting = false
        c.serverEOF = false
        c.c2sShut = false
        // The app's further data waits in the kernel until the first flight is out again.
        setFilter(c, .client, EVFILT_READ, false)
        startConnect(c, bindToSource: mode == .transparent && !c.triedUnbound)
        scheduleTimer(c)
    }

    /// The server answered: from here on the connection is relayed as is, and a technique that needed a retry is
    /// remembered for the site.
    private func settle(_ c: Conn) {
        guard c.retryable else { return }
        c.retryable = false
        if c.attempt > 0 {
            st.retryWins += 1
            if let host = c.host {
                learned[host] = (c.options, Self.nowMs() + 3_600_000)
                if learned.count > 4000 { pruneLearned() }
                log.write(mode == .sniRouting ? "learned-\(c.id)" : "learned", every: 30, "\(host): answered with \(c.method) from \(c.dst?.description ?? "?")")
            }
        }
        c.firstFlight = []
        c.afterFirst = []
        if c.appKnown { recordFirst(c) }
    }

    /// Too much sent without an answer to keep for another try.
    private func stopRetrying(_ c: Conn) {
        c.retryable = false
        c.firstFlight = []
        c.afterFirst = []
        if c.appKnown { recordFirst(c) }
    }

    private func pruneLearned() {
        let now = Self.nowMs()
        learned = learned.filter { $0.value.until > now }
        hopeless = hopeless.filter { $0.value > now }
        if learned.count > 4000 { learned.removeAll() }
    }

    /// Copies what is readable on `side` to the other socket.
    private func pump(_ c: Conn, from side: Conn.Side) {
        let src = side == .client ? c.client : c.server
        let dst = side == .client ? c.server : c.client
        for _ in 0..<8 {
            let n = read(src, scratch, scratchSize)
            if n > 0 {
                if side == .server && c.down == 0 && c.retryable {
                    // The first answer. A TLS alert right after the ClientHello means the handshake did not get through
                    // (a forged alert, or a server refusing the fragmented hello): another technique may.
                    // Only after a strong technique: a server answering the light one with an alert refuses the hello
                    // itself (e.g. the self-check's fake name), and no other technique changes that.
                    if c.kind == .tls && scratch.load(as: UInt8.self) == 0x15 && c.options.isStrong(for: c.kind)
                        && retryIfPossible(c, reason: "TLS alert", censorLike: false) { return }
                    settle(c)
                }
                if side == .client && c.retryable && c.down == 0 {
                    if c.afterFirst.count + n > Self.retryKeepLimit {
                        stopRetrying(c)
                    } else {
                        c.afterFirst.append(contentsOf: UnsafeRawBufferPointer(start: scratch, count: n))
                    }
                }
                if side == .client { c.up += Int64(n); st.bytesUp += Int64(n) } else { c.down += Int64(n); st.bytesDown += Int64(n) }
                var off = 0
                while off < n {
                    let w = write(dst, scratch + off, n - off)
                    if w > 0 { off += w; continue }
                    if w < 0 && (errno == EAGAIN || errno == EINTR) { break }
                    if side == .client && c.down == 0 && retryIfPossible(c, reason: "write \(errnoMessage())") { return }
                    abort(c, reset: true)
                    return
                }
                if off < n {
                    let rest = UnsafeRawBufferPointer(start: scratch + off, count: n - off)
                    if side == .client { c.c2s.append(contentsOf: rest) } else { c.s2c.append(contentsOf: rest) }
                    setFilter(c, side, EVFILT_READ, false)
                    setFilter(c, side.other, EVFILT_WRITE, true)
                    return
                }
                if n < scratchSize { return }
            } else if n == 0 {
                if side == .server && c.down == 0 && retryIfPossible(c, reason: "closed") { return }
                if side == .client { c.clientEOF = true } else { c.serverEOF = true }
                setFilter(c, side, EVFILT_READ, false)
                shutDirection(c, from: side)
                return
            } else {
                if errno == EAGAIN || errno == EINTR { return }
                if side == .server && c.down == 0 && retryIfPossible(c, reason: errnoMessage()) { return }
                // A reset from one end is passed on as a reset, as it would have been without the relay.
                abort(c, reset: true)
                return
            }
        }
    }

    /// Writes kept data once the receiver has room again.
    private func flush(_ c: Conn, to side: Conn.Side) {
        let fd = side == .server ? c.server : c.client
        let n: Int
        if side == .server {
            n = c.c2s.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { c.c2s.removeFirst(n) }
        } else {
            n = c.s2c.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { c.s2c.removeFirst(n) }
        }
        if n < 0 && errno != EAGAIN && errno != EINTR {
            if side == .server && c.down == 0 && retryIfPossible(c, reason: "write \(errnoMessage())") { return }
            abort(c, reset: true)
            return
        }
        let empty = side == .server ? c.c2s.isEmpty : c.s2c.isEmpty
        guard empty else { return }
        setFilter(c, side, EVFILT_WRITE, false)
        let from = side.other
        let eof = from == .client ? c.clientEOF : c.serverEOF
        if eof {
            shutDirection(c, from: from)
        } else if from == .server || c.firstSent {
            setFilter(c, from, EVFILT_READ, true)
        }
    }

    /// The side `from` has finished sending: pass the end on, and close when both directions are done.
    private func shutDirection(_ c: Conn, from: Conn.Side) {
        if from == .client {
            if !c.c2sShut && c.c2s.isEmpty && c.connected {
                shutdown(c.server, SHUT_WR)
                c.c2sShut = true
            }
        } else if !c.s2cShut && c.s2c.isEmpty {
            shutdown(c.client, SHUT_WR)
            c.s2cShut = true
        }
        if c.c2sShut && c.s2cShut { abort(c, reset: false) }
    }

    private func abort(_ c: Conn, reset: Bool) {
        guard !c.closed else { return }
        c.closed = true
        if reset {
            Sock.closeWithReset(c.client)
            if c.server >= 0 { Sock.closeWithReset(c.server) }
        } else {
            close(c.client)
            if c.server >= 0 { close(c.server) }
        }
        if c.timerArmed { change(UInt(c.id), EVFILT_TIMER, EV_DELETE) }
        conns.removeValue(forKey: c.id)
        if c.firstSent && !c.recorded { recordFirst(c, force: true) }
        if let key = c.recordedKey, var a = appStats[key] {
            a.bytes += c.up + c.down
            appStats[key] = a
        }
    }

    private func note(_ c: Conn, _ what: String) {
        if outcomes.count > 1024 { outcomes.removeAll(keepingCapacity: true) }
        outcomes[c.peer.port] = what
    }

    /// Resets the relayed connections of the given app-side ports (apps that Watchtower's rules just blocked: their
    /// relayed connections are no longer seen by the firewall rules, which only meet new connections).
    func closeConnections(fromPorts ports: Set<UInt16>) {
        guard !ports.isEmpty else { return }
        post {
            let victims = self.conns.values.filter { ports.contains($0.peer.port) }
            for c in victims { self.abort(c, reset: true) }
            if !victims.isEmpty { Log.write("closed \(victims.count) relayed connection(s) of blocked apps") }
        }
    }

    /// How the last connection from `peerPort` was handled (nil: the relay never saw it).
    func outcome(peerPort: UInt16, completion: @escaping (String?) -> Void) {
        post { completion(self.outcomes[peerPort]) }
    }

    // MARK: Timers

    /// Forgets what was learned about one site (the technique that worked, or that none did), or about all of them.
    func forgetSite(_ host: String?) {
        post { [weak self] in
            guard let self else { return }
            if let host {
                self.learned.removeValue(forKey: host)
                self.hopeless.removeValue(forKey: host)
            } else {
                self.learned.removeAll()
                self.hopeless.removeAll()
            }
        }
    }

    static func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    private func scheduleTimer(_ c: Conn) {
        guard !c.closed else { return }
        let now = Self.nowMs()
        var next: UInt64?
        func consider(_ t: UInt64) { next = min(next ?? t, t) }
        if c.connecting { consider(c.connectStart + 15_000) }
        if c.decision == nil && !c.decisionExpired && c.decisionStart > 0 { consider(c.decisionStart + 300) }
        if !c.firstSent && c.firstWaitStart > 0 && !c.firstWaitExpired { consider(c.firstWaitStart + 400) }
        if c.dst == nil { consider(c.created + 6_000) }
        if c.kind == .tls && c.firstSentAt > 0 && shouldRetry(c) { consider(c.firstSentAt + Self.firstAnswerTimeoutMs) }
        guard let t = next else {
            if c.timerArmed { change(UInt(c.id), EVFILT_TIMER, EV_DELETE); c.timerArmed = false }
            return
        }
        let delay = t > now ? Int(t - now) : 1
        change(UInt(c.id), EVFILT_TIMER, EV_ADD | EV_ENABLE | EV_ONESHOT, data: max(1, delay), udata: c.id)
        c.timerArmed = true
    }

    private func timerFired(_ c: Conn) {
        c.timerArmed = false
        let now = Self.nowMs()
        if c.connecting && now >= c.connectStart + 15_000 {
            st.failed += 1
            log.write("ctimeout", "connect to \(c.dst?.description ?? "?") timed out")
            abort(c, reset: true)
            return
        }
        if c.dst == nil && now >= c.created + 6_000 {
            st.failed += 1
            abort(c, reset: true)
            return
        }
        if c.kind == .tls && c.firstSentAt > 0 && now >= c.firstSentAt + Self.firstAnswerTimeoutMs && shouldRetry(c) {
            // A TLS server answers a ClientHello at once; silence this long is a censor dropping the connection.
            if retryIfPossible(c, reason: "no answer in \(Self.firstAnswerTimeoutMs / 1000) s") { return }
        }
        if c.decision == nil && c.decisionStart > 0 && now >= c.decisionStart + 300 { c.decisionExpired = true }
        if !c.firstSent && c.firstWaitStart > 0 && now >= c.firstWaitStart + 400 { c.firstWaitExpired = true }
        maybeFirstSend(c)
        scheduleTimer(c)
    }

    // MARK: Filters

    private func setFilter(_ c: Conn, _ side: Conn.Side, _ filter: Int32, _ on: Bool) {
        let fd = side == .client ? c.client : c.server
        guard fd >= 0, !c.closed else { return }
        let cur: Bool
        switch (side, filter) {
        case (.client, EVFILT_READ): cur = c.clientRead
        case (.client, _): cur = c.clientWrite
        case (.server, EVFILT_READ): cur = c.serverRead
        default: cur = c.serverWrite
        }
        guard cur != on else { return }
        change(UInt(fd), filter, on ? (EV_ADD | EV_ENABLE) : (EV_ADD | EV_DISABLE), udata: c.id)
        switch (side, filter) {
        case (.client, EVFILT_READ): c.clientRead = on
        case (.client, _): c.clientWrite = on
        case (.server, EVFILT_READ): c.serverRead = on
        default: c.serverWrite = on
        }
    }

    // MARK: Test mode: destination from the server name

    private func routeByName(_ c: Conn) {
        let b = c.first
        guard !b.isEmpty else { return }
        var host: String?
        var port: UInt16 = 443
        if b[0] == 0x16 {
            c.kind = .tls
            guard let len = TLSHello.firstRecordLength(b), b.count >= len else { return }
            if let s = TLSHello.serverName(b) { host = TLSHello.hostString(b, s) }
        } else {
            c.kind = .http
            port = 80
            guard let h = Desync.hostHeader(b) else { if b.count > 16_384 { abort(c, reset: true) }; return }
            host = h.host.split(separator: ":").first.map(String.init)
        }
        guard let host, !host.isEmpty else { abort(c, reset: true); return }
        c.resolving = true
        let id = c.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let addr = Self.resolve(host, port: port)
            self?.post {
                guard let self, let c = self.conns[id], !c.closed else { return }
                guard let addr else { self.st.failed += 1; self.abort(c, reset: true); return }
                let kind = c.kind
                self.proceed(c, addr)
                c.kind = kind
            }
        }
    }

    static func resolve(_ host: String, port: UInt16) -> SockAddr? {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        var found: SockAddr?
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let cur = p {
            if let sa = cur.pointee.ai_addr {
                var ss = sockaddr_storage()
                withUnsafeMutableBytes(of: &ss) { $0.copyMemory(from: UnsafeRawBufferPointer(start: sa, count: Int(cur.pointee.ai_addrlen))) }
                if let a = SockAddr(storage: ss) {
                    if a.family == AF_INET { return a.with(port: port) }
                    if found == nil { found = a.with(port: port) }
                }
            }
            p = cur.pointee.ai_next
        }
        return found
    }

    // MARK: Statistics

    private func recordFirst(_ c: Conn, force: Bool = false) {
        guard !c.recorded, c.firstSent, (c.appKnown && !c.retryable) || force else { return }
        c.recorded = true
        let key = c.app?.key ?? "?"
        let name = c.app?.name ?? "Bilinmeyen"
        var a = appStats[key] ?? RelayAppStat(key: key, name: name)
        a.connections += 1
        if !c.method.isEmpty { a.desynced += 1 }
        a.lastSeen = Date()
        appStats[key] = a
        c.recordedKey = key
        if appStats.count > 300 {
            let keep = appStats.values.sorted { $0.lastSeen > $1.lastSeen }.prefix(200)
            appStats = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0) })
        }
        if let host = c.host, !host.isEmpty {
            recent.append(RelayRecent(time: Date(), app: name, appKey: key, host: host, method: c.method.isEmpty ? "—" : c.method))
            if recent.count > 60 { recent.removeFirst(recent.count - 60) }
        }
    }

    private func publish() {
        var s = st
        s.active = conns.count
        s.learnedHosts = learned.count
        s.apps = Array(appStats.values)
        s.recent = recent
        snapLock.lock()
        published = s
        snapLock.unlock()
    }

    static func contains(_ b: [UInt8], _ pattern: [UInt8]) -> Bool {
        guard b.count >= pattern.count else { return false }
        var i = 0
        while i + pattern.count <= b.count {
            if b[i] == pattern[0] && Array(b[i..<(i + pattern.count)]) == pattern { return true }
            i += 1
        }
        return false
    }
}

/// One relayed connection. Only touched on the relay thread.
final class Conn {
    enum Side {
        case client, server
        var other: Side { self == .client ? .server : .client }
    }
    enum Kind { case tls, http, plain }

    let id: Int
    let client: Int32
    let peer: SockAddr
    let created = RelayEngine.nowMs()
    var server: Int32 = -1
    var dst: SockAddr?
    var kind: Kind = .plain
    var options = DesyncOptions()

    var connecting = false
    var connected = false
    var connectStart: UInt64 = 0
    var boundIf: UInt32?
    var triedUnbound = false
    var resolving = false

    var first: [UInt8] = []
    var firstSent = false
    var firstWaitStart: UInt64 = 0
    var firstWaitExpired = false
    var firstSentAt: UInt64 = 0

    /// Techniques this connection may try, the one in use, and what is kept to send again until the server answers.
    var strategies: [DesyncOptions] = []
    var strategiesChosen = false
    /// Gets the strong techniques because it was found blocked earlier (not by a list).
    var firstCounted = false
    var attempt = 0
    var retryable = false
    var firstFlight: [UInt8] = []
    var afterFirst: [UInt8] = []

    var decision: Bool?
    var decisionStart: UInt64 = 0
    var decisionExpired = false
    var applied = false
    var ownerPid: Int32?
    var app: AppResolver.AppInfo?
    var appKnown = false
    var host: String?
    var method = ""
    var recorded = false
    var recordedKey: String?

    var c2s: [UInt8] = []
    var s2c: [UInt8] = []
    var clientRead = false, clientWrite = false, serverRead = false, serverWrite = false
    var clientEOF = false, serverEOF = false
    var c2sShut = false, s2cShut = false
    var up: Int64 = 0
    var down: Int64 = 0
    var timerArmed = false
    var closed = false

    init(id: Int, client: Int32, peer: SockAddr) {
        self.id = id
        self.client = client
        self.peer = peer
    }
}
