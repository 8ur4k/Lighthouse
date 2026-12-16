import Foundation
import WatchtowerKit
import Network
import Security

/// The far side of a guest connection: a real server, the fake web server or nothing.
protocol LabBackend: AnyObject {
    var onData: (Bytes) -> Void { get set }
    var onClose: () -> Void { get set }
    var backlog: Int { get }
    var onDrain: () -> Void { get set }
    func send(_ b: Bytes)
    func finish()
    func close()
}

final class NWBackend: LabBackend {
    let c: NWConnection
    var onData: (Bytes) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onDrain: () -> Void = {}
    private(set) var backlog = 0
    private var reading = false

    init(_ c: NWConnection) { self.c = c }

    func startReading() {
        guard !reading else { return }
        reading = true
        read()
    }
    private func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            if let d, !d.isEmpty { self.onData(Bytes(d)) }
            if done || err != nil { self.onClose(); return }
            self.read()
        }
    }
    func send(_ b: Bytes) {
        backlog += b.count
        c.send(content: Data(b), completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.backlog -= b.count
            self.onDrain()
        })
    }
    func finish() { c.send(content: nil, isComplete: true, completion: .idempotent) }
    func close() { c.cancel() }
}

final class FakeBackend: LabBackend {
    private let server = FakeHTTPServer()
    var onData: (Bytes) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onDrain: () -> Void = {}
    let backlog = 0
    init() { server.send = { [weak self] b in self?.onData(b) } }
    func send(_ b: Bytes) { server.feed(b) }
    func finish() { onClose() }
    func close() {}
}

/// Takes whatever the guest sends and never answers (fake internet, unknown protocols).
final class SilentBackend: LabBackend {
    var onData: (Bytes) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onDrain: () -> Void = {}
    let backlog = 0
    private(set) var preview = Bytes()
    func send(_ b: Bytes) { if preview.count < 512 { preview += b.prefix(512 - preview.count) } }
    func finish() { onClose() }
    func close() {}
}

/// Shared part of the two internet modes: waits for the guest's first bytes, then picks TLS reading, plain HTTP or a
/// plain pipe, and writes one "tcp" summary line when the connection ends.
class LabConnectionHandler: LabFlowHandler {
    unowned let stack: LabStack
    let key: TCPKey
    let name: String?
    weak var conn: TCPConn?
    var backend: LabBackend?
    var bridge: TLSBridge?
    var http: HTTPExchangeLog?
    var first = Bytes()
    var decided = false
    var sni: String?
    var tlsState = ""
    var outcome = "ok"
    private var logged = false
    private var guestFinished = false

    init(stack: LabStack, key: TCPKey, name: String?) { self.stack = stack; self.key = key; self.name = name }

    var base: [String: Any] {
        var o: [String: Any] = ["dst": IP.string(key.dst), "port": Int(key.dstPort)]
        if let name { o["name"] = name }
        if let sni { o["sni"] = sni }
        return o
    }

    var backlog: Int { backend?.backlog ?? 0 }

