import Foundation

/// Identifiers and locations of the DPI bypass service (`io.watchtower.dpi`), a root launchd daemon that is installed,
/// disabled and removed on its own: it keeps working (and starts at boot) whether or not the Watchtower app runs.
public enum DPI {
    public static let label = "io.watchtower.dpi"
    /// Control protocol version. The app shows an older installed service as "outdated" (update needs the admin prompt).
    public static let version = 1
    /// Build of the service code. Raise it whenever the service changes: the app then offers "Update" for an older
    /// installed service (same protocol, so nothing breaks until the user updates).
    public static let serviceBuild = 5

    public static let installPath = "/Library/PrivilegedHelperTools/io.watchtower.dpi"
    public static let plistPath = "/Library/LaunchDaemons/io.watchtower.dpi.plist"
    public static let socketDir = "/var/run/io.watchtower.dpi"
    public static let socketPath = "/var/run/io.watchtower.dpi/control.sock"
    public static let stateDir = "/Library/Application Support/Watchtower DPI"
    /// Present while the service is switched off with "Disable" (files kept, launchd job disabled).
    public static let disabledMarker = "/Library/Application Support/Watchtower DPI/service-disabled"
    public static let logPath = "/Library/Logs/Watchtower/dpi.log"
    /// launchd's StandardErrorPath for the daemon (crash messages).
    public static let stderrPath = "/Library/Logs/Watchtower/dpi.stderr.log"

    /// pf anchor of the service, next to the helper's `com.apple/250.Watchtower` (evaluated after it, so the helper's
    /// per-app block rules still win).
    public static let pfAnchor = "com.apple/251.WatchtowerDPI"
    /// `host` is `domain` or one of its subdomains.
    public static func domainMatches(_ host: String, _ domain: String) -> Bool {
        host == domain || (host.hasSuffix(domain) && host.utf8.count > domain.utf8.count
                           && host.utf8[host.utf8.index(host.utf8.endIndex, offsetBy: -domain.utf8.count - 1)] == UInt8(ascii: "."))
    }

    public static let defaultProxyPort = 18443
    public static let defaultDNSPort = 18053
}

/// An application chosen in the per-app list: an .app bundle or an executable path. A connection belongs to it when the
/// process (or the app responsible for it, e.g. Safari for its WebKit networking process) lives at or inside `path`.
public struct DPIApp: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var path: String
    public var id: String { path }
    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum DPIScope: String, Codable, Sendable, CaseIterable {
    /// Every app on the Mac, except the ones in `excludedApps`.
    case all
    /// Only the apps in `includedApps`; everything else passes untouched.
    case selected
}

/// DNS-over-HTTPS resolvers, addressed by IP so no plain DNS lookup is needed to reach them.
public enum DPIDNSProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case cloudflare, google, quad9, adguard, yandex
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cloudflare: return "Cloudflare (1.1.1.1)"
        case .google: return "Google (8.8.8.8)"
        case .quad9: return "Quad9 (9.9.9.9)"
        case .adguard: return String(localized: "AdGuard (ad blocking)")
        case .yandex: return "Yandex (77.88.8.8)"
        }
    }
    public var urls: [String] {
        switch self {
        case .cloudflare: return ["https://1.1.1.1/dns-query", "https://1.0.0.1/dns-query"]
        case .google: return ["https://8.8.8.8/dns-query", "https://8.8.4.4/dns-query"]
        case .quad9: return ["https://9.9.9.9/dns-query", "https://149.112.112.112/dns-query"]
        case .adguard: return ["https://94.140.14.14/dns-query", "https://94.140.15.15/dns-query"]
        case .yandex: return ["https://77.88.8.8/dns-query", "https://77.88.8.1/dns-query"]
        }
    }
}

/// Everything the user can change. Unknown or missing keys fall back to the defaults, so older and newer app and
/// service builds can exchange it.
public struct DPIConfig: Codable, Equatable, Sendable {
    /// The main switch.
    public var enabled = true
    /// At every boot the bypass switches itself on (true) or stays off until turned on (false).
    public var startAtBoot = true
    public var scope: DPIScope = .all
    public var excludedApps: [DPIApp] = []
    public var includedApps: [DPIApp] = []

