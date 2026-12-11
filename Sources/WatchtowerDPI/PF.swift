import Foundation
import Darwin
import WatchtowerKit

/// The service's pf rules (anchor `com.apple/251.WatchtowerDPI`).
///
/// macOS pf only redirects traffic that *arrives* on an interface, so the Mac's own outgoing connections are first
/// routed onto the loopback interface (`route-to lo0`), where `rdr` hands them to the local relay. Only sockets of
/// ordinary users are taken (`user > 0`): the relay itself runs as root, so its own connections leave normally and can
/// never loop. Private, link-local and loopback destinations are never touched.
final class PFManager {
    private(set) var token: String?
    private var mainRulesetChecked = false
    private(set) var loadedText = ""
    var lastError: String?

    private var tokenFile: String { DPI.stateDir + "/pf.token" }

    static let skipTable = "table <wtdpi_skip> const { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, "
        + "172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 240.0.0.0/4, ::/128, ::1/128, fe80::/10, fc00::/7, ff00::/8 }"

    /// - Parameters:
    ///   - proxyPort: local relay for HTTP/HTTPS (80, 443)
    ///   - dnsPort: local DNS-over-HTTPS forwarder for port 53 (nil: DNS untouched)
    ///   - blockQUIC: refuse UDP 443 so browsers use TCP
    static func render(proxyPort: Int, dnsPort: Int?, blockQUIC: Bool) -> String {
        var rdr: [String] = []
        var filter: [String] = []
        let web = "{ 80, 443 }"
        rdr.append("rdr pass on lo0 inet proto tcp from ! 127.0.0.0/8 to ! <wtdpi_skip> port \(web) -> 127.0.0.1 port \(proxyPort)")
        rdr.append("rdr pass on lo0 inet6 proto tcp from ! ::1 to ! <wtdpi_skip> port \(web) -> ::1 port \(proxyPort)")
        filter.append("pass out quick on ! lo0 route-to (lo0 127.0.0.1) inet proto tcp from any to ! <wtdpi_skip> port \(web) user > 0 keep state")
        filter.append("pass out quick on ! lo0 route-to (lo0 ::1) inet6 proto tcp from any to ! <wtdpi_skip> port \(web) user > 0 keep state")
        if let dnsPort {
            // DNS servers on the local network (the router) are taken too: the router forwards to the provider's DNS.
            rdr.append("rdr pass on lo0 inet proto { udp, tcp } from ! 127.0.0.0/8 to ! 127.0.0.0/8 port 53 -> 127.0.0.1 port \(dnsPort)")
            rdr.append("rdr pass on lo0 inet6 proto { udp, tcp } from ! ::1 to ! ::1 port 53 -> ::1 port \(dnsPort)")
            filter.append("pass out quick on ! lo0 route-to (lo0 127.0.0.1) inet proto { udp, tcp } from any to ! 127.0.0.0/8 port 53 user > 0 keep state")
            filter.append("pass out quick on ! lo0 route-to (lo0 ::1) inet6 proto { udp, tcp } from any to ! ::1 port 53 user > 0 keep state")
        }
        if blockQUIC {
            filter.append("block return out quick on ! lo0 proto udp from any to ! <wtdpi_skip> port 443 user > 0")
        }
        return (["# Watchtower DPI Bypass - managed by io.watchtower.dpi, do not edit", skipTable] + rdr + filter).joined(separator: "\n") + "\n"
    }

    /// Syntax check without touching the running firewall (works without root).
    static func check(_ text: String) -> String? {
        let r = run("/sbin/pfctl", ["-n", "-f", "-"], input: text, timeout: 15)
        return r.status == 0 ? nil : messages(r.err)
    }

