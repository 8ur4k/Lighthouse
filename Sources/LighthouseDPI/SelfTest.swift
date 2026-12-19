import Foundation
import CPcap
import Darwin
import LighthouseKit

/// `LighthouseDPI --selftest`: checks the parsers, the techniques, the checksums, the pf rule syntax and the private
/// TCP_INFO layout. Needs no root.
enum SelfTest {
    private static var failures = 0

    private static func check(_ ok: Bool, _ name: String) {
        print((ok ? "ok   " : "FAIL ") + name)
        if !ok { failures += 1 }
    }

    static func run() -> Bool {
        failures = 0
        tls()
        http()
        checksums()
        dns()
        config()
        rules()
        tcpInfo()
        print(failures == 0 ? "selftest passed" : "selftest FAILED (\(failures))")
        return failures == 0
    }

    // MARK: TLS

    private static func records(_ b: [UInt8]) -> [[UInt8]]? {
        var out: [[UInt8]] = []
        var p = 0
        while p < b.count {
            guard p + 5 <= b.count, b[p] == 0x16 else { return nil }
            let len = Int(b[p + 3]) << 8 | Int(b[p + 4])
            guard p + 5 + len <= b.count else { return nil }
            out.append(Array(b[(p + 5)..<(p + 5 + len)]))
            p += 5 + len
        }
        return out
    }

    private static func tls() {
        let hello = FakeHello.make(host: "discord.com")
        check(TLSHello.isClientHello(hello), "fake hello is a ClientHello")
        let sni = TLSHello.serverName(hello)
        check(sni.flatMap { TLSHello.hostString(hello, $0) } == "discord.com", "server name parsed")
        check(TLSHello.firstRecordLength(hello) == hello.count, "record length")
        check(!TLSHello.isClientHello(Array(hello.prefix(40))), "incomplete hello is not complete")

        var o = DesyncOptions()
        o.splitTLS = true
        var plan = Desync.planTLS(hello, o)
        check(plan.segments.flatMap { $0.bytes } == hello, "split keeps the bytes")
        check(plan.segments.count == 3 && plan.segments[0].bytes.count == 1, "split: 1 byte, then a cut in the name")
        if let s = sni {
            let cut = plan.segments[0].bytes.count + plan.segments[1].bytes.count
            check(cut > s.offset && cut < s.offset + s.length, "second cut inside the server name")
        }
        check(plan.host == "discord.com" && plan.method == ["split"], "split plan host and method")

        o.tlsRecordSplit = true
        plan = Desync.planTLS(hello, o)
        let joined = plan.segments.flatMap { $0.bytes }
        if let recs = records(joined), recs.count == 2 {
            check(recs[0] + recs[1] == Array(hello[5...]), "record split keeps the handshake")
            check(recs[0].count > 1 && recs[1].count > 1, "both records carry data")
        } else {
            check(false, "record split makes two records")
        }
        check(plan.method == ["tlsrec", "split"], "record split method")

        o.disorder = true
        plan = Desync.planTLS(hello, o)
        check(plan.segments.first?.lowTTL == true && plan.segments.dropFirst().allSatisfy { !$0.lowTTL }, "disorder marks the first segment")

        let other: [UInt8] = [0x17, 3, 3, 0, 5, 1, 2, 3, 4, 5]
        plan = Desync.planTLS(other, o)
        check(plan.segments.count == 1 && plan.method.isEmpty, "non-hello data passes untouched")

        let noSNI = FakeHello.make(host: "x").enumerated().map { $0.element }
        check(TLSHello.isClientHello(noSNI), "short-name hello still parses")
    }

    // MARK: HTTP

