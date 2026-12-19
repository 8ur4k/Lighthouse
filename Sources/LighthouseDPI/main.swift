import Foundation
import Darwin
import LighthouseKit

// Lighthouse DPI Bypass service (launchd daemon io.lighthouse.dpi, runs as root).
//   --version              print the control protocol version and exit
//   --selftest             parser / technique / pf syntax / TCP_INFO checks (no root needed)
//   --uid <uid>            the user whose Lighthouse app may control the service (set by the installer)
//   --probe                self-check child: opens one HTTPS connection as an ordinary user
//   --test-proxy <port>    unprivileged test relay that routes by the TLS server name / HTTP Host
//                          [--notlsrec] [--disorder] [--fake] [--nosplit] [--hosttricks] [--noauto]
//                          [--strongall] [--strong HOST]...
//                          (zsh: pass flags as separate words, e.g. ${=flags})
//   --test-dns <port>      unprivileged DNS-over-HTTPS forwarder [--provider cloudflare|google|quad9|adguard|yandex]
//   --bench-scan           time one scan of the process socket tables

signal(SIGPIPE, SIG_IGN)

var allowedUID: uid_t?
var testProxyPort: Int?
var testDNSPort: Int?
var testConfig = DPIConfig()
var unknownArgs: [String] = []
var args = CommandLine.arguments.dropFirst().makeIterator()
while let arg = args.next() {
    switch arg {
    case "--version":
        print(DPI.version)
        exit(0)
    case "--build":
        print(DPI.serviceBuild)
        exit(0)
    case "--selftest":
        Log.toFile = false
        exit(SelfTest.run() ? 0 : 1)
    case "--probe":
        exit(Probe.runChild())
    case "--uid":
        if let v = args.next(), let u = UInt32(v) { allowedUID = u }
    case "--test-proxy":
        testProxyPort = args.next().flatMap { Int($0) } ?? DPI.defaultProxyPort
    case "--test-dns":
        testDNSPort = args.next().flatMap { Int($0) } ?? DPI.defaultDNSPort
    case "--tlsrec": testConfig.tlsRecordSplit = true
    case "--notlsrec": testConfig.tlsRecordSplit = false
    case "--noauto": testConfig.autoFallback = false
    case "--strongall": testConfig.strongForAll = true
    case "--strong": if let v = args.next() { testConfig.strongHosts.append(v) }
    case "--disorder": testConfig.disorder = true
    case "--fake": testConfig.fakeClientHello = true
    case "--fakettl": if let v = args.next(), let n = Int(v) { testConfig.fakeTTL = n; testConfig.fakeAutoTTL = false }
    case "--fakebadseq": testConfig.fakeBadSeq = true
    case "--nosplit": testConfig.splitTLS = false; testConfig.splitHTTP = false
    case "--hosttricks": testConfig.httpHostTricks = true
    case "--provider":
        if let v = args.next(), let p = DPIDNSProvider(rawValue: v) { testConfig.dnsProvider = p }
    case "--bench-scan":
        let t0 = Date()
        var n = 0
        for pid in ProcKit.allPids() { n += AppResolver.tcpSockets(of: pid).count }
        print("scanned \(ProcKit.allPids().count) processes, \(n) TCP sockets in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        exit(0)
    default:
        unknownArgs.append(arg)
    }
}
if !unknownArgs.isEmpty && (testProxyPort != nil || testDNSPort != nil) {
    // A test must not quietly run with other settings than asked for (e.g. zsh passing "--a --b" as one word).
    FileHandle.standardError.write(Data("unknown arguments: \(unknownArgs.joined(separator: " | "))\n".utf8))
    exit(2)
}

raiseFileLimit()

if testProxyPort != nil || testDNSPort != nil {
    // Test mode: no pf, no root, everything on 127.0.0.1.
    Log.toFile = false
    Log.toStderr = true
    var relay: RelayEngine?
    var forwarder: DNSForwarder?
    if let p = testProxyPort {
        let r = RelayEngine(mode: .sniRouting, nat: nil, resolver: AppResolver())
        var pol = RelayPolicy(testConfig.sanitized())
        r.policy = pol
        guard let port = r.start(preferred: p, ipv6: false) else {
            print("cannot listen near 127.0.0.1:\(p)")
            exit(1)
        }
        print("test relay on 127.0.0.1:\(port) — e.g. curl --connect-to ::127.0.0.1:\(port) https://example.com/")
        relay = r
    }
    if let p = testDNSPort {
        let d = DNSForwarder(nat: nil)
        d.provider = testConfig.dnsProvider
        guard let port = d.start(preferred: p, ipv6: false) else {
            print("cannot listen near 127.0.0.1:\(p)")
            exit(1)
        }
        print("test DNS forwarder on 127.0.0.1:\(port) — e.g. dig @127.0.0.1 -p \(port) discord.com")
        forwarder = d
    }
    fflush(stdout)
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 2, repeating: 2)
    timer.setEventHandler {
        if let s = relay?.snapshot() {
            var line = "relay: active \(s.active) total \(s.total) desynced \(s.desynced) untouched \(s.untouched) failed \(s.failed) up \(s.bytesUp) down \(s.bytesDown) retries \(s.retries) wins \(s.retryWins) learned \(s.learnedHosts)"
            if s.fakeSent > 0 || s.fakeNear > 0 { line += " fake \(s.fakeSent) (auto \(s.fakeAuto), near \(s.fakeNear))" }
            if s.fakeErrors > 0 { line += " fakeErrors \(s.fakeErrors) (\(s.lastFakeError ?? ""))" }
            print(line)
            for e in s.recent.suffix(3) { print("  \(e.host) [\(e.method)] \(e.app)") }
        }
        if let d = forwarder?.snapshot() {
            print("dns: queries \(d.queries) doh \(d.viaDoH) original \(d.viaOriginal) fallbacks \(d.fallbacks) failures \(d.failures) avg \(Int(d.avgMs)) ms ok \(String(describing: d.dohOK)) \(d.lastError ?? "")")
        }
        fflush(stdout)
    }
    timer.resume()
    dispatchMain()
}

guard getuid() == 0 else {
    FileHandle.standardError.write(Data("LighthouseDPI must run as root (installed by Lighthouse as a launchd daemon). Use --selftest or --test-proxy for tests.\n".utf8))
    exit(1)
}

let service = DPIService(allowedUID: allowedUID ?? consoleUID())
if service.start() == .exitQuietly {
    Log.flush()
    exit(0)
}

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        Log.write("signal \(sig): stopping")
        service.shutdown()
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

dispatchMain()