    static func messages(_ s: String) -> String {
        let noise = ["Use of -f option", "present in the main ruleset", "See /etc/pf.conf", "ALTQ", "No ALTQ"]
        return s.split(separator: "\n").filter { line in !noise.contains { line.contains($0) } }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func load(_ text: String) -> Bool {
        checkMainRuleset()
        let r = run("/sbin/pfctl", ["-a", DPI.pfAnchor, "-f", "-"], input: text, timeout: 15)
        guard r.status == 0 else {
            lastError = "Güvenlik duvarı kuralları yüklenemedi: \(Self.messages(r.err))"
            Log.write("pfctl load failed (\(r.status)): \(Self.messages(r.err))")
            return false
        }
        loadedText = text
        lastError = nil
        return true
    }

    /// Loads the current rules again (after another program flushed the anchor or reloaded pf).
    @discardableResult
    func reloadCurrent() -> Bool {
        let text = loadedText
        guard !text.isEmpty else { return true }
        return load(text)
    }

    /// Removes the rules. Connections already going through the relay keep their pf state and finish normally.
    func flush() {
        run("/sbin/pfctl", ["-a", DPI.pfAnchor, "-F", "all"], timeout: 15)
        loadedText = ""
    }

    /// pf is reference counted on macOS: every component enables it with a token and releases only its own.
    @discardableResult
    func ensureEnabled() -> Bool {
        if token != nil && Self.isEnabled() { return true }
        if let t = token {
            run("/sbin/pfctl", ["-X", t], timeout: 10)
            token = nil
        }
        let r = run("/sbin/pfctl", ["-E"], timeout: 10)
        let all = r.out + "\n" + r.err
        guard let range = all.range(of: #"Token\s*:\s*[0-9]+"#, options: .regularExpression) else {
            lastError = "Güvenlik duvarı (pf) etkinleştirilemedi: \(Self.messages(r.err))"
            Log.write("pfctl -E failed: \(r.err)")
            return false
        }
        let t = String(all[range].filter(\.isNumber))
        token = t
        try? t.write(toFile: tokenFile, atomically: true, encoding: .utf8)
        Log.write("pf enabled (reference \(t))")
        return true
    }

    func release() {
        guard let t = token else { return }
        run("/sbin/pfctl", ["-X", t], timeout: 10)
        token = nil
        try? FileManager.default.removeItem(atPath: tokenFile)
    }

    /// A reference left behind by a crashed run.
    func releaseStale() {
        guard let t = (try? String(contentsOfFile: tokenFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !t.isEmpty, t.allSatisfy(\.isNumber) else { return }
        run("/sbin/pfctl", ["-X", t], timeout: 10)
        try? FileManager.default.removeItem(atPath: tokenFile)
    }

    static func isEnabled() -> Bool {
        run("/sbin/pfctl", ["-s", "info"], timeout: 10).out.contains("Status: Enabled")
    }

    /// Number of rules currently in the anchor (0 when someone flushed the firewall).
    static func anchorRuleCount() -> Int {
        let r = run("/sbin/pfctl", ["-a", DPI.pfAnchor, "-s", "rules"], timeout: 10)
        let n = run("/sbin/pfctl", ["-a", DPI.pfAnchor, "-s", "nat"], timeout: 10)
        return (r.out + "\n" + n.out).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    /// The anchor point only exists while the main ruleset is /etc/pf.conf (some tools load their own).
    private func checkMainRuleset() {
        guard !mainRulesetChecked else { return }
        mainRulesetChecked = true
        let rules = run("/sbin/pfctl", ["-s", "rules"], timeout: 10)
        let nat = run("/sbin/pfctl", ["-s", "nat"], timeout: 10)
        if rules.status == 0 && (!rules.out.contains("com.apple/*") || !nat.out.contains("com.apple/*")) {
            Log.write("main pf ruleset lacks the com.apple anchors; loading /etc/pf.conf")
            run("/sbin/pfctl", ["-f", "/etc/pf.conf"], timeout: 20)
        }
    }

    func rescanMainRuleset() { mainRulesetChecked = false }
}

/// Asks pf for the destination a redirected connection was originally sent to (ioctl DIOCNATLOOK on /dev/pf).
///
/// `struct pfioc_natlook` (xnu bsd/net/pfvar.h, Apple extensions on) is 84 bytes:
///   pf_addr saddr@0, daddr@16, rsaddr@32, rdaddr@48 (16 bytes each);
///   pf_state_xport sxport@64, dxport@68, rsxport@72, rdxport@76 (4-byte unions, the port in network order first);
///   sa_family_t af@80; u_int8_t proto@81, proto_variant@82, direction@83.
final class NATLookup: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    static let DIOCNATLOOK: UInt = 0xC054_4417   // _IOWR('D', 23, struct pfioc_natlook)
    static let PF_OUT: UInt8 = 2

    init?() {
        let f = open("/dev/pf", O_RDONLY)
        guard f >= 0 else { return nil }
        fd = f
    }

    deinit { close(fd) }

    /// - Parameters:
    ///   - client: the peer of the accepted socket (the app's own address and port)
    ///   - local: the address the relay accepted on (127.0.0.1:port)
    /// - Returns: the original destination, or the errno of the failed lookup.
    func originalDestination(proto: Int32, client: SockAddr, local: SockAddr) -> Result<SockAddr, NATError> {
        guard client.family == local.family else { return .failure(NATError(code: EAFNOSUPPORT)) }
        var nl = [UInt8](repeating: 0, count: 84)
        func put(_ bytes: [UInt8], at off: Int) { for (i, b) in bytes.enumerated() { nl[off + i] = b } }
        put(client.ip, at: 0)
        put(local.ip, at: 16)
        put([UInt8(client.port >> 8), UInt8(client.port & 0xff)], at: 64)
        put([UInt8(local.port >> 8), UInt8(local.port & 0xff)], at: 68)
        nl[80] = UInt8(client.family)
        nl[81] = UInt8(proto)
        nl[82] = 0
        nl[83] = Self.PF_OUT
        lock.lock()
        let r = nl.withUnsafeMutableBytes { raw in ioctl(fd, Self.DIOCNATLOOK, raw.baseAddress!) }
        let e = errno
        lock.unlock()
        guard r == 0 else { return .failure(NATError(code: e)) }
        let ipLen = client.family == AF_INET ? 4 : 16
        let ip = Array(nl[48..<(48 + ipLen)])
        let port = UInt16(nl[76]) << 8 | UInt16(nl[77])
        guard port != 0, !ip.allSatisfy({ $0 == 0 }) else { return .failure(NATError(code: ENOENT)) }
        return .success(SockAddr(family: client.family, ip: ip, port: port))
    }

    struct NATError: Error, CustomStringConvertible {
        let code: Int32
        var description: String { "\(code) (\(errnoMessage(code)))" }
    }
}
