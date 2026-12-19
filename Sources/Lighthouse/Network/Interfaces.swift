import Foundation
import SystemConfiguration
import CoreWLAN
import Darwin

enum IfaceKind: String, Sendable {
    case wifi, ethernet, vpn, loopback, cellular, bridge, awdl, other

    var title: String {
        switch self {
        case .wifi: return "Wi‑Fi"
        case .ethernet: return "Ethernet"
        case .vpn: return "VPN"
        case .loopback: return String(localized: "Local (loopback)")
        case .cellular: return String(localized: "Cellular")
        case .bridge: return String(localized: "Bridge")
        case .awdl: return "AirDrop/Continuity"
        case .other: return String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector.horizontal"
        case .vpn: return "lock.shield.fill"
        case .loopback: return "arrow.triangle.2.circlepath"
        case .cellular: return "antenna.radiowaves.left.and.right"
        case .bridge: return "point.3.filled.connected.trianglepath.dotted"
        case .awdl: return "airplayaudio"
        case .other: return "network"
        }
    }
}

struct NetInterface: Identifiable, Sendable {
    var id: String { name }
    var name: String
    var displayName: String
    var kind: IfaceKind
    var ipv4: [String] = []
    var ipv6: [String] = []
    var bytesIn: UInt64 = 0
    var bytesOut: UInt64 = 0
    var packetsIn: UInt64 = 0
    var packetsOut: UInt64 = 0
    var errorsIn: UInt64 = 0
    var errorsOut: UInt64 = 0
    var baudrate: UInt64 = 0
    var inRate: Double = 0
    var outRate: Double = 0
    var isUp = false
    var isPrimary = false
}

struct VPNService: Identifiable, Sendable {
    var id: String
    var name: String
    var providerID: String
    var status: String
    var isConnected: Bool { status == "Connected" }
}

struct WiFiInfo: Sendable {
    var interface = ""
    var rssi = 0
    var noise = 0
    var txRate: Double = 0
    var channel = 0
    var band = ""
    var width = ""
    var phyMode = ""
    var security = ""
    var countryCode: String?
    var powerOn = false
    /// Joined to a network (macOS gives the network's name only with the Location permission, which Lighthouse does not ask for).
    var connected: Bool { powerOn && rssi != 0 }
    var snr: Int { rssi - noise }
    var quality: String {
        if rssi == 0 { return "—" }
        if rssi >= -55 { return String(localized: "Excellent") }
        if rssi >= -65 { return String(localized: "Good") }
        if rssi >= -72 { return String(localized: "Fair") }
        return String(localized: "Weak")
    }
}

