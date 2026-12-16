import Foundation
import Network
import Security

/// Reading HTTPS in the middle: the lab has its own root certificate (trusted inside the lab Mac only) and makes a
/// certificate for each server name on the fly with macOS's own `openssl`. The guest's TLS is ended by a small local
/// TLS server (Network framework, so the guest meets a modern, ordinary TLS stack) reached over loopback.
final class LabTLS {
    let dir: URL
    let caCert: URL, caKey: URL, leafKey: URL
    private let work = DispatchQueue(label: "io.watchtower.lab.tls")
    private let q: DispatchQueue
    private var identities: [String: sec_identity_t] = [:]
    private var listeners: [String: NWListener] = [:]
    private var listenerPorts: [String: UInt16] = [:]
    private var waitingForListener: [String: [(UInt16?) -> Void]] = [:]
    private var pending: [UInt16: (NWConnection) -> Void] = [:]
    private var orphans: [UInt16: NWConnection] = [:]
    /// Names whose programs refused our certificate (pinning): later connections are passed through unread.
    var refused: Set<String> = []
    /// Apple's own servers that refused it are remembered for every later run (macOS pins them: Gatekeeper's online
    /// check, push, iCloud). Only Apple's domains, so a program cannot put its own server on the list.
    private var pinnedFile: URL { dir.appendingPathComponent("apple-pinned.txt") }
    static let appleDomains = ["apple.com", "icloud.com", "apple-cloudkit.com", "mzstatic.com", "cdn-apple.com", "aaplimg.com",
                               "apple-dns.net", "icloud-content.com", "apple.news", "itunes.com"]
    static func isApple(_ host: String) -> Bool {
        let h = host.lowercased()
        return appleDomains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    func noteRefused(_ host: String) {
        refused.insert(host)
        guard Self.isApple(host) else { return }
        let known = Set(((try? String(contentsOf: pinnedFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init))
        guard !known.contains(host) else { return }
        try? (known.union([host]).sorted().joined(separator: "\n") + "\n").write(to: pinnedFile, atomically: true, encoding: .utf8)
    }

    init(dir: URL, queue: DispatchQueue) throws {
        self.dir = dir; q = queue
        caCert = dir.appendingPathComponent("ca.pem"); caKey = dir.appendingPathComponent("ca.key"); leafKey = dir.appendingPathComponent("leaf.key")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: caCert.path) { try Self.makeCA(dir: dir) }
        let pinned = ((try? String(contentsOf: pinnedFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        refused = Set(pinned.filter(Self.isApple))
    }

    /// The root certificate (made once per lab; the guest trusts it, nothing else does).
    static func makeCA(dir: URL) throws {
        let key = dir.appendingPathComponent("ca.key").path, cert = dir.appendingPathComponent("ca.pem").path
        try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key])
        try openssl(["req", "-x509", "-new", "-key", key, "-sha256", "-days", "3650", "-set_serial", String(UInt32.random(in: 1_000_000...UInt32.max)),
                     "-subj", "/C=TR/O=Home Network/CN=Home Network Root CA",
                     "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign", "-out", cert])
        try openssl(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", dir.appendingPathComponent("leaf.key").path])
        chmod(key, 0o600)
    }

    @discardableResult
    static func openssl(_ args: [String], input: Data? = nil) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let inp = Pipe()
        p.standardInput = inp
        try p.run()
        if let input { inp.fileHandleForWriting.write(input) }
        try? inp.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "openssl", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(decoding: e, as: UTF8.self)])
        }
        return data
    }