    // HTTPS (TLS ClientHello)
    /// Send the ClientHello in several TCP segments: the first byte alone, then a cut inside the server name (SNI).
    public var splitTLS = true
    /// Also cut the ClientHello into two TLS records at the server name. Censors that reassemble TCP streams (Türk
    /// Telekom, 2026) still miss a handshake split over records, so this is part of the standard level.
    public var tlsRecordSplit = true
    /// Send the first segment with TTL 1 so it is lost on the way and arrives last (retransmitted): out of order.
    public var disorder = false
    /// Before the real ClientHello, send a fake one for `fakeHost` that dies before reaching the server (SNI spoofing).
    public var fakeClientHello = false
    public var fakeHost = "www.google.com"
    /// Work out the fake packet's TTL per server from the distance its SYN-ACK came from (`fakeTTL` is then only used
    /// when that distance is unknown, e.g. inside a VPN).
    public var fakeAutoTTL = true
    /// TTL of the fake packet: high enough to pass the censor's equipment, too low to reach the server.
    public var fakeTTL = 5
    /// Give the fake packet an out-of-window sequence number as well, so a server it reaches still discards it. Censors
    /// that follow the sequence numbers ignore such a fake (measured 2026-12: it did not get past Türk Telekom), so off.
    public var fakeBadSeq = false

    // HTTP (port 80)
    public var splitHTTP = true
    /// Write the Host header as "hoSt:" without the space (some filters only match the exact spelling).
    public var httpHostTricks = false

    /// When a site's server side dies before answering (reset, alert, silence), try the other techniques on a new
    /// connection, unseen by the app, and remember per site (for an hour) what worked.
    public var autoFallback = true

    /// Sites the user listed by hand for the strong techniques (TLS record split, disorder, configured fake). Every other
    /// site gets the TCP split and the measured fake (`fakeEverySite`), which no server notices: many bank, government and
    /// operator sites and Microsoft's sign-in refuse a ClientHello split into TLS records (measured 2026-12: Ziraat,
    /// Is Bankasi, e-Devlet, Turkcell… reset it, login.live.com never answers). There is no built-in list and nothing is
    /// added automatically (a guess from resets also caught ordinary servers, e.g. bilge.gov.tr).
    public var strongHosts: [String] = []
    /// Strong techniques for every site (the auto fallback then rescues the sites that refuse them, a little slower).
    public var strongForAll = false
    /// Send the fake ClientHello (auto TTL) to every site, first try: a blocked site then opens at once, before the
    /// censor has reset anything. Only where the operator's edge was measured on a physical interface (never inside a
    /// VPN, never with a guessed TTL); a server that refuses it gets the plain TCP split on the next try.
    /// Measured 2026-12 (Türk Telekom): blocked site opened on first try, 69 of 70 ordinary sites unaffected.
    public var fakeEverySite = true

    /// Refuse QUIC (HTTP/3 over UDP 443) so browsers fall back to TCP, where the tricks above apply.
    public var blockQUIC = true
    /// Answer the Mac's DNS queries through DNS-over-HTTPS (blocks by forged DNS answers stop working).
    public var secureDNS = true
    public var dnsProvider: DPIDNSProvider = .cloudflare

    /// Format of the saved settings; older ones are brought up to date by `migrated()`.
    public var revision = DPIConfig.currentRevision
    public static let currentRevision = 3

    public init() {}