enum InterfaceKit {
    /// 64-bit interface counters via NET_RT_IFLIST2.
    static func counters() -> [String: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, Bool)] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [:] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [:] }
        var result: [String: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, Bool)] = [:]
        buf.withUnsafeBytes { raw in
            var off = 0
            while off + MemoryLayout<if_msghdr>.size <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                let msglen = Int(hdr.ifm_msglen)
                if msglen <= 0 { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                    if if_indextoname(UInt32(h2.ifm_index), &nameBuf) != nil {
                        let name = String(cString: nameBuf)
                        let d = h2.ifm_data
                        let up = (h2.ifm_flags & Int32(IFF_UP)) != 0
                        result[name] = (d.ifi_ibytes, d.ifi_obytes, d.ifi_ipackets, d.ifi_opackets, d.ifi_ierrors, d.ifi_oerrors, d.ifi_baudrate, up)
                    }
                }
                off += msglen
            }
        }
        return result
    }

    static func addresses() -> [String: ([String], [String])] {
        var out: [String: ([String], [String])] = [:]
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let name = String(cString: cur.pointee.ifa_name)
            if let sa = cur.pointee.ifa_addr {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let fam = Int32(sa.pointee.sa_family)
                if fam == AF_INET || fam == AF_INET6 {
                    let slen = socklen_t(fam == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                    if getnameinfo(sa, slen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let s = String(cString: host)
                        var entry = out[name] ?? ([], [])
                        if fam == AF_INET { entry.0.append(s) } else { entry.1.append(s) }
                        out[name] = entry
                    }
                }
            }
            p = cur.pointee.ifa_next
        }
        return out
    }

    /// BSD name -> (display name, SC type)
    static func scInterfaces() -> [String: (String, String)] {
        var out: [String: (String, String)] = [:]
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return out }
        for i in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(i) as String? else { continue }
            let display = (SCNetworkInterfaceGetLocalizedDisplayName(i) as String?) ?? bsd
            let type = (SCNetworkInterfaceGetInterfaceType(i) as String?) ?? ""
            out[bsd] = (display, type)
        }
        return out
    }

    static func primaryInterface() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Lighthouse" as CFString, nil, nil),
              let v = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return v["PrimaryInterface"] as? String
    }

    static func dnsServers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "Lighthouse" as CFString, nil, nil),
              let v = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any] else { return [] }
        return (v["ServerAddresses"] as? [String]) ?? []
    }

    static func proxies() -> [String: String] {
        guard let p = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        if (p["HTTPEnable"] as? Int) == 1, let h = p["HTTPProxy"] as? String { out["HTTP"] = "\(h):\(p["HTTPPort"] ?? "")" }
        if (p["HTTPSEnable"] as? Int) == 1, let h = p["HTTPSProxy"] as? String { out["HTTPS"] = "\(h):\(p["HTTPSPort"] ?? "")" }
        if (p["SOCKSEnable"] as? Int) == 1, let h = p["SOCKSProxy"] as? String { out["SOCKS"] = "\(h):\(p["SOCKSPort"] ?? "")" }
        if (p["ProxyAutoConfigEnable"] as? Int) == 1, let u = p["ProxyAutoConfigURLString"] as? String { out["PAC"] = u }
        return out
    }

    static func kind(name: String, scType: String?) -> IfaceKind {
        if name.hasPrefix("lo") { return .loopback }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp") || name.hasPrefix("tun") || name.hasPrefix("tap") || name.hasPrefix("wg") { return .vpn }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") { return .awdl }
        if name.hasPrefix("bridge") { return .bridge }
        if name.hasPrefix("pdp_ip") { return .cellular }
        if let t = scType {
            if t == (kSCNetworkInterfaceTypeIEEE80211 as String) { return .wifi }
            if t == (kSCNetworkInterfaceTypeEthernet as String) { return .ethernet }
        }
        if name.hasPrefix("en") { return .ethernet }
        return .other
    }

    /// Parses `scutil --nc list`.
    static func vpnServices() -> [VPNService] {
        let out = Shell.run("/usr/sbin/scutil", ["--nc", "list"], timeout: 5)
        var services: [VPNService] = []
        for line in out.split(separator: "\n") {
            let l = String(line)
            guard let open = l.firstIndex(of: "("), let close = l.firstIndex(of: ")"), open < close else { continue }
            let status = String(l[l.index(after: open)..<close])
            let rest = l[l.index(after: close)...].trimmingCharacters(in: .whitespaces)
            let comps = rest.split(separator: " ", maxSplits: 1)
            guard let uuid = comps.first, uuid.count == 36 else { continue }
            var name = ""
            if let q1 = l.firstIndex(of: "\""), let q2 = l[l.index(after: q1)...].firstIndex(of: "\"") {
                name = String(l[l.index(after: q1)..<q2])
            }
            var provider = ""
            if let b1 = l.range(of: "[VPN:"), let b2 = l[b1.upperBound...].firstIndex(of: "]") {
                provider = String(l[b1.upperBound..<b2])
            } else if let b1 = l.lastIndex(of: "["), let b2 = l.lastIndex(of: "]"), b1 < b2 {
                provider = String(l[l.index(after: b1)..<b2])
            }
            services.append(VPNService(id: String(uuid), name: name, providerID: provider, status: status))
        }
        return services
    }

    static func wifi() -> WiFiInfo? {
        guard let iface = CWWiFiClient.shared().interface() else { return nil }
        var w = WiFiInfo()
        w.interface = iface.interfaceName ?? "en1"
        w.powerOn = iface.powerOn()
        w.rssi = iface.rssiValue()
        w.noise = iface.noiseMeasurement()
        w.txRate = iface.transmitRate()
        w.countryCode = iface.countryCode()
        if let ch = iface.wlanChannel() {
            w.channel = ch.channelNumber
            switch ch.channelBand {
            case .band2GHz: w.band = "2,4 GHz"
            case .band5GHz: w.band = "5 GHz"
            case .band6GHz: w.band = "6 GHz"
            default: w.band = "?"
            }
            switch ch.channelWidth {
            case .width20MHz: w.width = "20 MHz"
            case .width40MHz: w.width = "40 MHz"
            case .width80MHz: w.width = "80 MHz"
            case .width160MHz: w.width = "160 MHz"
            default: w.width = "?"
            }
        }
        switch iface.activePHYMode() {
        case .mode11a: w.phyMode = "802.11a"
        case .mode11b: w.phyMode = "802.11b"
        case .mode11g: w.phyMode = "802.11g"
        case .mode11n: w.phyMode = "Wi‑Fi 4 (802.11n)"
        case .mode11ac: w.phyMode = "Wi‑Fi 5 (802.11ac)"
        case .mode11ax: w.phyMode = "Wi‑Fi 6 (802.11ax)"
        default: w.phyMode = "—"
        }
        switch iface.security() {
        case .none: w.security = String(localized: "Open (no password!)")
        case .WEP: w.security = String(localized: "WEP (insecure)")
        case .wpaPersonal, .wpaPersonalMixed: w.security = "WPA"
        case .wpa2Personal: w.security = "WPA2"
        case .wpa3Personal, .wpa3Transition: w.security = "WPA3"
        case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise: w.security = "Kurumsal (802.1X)"
        default: w.security = "—"
        }
        return w
    }
}

/// Small helper for running command line tools with a timeout.
enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 20, input: String? = nil) -> String {
        let r = runFull(path, args, timeout: timeout, input: input)
        return r.out
    }

    static func runFull(_ path: String, _ args: [String], timeout: TimeInterval = 20, input: String? = nil) -> (out: String, err: String, status: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        if let input {
            let inPipe = Pipe()
            p.standardInput = inPipe
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        } else {
            p.standardInput = FileHandle.nullDevice
        }
        do { try p.run() } catch { return ("", error.localizedDescription, -1) }
        OwnChildren.add(p.processIdentifier)
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = group.wait(timeout: .now() + 1)
        }
        p.waitUntilExit()
        return (String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self), p.terminationStatus)
    }
}