    /// A certificate + key for `host` (a name or an IP address), as an in-memory identity.
    private func makeIdentity(_ host: String) throws -> sec_identity_t {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wtlab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let isIP = IP.parse(host) != nil
        let ext = tmp.appendingPathComponent("ext.cnf")
        try "basicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=\(isIP ? "IP" : "DNS"):\(host)\n"
            .write(to: ext, atomically: true, encoding: .utf8)
        let csr = tmp.appendingPathComponent("c.csr").path, pem = tmp.appendingPathComponent("c.pem").path, p12 = tmp.appendingPathComponent("c.p12").path
        let cn = String(host.prefix(64))
        try Self.openssl(["req", "-new", "-key", leafKey.path, "-subj", "/CN=\(cn)", "-out", csr])
        try Self.openssl(["x509", "-req", "-in", csr, "-CA", caCert.path, "-CAkey", caKey.path, "-set_serial", String(UInt64.random(in: 1...UInt64(Int64.max))),
                          "-days", "397", "-sha256", "-extfile", ext.path, "-out", pem])
        try Self.openssl(["pkcs12", "-export", "-inkey", leafKey.path, "-in", pem, "-certfile", caCert.path, "-passout", "pass:lab",
                          "-certpbe", "PBE-SHA1-3DES", "-keypbe", "PBE-SHA1-3DES", "-macalg", "sha1", "-out", p12])
        let data = try Data(contentsOf: URL(fileURLWithPath: p12))
        var items: CFArray?
        let opts: [String: Any] = [kSecImportExportPassphrase as String: "lab", kSecImportToMemoryOnly as String: true]
        let st = SecPKCS12Import(data as CFData, opts as CFDictionary, &items)
        guard st == errSecSuccess, let arr = items as? [[String: Any]], let first = arr.first,
              let idRef = first[kSecImportItemIdentity as String] else { throw NSError(domain: "pkcs12", code: Int(st)) }
        let identity = idRef as! SecIdentity
        guard let sid = sec_identity_create(identity) else { throw NSError(domain: "sec_identity", code: 0) }
        return sid
    }

    /// Port of the local TLS server for `host` (made on first use). Calls back on the lab's network queue.
    func serverPort(for host: String, _ done: @escaping (UInt16?) -> Void) {
        if let p = listenerPorts[host] { done(p); return }
        if waitingForListener[host] != nil { waitingForListener[host]!.append(done); return }
        waitingForListener[host] = [done]
        work.async {
            let identity: sec_identity_t?
            do { identity = try self.makeIdentity(host) } catch {
                NSLog("lab tls: certificate for %@ failed: %@", host, error.localizedDescription)
                identity = nil
            }
            self.q.async { self.startListener(host, identity) }
        }
    }

    private func startListener(_ host: String, _ identity: sec_identity_t?) {
        let waiters = waitingForListener.removeValue(forKey: host) ?? []
        guard let identity else { waiters.forEach { $0(nil) }; return }
        identities[host] = identity
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let params = NWParameters(tls: tls, tcp: .init())
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { waiters.forEach { $0(nil) }; return }
        l.newConnectionHandler = { [weak self] c in self?.accepted(c) }
        var reported = false
        l.stateUpdateHandler = { [weak self] s in
            guard let self, !reported else { return }
            switch s {
            case .ready:
                reported = true
                let port = l.port?.rawValue
                if let port { self.listenerPorts[host] = port }
                waiters.forEach { $0(port) }
            case .failed:
                reported = true
                waiters.forEach { $0(nil) }
            default: break
            }
        }
        listeners[host] = l
        l.start(queue: q)
    }

    /// Self-test: the next accepted connection, whatever its port.
    var claimNext: ((NWConnection) -> Void)?

    private func accepted(_ c: NWConnection) {
        if let h = claimNext { claimNext = nil; h(c); return }
        guard case .hostPort(_, let port) = c.endpoint else { c.cancel(); return }
        if let h = pending.removeValue(forKey: port.rawValue) { h(c) } else { orphans[port.rawValue] = c }
    }

    /// The decrypted side for the loopback client whose local port is `port`.
    func claim(clientPort port: UInt16, _ handler: @escaping (NWConnection) -> Void) {
        if let c = orphans.removeValue(forKey: port) { handler(c) } else { pending[port] = handler }
    }

    func stop() { for l in listeners.values { l.cancel() } }
}

/// One guest TLS connection read in the middle: guest ⇄ (loopback) ⇄ our TLS server ⇄ plaintext ⇄ backend.
final class TLSBridge {
    private unowned let stack: LabStack
    private weak var conn: TCPConn?
    private let tls: LabTLS
    let host: String
    private var loop: NWConnection?
    private var plain: NWConnection?
    private var toLoop: [Bytes] = []
    private var loopReady = false
    private var plainReady = false
    private var toBackendBeforeReady: [Bytes] = []
    var backend: LabBackend
    let http: HTTPExchangeLog
    private(set) var handshakeDone = false
    var onRefused: () -> Void = {}
    var onFailed: () -> Void = {}
    private var closed = false