    func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) { self.conn = conn; ready(true) }

    func guestData(_ b: Bytes) {
        if let bridge { bridge.guestBytes(b); return }
        if decided { send(b); return }
        first += b
        if TLSHello.isClientHello(first) {
            let need = Int(first.u16(3)) + 5
            if first.count < need, first.count < 16384 { return }       // the hello spans several segments
            sni = TLSHello.serverName(first)
            decide(tls: true)
        } else {
            decide(tls: false)
        }
    }

    /// Chooses the far side. Subclasses set `backend` / `bridge`.
    func decide(tls: Bool) {}

    func send(_ b: Bytes) {
        http?.requests.feed(b)
        backend?.send(b)
    }

    func wire(_ b: LabBackend) {
        backend = b
        b.onData = { [weak self] d in
            guard let self else { return }
            self.http?.responses.feed(d)
            self.conn?.sendToGuest(d)
        }
        b.onClose = { [weak self] in self?.conn?.finishToGuest() }
        b.onDrain = { [weak self] in self?.conn?.windowOpened() }
    }

    func flushFirst() {
        decided = true
        let f = first; first = []
        if !f.isEmpty { send(f) }
        if guestFinished { backend?.finish() }
    }

    func startBridge(backend b: LabBackend, host: String) {
        guard let tls = stack.tls, let conn else { return }
        decided = true
        tlsState = "intercepted"
        let ex = HTTPExchangeLog(log: stack.log, base: base.merging(["tls": true]) { a, _ in a })
        http = nil
        let br = TLSBridge(stack: stack, conn: conn, tls: tls, host: host, backend: b, http: ex)
        br.onRefused = { [weak self] in
            guard let self else { return }
            tls.noteRefused(host)
            self.tlsState = "refusedByProgram"
            self.stack.log.write("tls", self.base.merging(["outcome": "certificateRefused"]) { a, _ in a })
        }
        br.onFailed = { [weak self] in self?.conn?.resetToGuest() }
        bridge = br
        backend = b
        b.onDrain = { [weak self] in self?.conn?.windowOpened() }
        let f = first; first = []
        br.start(firstBytes: f)
        if guestFinished { br.guestClosed() }
    }

    func guestClosed() {
        guestFinished = true
        if let bridge { bridge.guestClosed() } else if decided { backend?.finish() }
    }

    func abort() {
        bridge?.close()
        backend?.close()
        http?.finish()
        writeSummary()
    }

    func writeSummary() {
        guard !logged else { return }
        logged = true
        var o = base
        o["outcome"] = outcome
        if !tlsState.isEmpty { o["tls"] = tlsState }
        if let c = conn {
            o["up"] = c.bytesFromGuest; o["down"] = c.bytesToGuest
            o["seconds"] = (Date().timeIntervalSince(c.opened) * 10).rounded() / 10
        }
        if let s = backend as? SilentBackend, !s.preview.isEmpty { o["preview"] = HTTPExchangeLog.printable(s.preview) }
        stack.log.write("tcp", o)
    }
}

/// Mediated internet: the real server answers; the lab reads plain HTTP and (by default) HTTPS on the way.
final class MediatedHandler: LabConnectionHandler {
    private var probe: NWConnection?

    override func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) {
        self.conn = conn
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        let c = NWConnection(host: .ipv4(IPv4Address(IP.string(key.dst))!), port: NWEndpoint.Port(rawValue: key.dstPort)!, using: NWParameters(tls: nil, tcp: tcp))
        probe = c
        var answered = false
        c.stateUpdateHandler = { [weak self] s in
            guard let self, !answered else { return }
            switch s {
            case .ready: answered = true; ready(true)
            case .failed, .waiting:
                answered = true
                self.outcome = "unreachable"
                self.writeSummary()
                c.cancel()
                ready(false)
            default: break
            }
        }
        c.start(queue: stack.q)
    }

    override func decide(tls: Bool) {
        guard let probe else { return }
        if tls, stack.config.tls == .intercept, stack.tls != nil {
            let host = sni ?? IP.string(key.dst)
            if stack.tls!.refused.contains(host) {
                tlsState = "passthrough"
            } else {
                // A fresh TLS connection to the same server, with the name the program asked for.
                let opts = NWProtocolTLS.Options()
                if let sni { sec_protocol_options_set_tls_server_name(opts.securityProtocolOptions, sni) }
                sec_protocol_options_add_tls_application_protocol(opts.securityProtocolOptions, "http/1.1")
                // The program decides whom it trusts; the lab only notes a server whose certificate is not valid.
                sec_protocol_options_set_verify_block(opts.securityProtocolOptions, { [weak self] _, trust, done in
                    let ok = SecTrustEvaluateWithError(sec_trust_copy_ref(trust).takeRetainedValue(), nil)
                    if !ok, let self { self.stack.q.async { self.stack.log.write("tls", self.base.merging(["outcome": "serverCertificateInvalid"]) { a, _ in a }) } }
                    done(true)
                }, stack.q)
                let real = NWConnection(host: .ipv4(IPv4Address(IP.string(key.dst))!), port: NWEndpoint.Port(rawValue: key.dstPort)!,
                                        using: NWParameters(tls: opts, tcp: .init()))
                let b = NWBackend(real)
                real.stateUpdateHandler = { [weak self, weak b] s in
                    switch s {
                    case .ready: b?.startReading()
                    case .failed: self?.conn?.resetToGuest()
                    default: break
                    }
                }
                real.start(queue: stack.q)
                probe.cancel()
                self.probe = nil
                startBridge(backend: b, host: host)
                return
            }
        } else if tls {
            tlsState = "passthrough"
        }
        if !tls, HTTPSniffer.looksLikeHTTP(first) { http = HTTPExchangeLog(log: stack.log, base: base) }
        let b = NWBackend(probe)
        wire(b)
        b.startReading()
        flushFirst()
    }

    override func abort() {
        probe?.cancel()
        super.abort()
    }
}