    private static func http() {
        let req = Array("GET /path HTTP/1.1\r\nHost: example.com\r\nUser-Agent: test\r\n\r\n".utf8)
        check(Desync.hostHeader(req)?.host == "example.com", "Host header parsed")
        var o = DesyncOptions()
        o.splitHTTP = true
        var plan = Desync.planHTTP(req, o)
        check(plan.segments.flatMap { $0.bytes } == req, "HTTP split keeps the bytes")
        check(plan.segments.count == 3 && plan.segments[0].bytes.count == 2, "HTTP split: method and host")
        o.httpHostTricks = true
        plan = Desync.planHTTP(req, o)
        let text = String(decoding: plan.segments.flatMap { $0.bytes }, as: UTF8.self)
        check(text.contains("\r\nhoSt:example.com\r\n") && text.utf8.count == req.count - 1, "Host header rewritten")
        check(Desync.hostHeader(Array("POST / HTTP/1.1\r\nX: y\r\n\r\nHost: a.b".utf8)) == nil, "Host after the head ignored")
        check(!Desync.looksLikeHTTP([0x16, 3, 1]), "TLS is not HTTP")
    }

    // MARK: Checksums

    private static func checksums() {
        let src = SockAddr(family: AF_INET, ip: [192, 168, 1, 10], port: 50_000)
        let dst = SockAddr(family: AF_INET, ip: [1, 1, 1, 1], port: 443)
        let seg = RawInjector.tcpSegment(src: src, dst: dst, seq: 0x1234_5678, ack: 0x9abc_def0, payload: Array("hello".utf8))
        check(RawInjector.checksum(pseudo: RawInjector.pseudoHeader(src: src, dst: dst, length: seg.count), seg) == 0xffff, "TCP checksum (IPv4)")
        let src6 = SockAddr(family: AF_INET6, ip: [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1], port: 50_001)
        let dst6 = SockAddr(family: AF_INET6, ip: [0x26, 0x06, 0x47, 0x00] + [UInt8](repeating: 0, count: 11) + [0x11], port: 443)
        let seg6 = RawInjector.tcpSegment(src: src6, dst: dst6, seq: 1, ack: 2, payload: [1, 2, 3])
        check(RawInjector.checksum(pseudo: RawInjector.pseudoHeader(src: src6, dst: dst6, length: seg6.count), seg6) == 0xffff, "TCP checksum (IPv6)")
        check(seg[13] == 0x18 && seg[12] == 0x50, "TCP flags and header length")
    }

    // MARK: DNS

    static func query(_ name: String, type: Int = 1, edns: Int? = nil) -> [UInt8] {
        var b: [UInt8] = [0xab, 0xcd, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, edns == nil ? 0 : 1]
        for label in name.split(separator: ".") {
            b.append(UInt8(label.utf8.count))
            b += Array(label.utf8)
        }
        b += [0, UInt8(type >> 8), UInt8(type & 0xff), 0, 1]
        if let edns { b += [0, 0, 41, UInt8(edns >> 8), UInt8(edns & 0xff), 0, 0, 0, 0, 0, 0] }
        return b
    }

    private static func dns() {
        let q = query("discord.com")
        let qq = DNSMessage.question(q)
        check(qq?.name == "discord.com" && qq?.type == 1 && qq?.end == q.count, "DNS question parsed")
        check(DNSMessage.udpLimit(q) == 512, "UDP limit without EDNS")
        check(DNSMessage.udpLimit(query("a.example", edns: 1232)) == 1232, "UDP limit from EDNS")
        var resp = q
        resp[2] |= 0x80
        resp += [UInt8](repeating: 0, count: 600)
        let t = DNSMessage.truncated(resp, query: q)
        check(t.count == q.count && t[2] & 0x02 != 0 && DNSMessage.isResponse(t), "truncated answer")
        let f = DNSMessage.servfail(q)
        check(DNSMessage.rcode(f) == 2 && DNSMessage.id(f) == 0xabcd && f.count == q.count, "SERVFAIL answer")
        let local = ["printer.local", "nas", "router.lan", "fritz.box", "1.68.168.192.in-addr.arpa", "5.0.0.10.in-addr.arpa",
                     "_dns.resolver.arpa", "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.ip6.arpa",
                     "0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.e.f.ip6.arpa"]
        let publicNames = ["discord.com", "www.youtube.com", "8.8.8.8.in-addr.arpa", "1.1.1.1.in-addr.arpa", "example.org."]
        check(local.allSatisfy(DNSMessage.isLocalName), "local names stay local")
        check(!publicNames.contains(where: DNSMessage.isLocalName), "public names go to DoH")
    }