    private enum K: String, CodingKey {
        case enabled, startAtBoot, scope, excludedApps, includedApps, splitTLS, tlsRecordSplit, disorder, fakeClientHello,
             fakeHost, fakeAutoTTL, fakeTTL, fakeBadSeq, splitHTTP, httpHostTricks, autoFallback, strongHosts, strongForAll, fakeEverySite, blockQUIC, secureDNS,
             dnsProvider, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let d = DPIConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled
        startAtBoot = (try? c.decodeIfPresent(Bool.self, forKey: .startAtBoot)) ?? d.startAtBoot
        scope = (try? c.decodeIfPresent(DPIScope.self, forKey: .scope)) ?? d.scope
        excludedApps = (try? c.decodeIfPresent([DPIApp].self, forKey: .excludedApps)) ?? d.excludedApps
        includedApps = (try? c.decodeIfPresent([DPIApp].self, forKey: .includedApps)) ?? d.includedApps
        splitTLS = (try? c.decodeIfPresent(Bool.self, forKey: .splitTLS)) ?? d.splitTLS
        tlsRecordSplit = (try? c.decodeIfPresent(Bool.self, forKey: .tlsRecordSplit)) ?? d.tlsRecordSplit
        disorder = (try? c.decodeIfPresent(Bool.self, forKey: .disorder)) ?? d.disorder
        fakeClientHello = (try? c.decodeIfPresent(Bool.self, forKey: .fakeClientHello)) ?? d.fakeClientHello
        fakeHost = (try? c.decodeIfPresent(String.self, forKey: .fakeHost)) ?? d.fakeHost
        fakeAutoTTL = (try? c.decodeIfPresent(Bool.self, forKey: .fakeAutoTTL)) ?? d.fakeAutoTTL
        fakeTTL = (try? c.decodeIfPresent(Int.self, forKey: .fakeTTL)) ?? d.fakeTTL
        fakeBadSeq = (try? c.decodeIfPresent(Bool.self, forKey: .fakeBadSeq)) ?? d.fakeBadSeq
        splitHTTP = (try? c.decodeIfPresent(Bool.self, forKey: .splitHTTP)) ?? d.splitHTTP
        httpHostTricks = (try? c.decodeIfPresent(Bool.self, forKey: .httpHostTricks)) ?? d.httpHostTricks
        autoFallback = (try? c.decodeIfPresent(Bool.self, forKey: .autoFallback)) ?? d.autoFallback
        strongHosts = (try? c.decodeIfPresent([String].self, forKey: .strongHosts)) ?? d.strongHosts
        strongForAll = (try? c.decodeIfPresent(Bool.self, forKey: .strongForAll)) ?? d.strongForAll
        fakeEverySite = (try? c.decodeIfPresent(Bool.self, forKey: .fakeEverySite)) ?? d.fakeEverySite
        // Settings written before revisions existed are revision 1.
        revision = (try? c.decodeIfPresent(Int.self, forKey: .revision)) ?? 1
        blockQUIC = (try? c.decodeIfPresent(Bool.self, forKey: .blockQUIC)) ?? d.blockQUIC
        secureDNS = (try? c.decodeIfPresent(Bool.self, forKey: .secureDNS)) ?? d.secureDNS
        dnsProvider = (try? c.decodeIfPresent(DPIDNSProvider.self, forKey: .dnsProvider)) ?? d.dnsProvider
    }

    /// Settings saved by an older build, brought to the current defaults where the user had not chosen otherwise.
    public func migrated() -> DPIConfig {
        var c = self
        if c.revision < 2 {
            // Revision 1's "Standard" level only cut the ClientHello into TCP segments, which censors that reassemble
            // TCP streams see through (Discord and Roblox stayed blocked on Türk Telekom); it now splits the TLS record.
            if c.splitTLS && !c.tlsRecordSplit && !c.disorder && !c.fakeClientHello { c.tlsRecordSplit = true }
        }
        if c.revision < 3 {
            // Revision 2 gave the fake ClientHello a stale sequence number by default, which censors that follow the
            // sequence numbers ignore; the fake now carries the right one and a TTL measured per server.
            c.fakeBadSeq = false
            c.fakeAutoTTL = true
        }
        c.revision = DPIConfig.currentRevision
        return c
    }

    /// Bounds every value, so a damaged file or a hostile client cannot make the service misbehave.
    public func sanitized() -> DPIConfig {
        var c = self
        c.fakeTTL = max(1, min(c.fakeTTL, 32))
        let host = c.fakeHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        c.fakeHost = DPIConfig.isPlainHostname(host) ? host : DPIConfig().fakeHost
        func clean(_ list: [DPIApp]) -> [DPIApp] {
            var seen = Set<String>()
            return list.prefix(500).compactMap { a in
                let p = a.path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard p.hasPrefix("/"), p.count > 1, p.count < 1024, !p.contains("/../"), seen.insert(p).inserted else { return nil }
                return DPIApp(name: String(a.name.prefix(120)), path: p)
            }
        }
        c.excludedApps = clean(c.excludedApps)
        c.includedApps = clean(c.includedApps)
        var seenHosts = Set<String>()
        c.strongHosts = c.strongHosts.prefix(500).compactMap { DPIConfig.siteName($0) }.filter { seenHosts.insert($0).inserted }
        return c
    }