/// Fake internet: every server "exists"; web requests get believable answers, everything else is only listened to.
final class FakeServerHandler: LabConnectionHandler {
    override init(stack: LabStack, key: TCPKey, name: String?) { super.init(stack: stack, key: key, name: name) }

    override func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) {
        self.conn = conn
        stack.q.asyncAfter(deadline: .now() + Double.random(in: 0.015...0.045)) { ready(true) }
    }

    override func decide(tls: Bool) {
        if tls, stack.tls != nil {
            startBridge(backend: FakeBackend(), host: sni ?? IP.string(key.dst))
            return
        }
        if HTTPSniffer.looksLikeHTTP(first) {
            http = HTTPExchangeLog(log: stack.log, base: base)
            wire(FakeBackend())
        } else {
            wire(SilentBackend())
        }
        flushFirst()
    }
}

/// A plain pipe to a fixed address (the router's DNS over TCP).
final class RelayHandler: LabFlowHandler {
    unowned let stack: LabStack
    private let c: NWConnection
    private let b: NWBackend
    private weak var conn: TCPConn?
    var backlog: Int { b.backlog }

    init(stack: LabStack, host: NWEndpoint.Host, port: UInt16, logFields: [String: Any], quiet: Bool) {
        self.stack = stack
        c = NWConnection(host: host, port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        b = NWBackend(c)
    }
    func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) {
        self.conn = conn
        b.onData = { [weak self] d in self?.conn?.sendToGuest(d) }
        b.onClose = { [weak self] in self?.conn?.finishToGuest() }
        b.onDrain = { [weak self] in self?.conn?.windowOpened() }
        var answered = false
        c.stateUpdateHandler = { [weak self] s in
            guard let self, !answered else { return }
            if case .ready = s { answered = true; self.b.startReading(); ready(true) }
            if case .failed = s { answered = true; ready(false) }
        }
        c.start(queue: stack.q)
    }
    func guestData(_ d: Bytes) { b.send(d) }
    func guestClosed() { b.finish() }
    func abort() { c.cancel() }
}

/// The router's little web server during the one-time setup: hands the lab Mac its setup script and files.
final class RouterWebHandler: LabFlowHandler {
    unowned let stack: LabStack
    private weak var conn: TCPConn?
    private let sniffer = HTTPSniffer(request: true)
    let backlog = 0

    init(stack: LabStack) {
        self.stack = stack
        sniffer.onHead = { [weak self] h in self?.answer(h) }
    }
    func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) { self.conn = conn; ready(true) }
    func guestData(_ b: Bytes) { sniffer.feed(b) }
    func guestClosed() { conn?.finishToGuest() }
    func abort() {}

    private func answer(_ h: HTTPSniffer.Head) {
        let parts = h.first.split(separator: " ")
        let path = parts.count > 1 ? String(parts[1]) : "/"
        stack.onRouterRequest?(path)
        if path == "/clock", stack.agentSink != nil {
            // For the detailed recorder: how far the clock was moved and the time it should show.
            let off = Int(stack.config.timeOffset), t = Int(Date().timeIntervalSince1970 + stack.config.timeOffset)
            let d = Bytes("\(off) \(t)".utf8)
            conn?.sendToGuest(Bytes("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(d.count)\r\nConnection: close\r\n\r\n".utf8) + d)
        } else if let d = stack.routerFiles[path] {
            conn?.sendToGuest(Bytes("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(d.count)\r\nConnection: close\r\n\r\n".utf8) + Bytes(d))
        } else {
            conn?.sendToGuest(Bytes("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
        }
        conn?.finishToGuest()
    }
}

/// The detailed mode's recorder: whatever it sends to the router is appended to the run's `agent.log` (never answered).
final class AgentSinkHandler: LabFlowHandler {
    let sink: FileHandle
    let backlog = 0
    private var written = 0
    static let limit = 400 << 20
    init(sink: FileHandle) { self.sink = sink }
    func open(_ conn: TCPConn, ready: @escaping (Bool) -> Void) { ready(true) }
    func guestData(_ b: Bytes) {
        guard written < Self.limit else { return }
        written += b.count
        sink.write(Data(b))
    }
    func guestClosed() {}
    func abort() {}
}