    // MARK: Configuration

    private static func config() {
        let partial = JSONValue.parse(#"{"enabled":false,"fakeTTL":99,"fakeHost":"bad host!","excludedApps":[{"name":"A","path":"relative"},{"name":"B","path":"/Applications/B.app"}]}"#)
        let c = partial?.decode(DPIConfig.self)?.sanitized()
        check(c?.enabled == false && c?.startAtBoot == true && c?.splitTLS == true, "partial settings keep defaults")
        check(c?.fakeTTL == 32 && c?.fakeHost == "www.google.com", "settings are bounded")
        check(c?.excludedApps.map(\.path) == ["/Applications/B.app"], "app list cleaned")
        var d = DPIConfig()
        check(DPIPreset.detect(d) == .standard, "default is the standard preset")
        DPIPreset.strongest.apply(to: &d)
        check(DPIPreset.detect(d) == .strongest && d.fakeClientHello, "strongest preset")
        d.splitHTTP = false
        check(DPIPreset.detect(d) == .custom, "custom preset")
        let info = AppResolver.AppInfo(key: "/Applications/Safari.app", name: "Safari",
                                       candidates: ["/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking", "/Applications/Safari.app/Contents/MacOS/Safari", "/Applications/Safari.app"])
        check(AppResolver.matches(info, [DPIApp(name: "Safari", path: "/Applications/Safari.app")]), "per-app match (responsible app)")
        check(!AppResolver.matches(info, [DPIApp(name: "Saf", path: "/Applications/Saf")]), "per-app match needs a whole path component")

        // Revision 1 settings (no "revision" key): the old standard level gains the TLS record split, other choices stay.
        let old = JSONValue.parse(#"{"splitTLS":true,"tlsRecordSplit":false,"disorder":false,"fakeClientHello":false}"#)?.decode(DPIConfig.self)
        check(old?.revision == 1 && old?.migrated().tlsRecordSplit == true && old?.migrated().revision == DPIConfig.currentRevision,
              "old standard settings get the TLS record split")
        let custom = JSONValue.parse(#"{"splitTLS":true,"tlsRecordSplit":false,"disorder":true}"#)?.decode(DPIConfig.self)
        check(custom?.migrated().tlsRecordSplit == false, "a custom choice survives the update")
        check(DPIConfig().tlsRecordSplit && DPIConfig().autoFallback && DPIConfig().migrated() == DPIConfig(), "new settings need no update")
        let rev2 = JSONValue.parse(#"{"revision":2,"fakeClientHello":true,"fakeBadSeq":true,"fakeTTL":5}"#)?.decode(DPIConfig.self)
        check(rev2?.migrated().fakeBadSeq == false && rev2?.migrated().fakeAutoTTL == true && rev2?.migrated().fakeClientHello == true,
              "revision 2 fake gets the right sequence number and auto TTL")
        check(!DPIConfig().fakeBadSeq && DPIConfig().fakeAutoTTL, "fake defaults: right sequence number, measured TTL")

        // Fake TTL from the server's SYN-ACK: always below the routers on the way, none for a server next door.
        check(HopWatch.fakeTTL(observed: 52) == 9, "64 - 52 = 12 routers → TTL 9")
        check(HopWatch.fakeTTL(observed: 58) == 5, "6 routers → TTL 5")
        check(HopWatch.fakeTTL(observed: 116) == 9, "initial 128 recognised")
        check(HopWatch.fakeTTL(observed: 240) == 12, "initial 255 recognised")
        check(HopWatch.fakeTTL(observed: 63) == nil && HopWatch.fakeTTL(observed: 62) == nil, "no fake for a server one or two routers away")
        check((1...255).allSatisfy { o in HopWatch.fakeTTL(observed: o).map { t in
            t < (o <= 64 ? 64 : o <= 128 ? 128 : 255) - o } ?? true }, "a fake never reaches the server")
        let trace = """
        traceroute to 1.1.1.1 (1.1.1.1), 12 hops max, 40 byte packets
         1  192.168.68.1  3.1 ms
         2  192.168.1.1  4.0 ms
         3  10.25.128.1  8.2 ms
         4  *
         5  100.70.1.1  9.0 ms
         6  81.212.73.91  9.9 ms
        """
        check(HopWatch.firstPublicHop(trace) == 6, "operator edge: first public router after private, CGNAT and silent hops")
        check(HopWatch.firstPublicHop(" 1  *\n 2  *\n") == nil, "no answering router → no edge")
        check(!HopWatch.isPublic([172, 20, 1, 1]) && HopWatch.isPublic([172, 32, 1, 1]) && HopWatch.isPublic([81, 212, 73, 91]), "public address test")
        var prog = bpf_program()
        if let p = pcap_open_dead(DLT_EN10MB, 128) {
            check(pcap_compile(p, &prog, HopWatch.filter, 1, PCAP_NETMASK_UNKNOWN) == 0, "SYN-ACK capture filter compiles")
            pcap_freecode(&prog)
            pcap_close(p)
        } else {
            check(false, "SYN-ACK capture filter compiles")
        }

        // Techniques tried one after the other
        let std = DesyncOptions(DPIConfig())
        let blocked = RelayPolicy.strategies(base: std, kind: .tls, canFake: false, startStrong: true)
        check(blocked.count == 4 && blocked[0].tlsRecordSplit && !blocked[0].disorder && blocked[1].disorder
              && blocked[2].splitTLS && !blocked[2].isStrong(for: .tls) && !blocked[3].splitTLS,
              "blocked site: record split, out of order, TCP split only, plain")
        let other = RelayPolicy.strategies(base: std, kind: .tls, canFake: false, startStrong: false)
        check(other.count == 4 && other[0].splitTLS && !other[0].isStrong(for: .tls) && other[1].tlsRecordSplit && other[2].disorder
              && !other[3].splitTLS, "other site: TCP split first, then the strong techniques")
        check(RelayPolicy.strategies(base: std, kind: .tls, canFake: true, startStrong: true).contains { $0.fake }, "fake ClientHello tried as root")
        let every = RelayPolicy.strategies(base: std, kind: .tls, canFake: true, startStrong: false, fakeEverySite: true)
        check(every.count >= 2 && every[0].fake && every[0].fakeMeasuredOnly && !every[0].tlsRecordSplit && !every[0].disorder
              && every[1].same(as: std.light, for: .tls) && every.count > 3 && !every[2].splitTLS && !every[2].fake,
              "every site: measured fake first, then the TCP split, then no tricks")
        check(!RelayPolicy.strategies(base: std, kind: .tls, canFake: false, startStrong: false, fakeEverySite: true)[0].fake,
              "no every-site fake without root")
        check(RelayPolicy.strategies(base: std, kind: .tls, canFake: true, startStrong: true, fakeEverySite: true)[0].tlsRecordSplit,
              "blocked sites still start with the record split")
        check(DPIConfig().fakeEverySite, "every-site fake on by default")
        var splitOnly = std
        splitOnly.tlsRecordSplit = false
        let s2 = RelayPolicy.strategies(base: splitOnly, kind: .tls, canFake: false, startStrong: true)
        check(!s2[0].tlsRecordSplit && s2[1].tlsRecordSplit && s2[1].splitTLS, "a weaker choice falls back to the record split")
        let http = RelayPolicy.strategies(base: std, kind: .http, canFake: true, startStrong: true)
        check(http.count == 3 && http[1].httpHostTricks && !http[2].splitHTTP, "HTTP fallbacks: Host tricks, plain")

        // Which sites get the strong techniques
        let pol = RelayPolicy(DPIConfig())
        check(!pol.listsStrong("discord.com") && !pol.listsStrong("www.ziraatbank.com.tr"), "no built-in list: sites are listed by hand")
        var listed = DPIConfig()
        listed.strongHosts = ["discord.com"]
        check(listed.listsStrong("gateway.discord.com") && !listed.listsStrong("notdiscord.com"), "listed sites match whole name parts")
        var withUser = DPIConfig()
        withUser.strongHosts = ["https://Example.ORG/path", "*.site.com", "bad host", "site.com:443"]
        let wu = withUser.sanitized()
        check(wu.strongHosts == ["example.org", "site.com"], "user's site list cleaned")
        check(RelayPolicy(wu).listsStrong("www.example.org") && wu.listsStrong("site.com"), "user's site list matches subdomains")
        check(DPIConfig.siteName("discord.com:443") == "discord.com" && DPIConfig.siteName("http://a.b.c/x?y") == "a.b.c"
              && DPIConfig.siteName("localhost") == nil, "site names from addresses")
    }

    // MARK: pf

    private static func rules() {
        for (dns, quic) in [(Int?.some(18053), true), (nil, false)] {
            let text = PFManager.render(proxyPort: 18443, dnsPort: dns, blockQUIC: quic)
            let err = PFManager.check(text)
            check(err == nil, "pf rules parse (dns \(dns != nil), quic \(quic))" + (err.map { ": \($0)" } ?? ""))
        }
        let helperRules = """
        block return out quick on ! lo0 proto tcp from any port = 50123 to any
        block return out quick on ! lo0 proto tcp from any port = 61000 to any
        block drop in quick on ! lo0 proto tcp from any to any port = 50123
        block return out quick on ! lo0 proto udp from any port = 5353 to any
        """
        check(DPIService.blockedPorts(fromRules: helperRules) == [50123, 61000], "Lighthouse block rules parsed")
    }

    // MARK: TCP_INFO layout (sequence numbers for the fake packet)

    private static func tcpInfo() {
        guard let l = Sock.listenLoopback(family: AF_INET, port: 0) else { check(false, "TCP_INFO: listen"); return }
        defer { close(l) }
        BlockingIO.setBlocking(l)
        guard let addr = SockAddr.local(l) else { check(false, "TCP_INFO: address"); return }
        let c = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        defer { close(c) }
        guard BlockingIO.connect(c, to: addr, timeout: 2) else { check(false, "TCP_INFO: connect"); return }
        let s = accept(l, nil, nil)
        defer { close(s) }
        guard s >= 0 else { check(false, "TCP_INFO: accept"); return }
        BlockingIO.setBlocking(s)
        guard let before = RawInjector.tcpState(c), let peerBefore = RawInjector.tcpState(s) else {
            check(false, "TCP_INFO readable")
            return
        }
        check(before.state == 4, "TCP_INFO state is ESTABLISHED")
        let payload = [UInt8](repeating: 7, count: 1000)
        _ = BlockingIO.writeAll(c, payload)
        _ = BlockingIO.readExact(s, 1000)
        usleep(20_000)
        guard let after = RawInjector.tcpState(c), let peerAfter = RawInjector.tcpState(s) else { check(false, "TCP_INFO readable"); return }
        check(after.sndNxt &- before.sndNxt == 1000, "TCP_INFO snd_nxt offset")
        check(peerAfter.rcvNxt &- peerBefore.rcvNxt == 1000 && after.sndNxt == peerAfter.rcvNxt, "TCP_INFO rcv_nxt offset")
        check(before.rcvNxt == peerBefore.sndNxt, "TCP_INFO sequence numbers agree")
    }
}