    /// A site name typed or pasted by the user ("https://www.Site.com/x", "*.site.com", "site.com:443") as a plain
    /// lowercase host name, or nil.
    public static func siteName(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        if let slash = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { s = String(s[..<slash]) }
        if let colon = s.lastIndex(of: ":"), s[s.index(after: colon)...].allSatisfy(\.isNumber) { s = String(s[..<colon]) }
        while s.hasPrefix("*.") { s = String(s.dropFirst(2)) }
        while s.hasPrefix(".") { s = String(s.dropFirst()) }
        while s.hasSuffix(".") { s = String(s.dropLast()) }
        return isPlainHostname(s) ? s : nil
    }

    /// The user listed the site (or a parent domain) for the strong techniques.
    public func listsStrong(_ host: String) -> Bool {
        strongHosts.contains { DPI.domainMatches(host, $0) }
    }

    public static func isPlainHostname(_ s: String) -> Bool {
        guard (4...200).contains(s.utf8.count), s.contains("."), !s.hasPrefix("."), !s.hasSuffix(".") else { return false }
        return s.utf8.allSatisfy { c in
            (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 46
        }
    }
}

/// Ready-made strength levels; the individual switches stay available ("Custom" when they match none).
public enum DPIPreset: String, CaseIterable, Identifiable, Sendable {
    case standard, strong, strongest, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .strong: return String(localized: "Strong")
        case .strongest: return String(localized: "Strongest")
        case .custom: return String(localized: "Custom")
        }
    }
    public var detail: String {
        switch self {
        case .standard: return String(localized: "For sites added by hand the ClientHello is split into two TLS records and TCP segments; other sites are only split, so they don't break. HTTP requests are split.")
        case .strong: return String(localized: "For sites added by hand, the first segment is also sent out of order and the Host header is changed in HTTP.")
        case .strongest: return String(localized: "For sites added by hand, a fake ClientHello (with another site name) is also sent: SNI decoy. Experimental.")
        case .custom: return String(localized: "You chose the methods one by one below.")
        }
    }

    public func apply(to c: inout DPIConfig) {
        switch self {
        case .standard:
            c.splitTLS = true; c.tlsRecordSplit = true; c.disorder = false; c.fakeClientHello = false
            c.splitHTTP = true; c.httpHostTricks = false
        case .strong:
            c.splitTLS = true; c.tlsRecordSplit = true; c.disorder = true; c.fakeClientHello = false
            c.splitHTTP = true; c.httpHostTricks = true
        case .strongest:
            c.splitTLS = true; c.tlsRecordSplit = true; c.disorder = true; c.fakeClientHello = true
            c.splitHTTP = true; c.httpHostTricks = true
        case .custom:
            break
        }
    }

    public static func detect(_ c: DPIConfig) -> DPIPreset {
        for p in [DPIPreset.standard, .strong, .strongest] {
            var t = c
            p.apply(to: &t)
            if t == c { return p }
        }
        return .custom
    }
}

/// Requests: {"id":N,"cmd":"...","args":{...}}  Responses: {"id":N,"ok":true,"result":...} or {"id":N,"ok":false,"error":"..."}
/// Events after `subscribe`: {"event":"status","data":{...}}
public enum DPICmd {
    public static let hello = "hello"
    public static let subscribe = "subscribe"
    public static let getConfig = "getConfig"
    public static let setConfig = "setConfig"
    public static let status = "status"
    public static let flushDNS = "flushDNS"
    public static let verify = "verify"
    public static let disableService = "disableService"
    public static let uninstall = "uninstall"
    /// {"host": "..."} forgets one site found blocked; without a host, all of them.
    public static let forgetSite = "forgetSite"
}

public enum DPIEvent {
    public static let status = "status"
}