    init(stack: LabStack, conn: TCPConn, tls: LabTLS, host: String, backend: LabBackend, http: HTTPExchangeLog) {
        self.stack = stack; self.conn = conn; self.tls = tls; self.host = host; self.backend = backend; self.http = http
    }

    func start(firstBytes: Bytes) {
        toLoop.append(firstBytes)
        // The handshake is local (guest ↔ our loopback server) and takes milliseconds. A TLS 1.3 client that refuses
        // the certificate sends its alert encrypted and may keep the connection open: still no handshake after 8 s
        // means refused.
        stack.q.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.handshakeDone, !self.closed, !self.refusalSeen else { return }
            self.refusalSeen = true
            self.onRefused()
        }
        backend.onData = { [weak self] b in self?.toGuestPlain(b) }
        backend.onClose = { [weak self] in self?.plain?.send(content: nil, isComplete: true, completion: .idempotent) }
        tls.serverPort(for: host) { [weak self] port in
            guard let self, !self.closed else { return }
            guard let port else { self.onFailed(); return }
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            self.loop = c
            c.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                if case .ready = s {
                    self.loopReady = true
                    if case .hostPort(_, let lp)? = c.currentPath?.localEndpoint {
                        self.tls.claim(clientPort: lp.rawValue) { [weak self] p in self?.attach(p) }
                    }
                    let q = self.toLoop; self.toLoop = []
                    for b in q { c.send(content: Data(b), completion: .idempotent) }
                    self.readLoop()
                } else if case .failed = s { self.onFailed() }
            }
            c.start(queue: self.stack.q)
        }
    }

    /// TLS records from the guest.
    func guestBytes(_ b: Bytes) {
        if !handshakeDone, !refusalSeen { watchForAlert(b) }
        if loopReady, let loop { loop.send(content: Data(b), completion: .idempotent) } else { toLoop.append(b) }
    }

    /// Some programs answer a certificate they refuse with a TLS alert and keep the connection open (macOS's own
    /// Gatekeeper check does): an alert record from the guest before the handshake ended is a refusal too.
    private var handshakeRecords: Bytes = []
    private var refusalSeen = false
    private func watchForAlert(_ b: Bytes) {
        handshakeRecords += b
        var i = 0
        while i + 5 <= handshakeRecords.count {
            let type = handshakeRecords[i], len = Int(handshakeRecords[i + 3]) << 8 | Int(handshakeRecords[i + 4])
            if type == 0x15 {
                refusalSeen = true
                handshakeRecords = []
                onRefused()
                return
            }
            guard i + 5 + len <= handshakeRecords.count else { break }
            i += 5 + len
        }
        handshakeRecords.removeFirst(i)
        if handshakeRecords.count > 65_536 { handshakeRecords = [] }
    }

    func guestClosed() { loop?.send(content: nil, isComplete: true, completion: .idempotent) }

    private func readLoop() {
        loop?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            if let d, !d.isEmpty { self.conn?.sendToGuest(Bytes(d)) }
            if done || err != nil { self.conn?.finishToGuest(); return }
            self.readLoop()
        }
    }

    private func attach(_ p: NWConnection) {
        plain = p
        p.stateUpdateHandler = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready:
                self.handshakeDone = true
                self.plainReady = true
                let q = self.toBackendBeforeReady; self.toBackendBeforeReady = []
                for b in q { self.backend.send(b) }
                self.readPlain()
            case .failed:
                if !self.handshakeDone, !self.refusalSeen { self.refusalSeen = true; self.onRefused() }
            default: break
            }
        }
        p.start(queue: stack.q)
    }

    private func readPlain() {
        plain?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, done, err in
            guard let self else { return }
            if let d, !d.isEmpty {
                let b = Bytes(d)
                self.http.requests.feed(b)
                self.backend.send(b)
            }
            if done || err != nil { self.backend.finish(); return }
            self.readPlain()
        }
    }

    private func toGuestPlain(_ b: Bytes) {
        http.responses.feed(b)
        plain?.send(content: Data(b), completion: .idempotent)
    }

    func close() {
        closed = true
        loop?.cancel(); plain?.cancel(); backend.close()
        http.finish()
    }
}
