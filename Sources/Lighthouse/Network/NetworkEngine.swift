import Foundation
import LighthouseKit

struct FlowInfo: Identifiable, Sendable {
    let id: String
    var pid: Int32
    var appKey: String
    var appName: String
    var procName: String
    var proto: String
    var localAddr: String
    var localPort: Int
    var remoteAddr: String
    var remotePort: Int
    var host: String?
    var hostSource: String?
    var org: String?
    var iface: String
    var ifaceKind: IfaceKind
    var state: String
    var bytesIn: Int64
    var bytesOut: Int64
    var inRate: Double = 0
    var outRate: Double = 0
    var rtt: Double?
    var retransmits: Int64
    var category: TrafficCategory
    var label: String?
    var firstSeen: Date
    var viaVPN: Bool
    var bypassesVPN: Bool
    var isListening: Bool
    var trafficClass: String
    /// Sent through the DPI bypass relay (pf routed it over the loopback interface to the local relay).
    var viaDPI = false

    var displayRemote: String { host ?? remoteAddr }
    /// Round-trip time, unless a VPN app answered on this Mac: proxy-style VPNs (Hotspot Shield's Hydra) end TCP
    /// locally, so the stack measures ~1 ms to the proxy instead of the real distance.
    var displayRTT: Double? {
        guard let rtt else { return nil }
        return ifaceKind == .vpn && rtt < 3 ? nil : rtt
    }
    var service: String? { PortNames.name(remotePort, udp: proto.hasPrefix("udp")) }
    var totalBytes: Int64 { bytesIn + bytesOut }
}

struct CategoryUsage: Identifiable, Sendable {
    var id: TrafficCategory { category }
    var category: TrafficCategory
    var bytesIn: Int64
    var bytesOut: Int64
    var topLabel: String?
    var total: Int64 { bytesIn + bytesOut }
}

struct HostUsage: Identifiable, Sendable {
    var id: String { host }
    var host: String
    var category: TrafficCategory
    var label: String?
    var bytesIn: Int64
    var bytesOut: Int64
    var lastSeen: Date
    var org: String?
    var total: Int64 { bytesIn + bytesOut }
}

struct NetAppUsage: Identifiable, Sendable {
    let id: String
    var name: String
    var path: String?
    var bundleID: String?
    var inRate: Double = 0
    var outRate: Double = 0
    var sessionIn: Int64 = 0
    var sessionOut: Int64 = 0
    /// Internet traffic today (local-network traffic is in `todayLocal`).
    var todayIn: Int64 = 0
    var todayOut: Int64 = 0
    /// Bytes that stayed on the local network today (iPhone camera, AirDrop, printers, NAS): not internet.
    var todayLocal: Int64 = 0
    var localInRate: Double = 0
    var localOutRate: Double = 0
    var connectionCount = 0
    var categories: [CategoryUsage] = []
    var hosts: [HostUsage] = []
    var pids: [Int32] = []
    var isVPNCarrier = false
    /// The DPI bypass service: it carries other apps' web traffic (also flagged `isVPNCarrier`, so it is never counted twice).
    var isDPIRelay = false
    var vpnFlows = 0
    var bypassFlows = 0
    var history: [Double] = []
    var firstSeen = Date()
    var lastActive = Date.distantPast
    var isApple = false
    var totalRate: Double { inRate + outRate }
    var sessionTotal: Int64 { sessionIn + sessionOut }
    var todayTotal: Int64 { todayIn + todayOut }
    var internetInRate: Double { max(0, inRate - localInRate) }
    var internetOutRate: Double { max(0, outRate - localOutRate) }
    var internetRate: Double { internetInRate + internetOutRate }
}

struct VPNState: Sendable {
    var active = false
    var interfaces: Set<String> = []
    var services: [VPNService] = []
    var connectedProviderIDs: [String] = []
    var primaryInterface: String?
    var carrierName: String?
}

struct NetworkSnapshot: Sendable {
    var time = Date()
    var appsInRate: Double = 0
    var appsOutRate: Double = 0
    var apps: [NetAppUsage] = []
    var flows: [FlowInfo] = []
    var listening: [FlowInfo] = []
    var sessionIn: Int64 = 0
    var sessionOut: Int64 = 0
    /// Internet traffic today; `todayLocal` is what stayed on the local network.
    var todayIn: Int64 = 0
    var todayOut: Int64 = 0
    var todayLocal: Int64 = 0
    var vpnOverheadRate: Double = 0
    var newApps: [(String, String)] = []
}

/// Turns raw nettop samples into per-app, per-category, per-host accounting. Runs on one serial queue.
final class NetworkEngine: @unchecked Sendable {
    private struct ProcPrev { var bin: Int64; var bout: Int64; var name: String }
    /// One flow's movement in this sample, before it is held to the process total.
    private struct FlowStep { var flow: NetFlowSample; var key: String; var kind: IfaceKind; var dIn: Int64; var dOut: Int64; var firstSeen: Date; var redirected = false }
    private struct FlowPrev { var bin: Int64; var bout: Int64; var first: Date }
    private struct FlowClass { var category: TrafficCategory; var label: String?; var host: String?; var source: String?; var org: String? }

    private var procPrev: [Int32: ProcPrev] = [:]
    private var flowPrev: [String: FlowPrev] = [:]
    private var flowClass: [String: FlowClass] = [:]
    private var apps: [String: NetAppUsage] = [:]
    private var appCat: [String: [TrafficCategory: (Int64, Int64, String?)]] = [:]
    private var appHosts: [String: [String: HostUsage]] = [:]
    private var lastTime: Date?
    private var primed = false
    private var todayBaseline: [String: UsageStore.TodayTotal] = [:]
    private var todayDay = UsageStore.dayString(Date())
    private var carrierCache: [Int32: Bool] = [:]
    var vpn = VPNState()
    var ifaceKinds: [String: IfaceKind] = [:]

    init() {
        todayBaseline = UsageStore.shared.todayTotalsByApp()
    }

    func process(_ sample: NettopSample) -> NetworkSnapshot {
        let now = sample.time
        let dt = max(0.2, lastTime.map { now.timeIntervalSince($0) } ?? 1)
        lastTime = now
        var snap = NetworkSnapshot(time: now)
        var deltas: [String: UsageStore.Delta] = [:]

        // Day rollover
        let day = UsageStore.dayString(now)
        if day != todayDay {
            todayDay = day
            todayBaseline = [:]
            for k in apps.keys { apps[k]?.todayIn = 0; apps[k]?.todayOut = 0; apps[k]?.todayLocal = 0 }
        }

        // Group flows by pid. nettop can print several sockets of one process under the same key, e.g. one mDNS
        // listener per interface ("udp6 *:5353<->*:*"). Their counters are summed: compared row by row, the gap
        // between two such sockets turned into phantom traffic every second (15 MB/s for a Discord helper).
        var flowsByPid: [Int32: [NetFlowSample]] = [:]
        var slots: [String: (pid: Int32, index: Int, busiest: Int64)] = [:]
        for f in sample.flows {
            let key = f.key
            let bytes = f.bytesIn + f.bytesOut
            if let slot = slots[key], var merged = flowsByPid[slot.pid]?[slot.index] {
                merged.bytesIn += f.bytesIn
                merged.bytesOut += f.bytesOut
                merged.retransmits += f.retransmits
                if merged.rttMs == nil { merged.rttMs = f.rttMs }
                if bytes > slot.busiest {
                    merged.iface = f.iface      // shown and classified by its busiest socket
                    slots[key] = (slot.pid, slot.index, bytes)
                }
                flowsByPid[slot.pid]?[slot.index] = merged
            } else {
                slots[key] = (f.pid, flowsByPid[f.pid]?.count ?? 0, bytes)
                flowsByPid[f.pid, default: []].append(f)
            }
        }

        var aliveFlows = Set<String>()
        var aliveProcs = Set<Int32>()
        var appRates: [String: (Double, Double)] = [:]
        var appLocalRates: [String: (Double, Double)] = [:]
        var appConn: [String: Int] = [:]
        var appVPN: [String: (Int, Int)] = [:]
        var appPids: [String: [Int32]] = [:]
        var flowOut: [FlowInfo] = []
        var listenOut: [FlowInfo] = []
        var carrierRate = 0.0

        for p in sample.procs {
            aliveProcs.insert(p.pid)
            let ident = IdentityCache.shared.identity(pid: p.pid, comm: p.name)
            let appKey = ident.groupKey
            // The DPI bypass relay sends other apps' traffic on their behalf: a carrier like a VPN tunnel.
            let isRelay = ident.path == DPI.installPath
            let isCarrier = isRelay || isVPNCarrier(pid: p.pid, ident: ident)
            appPids[appKey, default: []].append(p.pid)

            // Process-level delta (includes closed flows). Another name under a known pid means the pid was reused.
            var dIn: Int64 = 0, dOut: Int64 = 0
            if let prev = procPrev[p.pid], prev.name == p.name {
                dIn = max(0, p.bytesIn - prev.bin)
                dOut = max(0, p.bytesOut - prev.bout)
            } else if primed {
                dIn = p.bytesIn
                dOut = p.bytesOut
            }
            procPrev[p.pid] = ProcPrev(bin: p.bytesIn, bout: p.bytesOut, name: p.name)

            // Flow deltas first, so that they can be held to what the process itself moved.
            var steps: [FlowStep] = []
            var rawIn: Int64 = 0, rawOut: Int64 = 0
            var loopIn: Int64 = 0, loopOut: Int64 = 0
            for f in flowsByPid[p.pid] ?? [] {
                let key = f.key
                aliveFlows.insert(key)
                var fdIn: Int64 = 0, fdOut: Int64 = 0
                let firstSeen: Date
                if let prev = flowPrev[key] {
                    fdIn = max(0, f.bytesIn - prev.bin)
                    fdOut = max(0, f.bytesOut - prev.bout)
                    firstSeen = prev.first
                } else {
                    if primed { fdIn = f.bytesIn; fdOut = f.bytesOut }
                    firstSeen = primed ? now : now.addingTimeInterval(-1)
                }
                flowPrev[key] = FlowPrev(bin: f.bytesIn, bout: f.bytesOut, first: firstSeen)

                let kind = ifaceKinds[f.iface] ?? InterfaceKit.kind(name: f.iface, scType: nil)
                // With DPI Bypass on, an app's web connection runs over lo0 to the local relay but still names its real
                // (public) destination: that is internet traffic, not loopback.
                let redirected = kind == .loopback && !isRelay && f.hasRemote && !IPKit.isLocal(f.remoteAddr)
                if !redirected && (kind == .loopback || f.remoteAddr.hasPrefix("127.") || f.remoteAddr == "::1") {
                    loopIn += fdIn; loopOut += fdOut
                    continue
                }
                rawIn += fdIn; rawOut += fdOut
                steps.append(FlowStep(flow: f, key: key, kind: kind, dIn: fdIn, dOut: fdOut, firstSeen: firstSeen, redirected: redirected))
            }
            // nettop's per-process counters are the reference: the flows of a process can't have moved more than it did.
            let procIn = max(0, dIn - loopIn), procOut = max(0, dOut - loopOut)
            let scaleIn = rawIn > procIn ? Double(procIn) / Double(rawIn) : 1
            let scaleOut = rawOut > procOut ? Double(procOut) / Double(rawOut) : 1

            var attributedIn: Int64 = 0, attributedOut: Int64 = 0
            var localIn: Int64 = 0, localOut: Int64 = 0
            for step in steps {
                let f = step.flow, key = step.key, kind = step.kind, firstSeen = step.firstSeen
                let fdIn = scaleIn < 1 ? Int64(Double(step.dIn) * scaleIn) : step.dIn
                let fdOut = scaleOut < 1 ? Int64(Double(step.dOut) * scaleOut) : step.dOut

                // Classification (cached, refreshed when a better host name arrives)
                var fc = flowClass[key]
                let hostEntry = f.hasRemote ? HostResolver.shared.host(ip: f.remoteAddr, localPort: f.localPort, remotePort: f.remotePort) : nil
                if fc == nil || (hostEntry != nil && fc?.host != hostEntry?.host) {
                    if f.hasRemote && hostEntry == nil { HostResolver.shared.requestPTR(f.remoteAddr) }
                    let org = f.hasRemote ? IPKit.organization(f.remoteAddr) : nil
                    let r = TrafficClassifier.classify(
                        host: hostEntry?.host, remoteIP: f.remoteAddr, remotePort: f.remotePort, localPort: f.localPort,
                        isUDP: f.isUDP, trafficClass: f.trafficClass, appName: ident.groupName, execName: ident.execName,
                        isVPNCarrier: isCarrier && !isRelay && kind != .vpn, isAppleSystem: ident.isAppleSystem, viaVPN: kind == .vpn)
                    fc = FlowClass(category: isRelay ? .dpiRelay : r.category, label: isRelay ? String(localized: "DPI Bypass relay") : r.label,
                                   host: hostEntry?.host, source: hostEntry?.source.rawValue, org: org)
                    flowClass[key] = fc
                }
                guard let cls = fc else { continue }

                attributedIn += fdIn
                attributedOut += fdOut
                if cls.category == .local { localIn += fdIn; localOut += fdOut }

                let viaVPN = kind == .vpn
                let isPublic = f.hasRemote && !IPKit.isLocal(f.remoteAddr)
                // A relayed connection leaves through the interface the app chose, so it is no VPN bypass.
                let bypass = vpn.active && !viaVPN && isPublic && !isCarrier && kind != .awdl && !step.redirected
                if f.hasRemote && !f.isListening {
                    var c = appVPN[appKey] ?? (0, 0)
                    if viaVPN { c.0 += 1 } else if bypass { c.1 += 1 }
                    appVPN[appKey] = c
                }

                // Accumulate categories & hosts
                if fdIn > 0 || fdOut > 0 {
                    var cats = appCat[appKey] ?? [:]
                    let prev = cats[cls.category] ?? (0, 0, nil)
                    cats[cls.category] = (prev.0 + fdIn, prev.1 + fdOut, prev.2 ?? cls.label)
                    appCat[appKey] = cats
                    let hostKey = cls.host ?? (cls.org.map { "\(f.remoteAddr) (\($0))" } ?? f.remoteAddr)
                    if f.hasRemote {
                        var hosts = appHosts[appKey] ?? [:]
                        var hu = hosts[hostKey] ?? HostUsage(host: hostKey, category: cls.category, label: cls.label, bytesIn: 0, bytesOut: 0, lastSeen: now, org: cls.org)
                        hu.bytesIn += fdIn; hu.bytesOut += fdOut; hu.lastSeen = now; hu.category = cls.category
                        hosts[hostKey] = hu
                        if hosts.count > 400 {
                            let keep = hosts.values.sorted { $0.total > $1.total }.prefix(300)
                            hosts = Dictionary(uniqueKeysWithValues: keep.map { ($0.host, $0) })
                        }
                        appHosts[appKey] = hosts
                    }
                    let dk = appKey + "|" + cls.category.rawValue + "|" + (cls.host ?? "")
                    var d = deltas[dk] ?? UsageStore.Delta(app: appKey, name: ident.groupName, category: cls.category.rawValue, host: cls.host ?? (f.hasRemote ? f.remoteAddr : nil), bytesIn: 0, bytesOut: 0)
                    d.bytesIn += fdIn; d.bytesOut += fdOut
                    deltas[dk] = d
                }

                let info = FlowInfo(
                    id: key, pid: f.pid, appKey: appKey, appName: ident.groupName, procName: ident.displayName,
                    proto: f.proto, localAddr: f.localAddr, localPort: f.localPort, remoteAddr: f.remoteAddr, remotePort: f.remotePort,
                    host: cls.host, hostSource: cls.source, org: cls.org, iface: f.iface, ifaceKind: kind, state: f.state,
                    bytesIn: f.bytesIn, bytesOut: f.bytesOut, inRate: Double(fdIn) / dt, outRate: Double(fdOut) / dt,
                    rtt: f.rttMs, retransmits: f.retransmits, category: cls.category, label: cls.label, firstSeen: firstSeen,
                    viaVPN: viaVPN, bypassesVPN: bypass, isListening: f.isListening, trafficClass: f.trafficClass, viaDPI: step.redirected)
                if f.isListening || f.state == "Listen" {
                    listenOut.append(info)
                } else if f.hasRemote && !isRelay {
                    // The relay's own upstream connections duplicate the apps' ones: only the apps' are listed.
                    flowOut.append(info)
                    appConn[appKey, default: 0] += 1
                }
            }

            // Loopback removed; leftovers (closed flows) go to "other"
            var netIn = procIn, netOut = procOut
            if netIn < attributedIn { netIn = attributedIn }    // only rounding can get here after the scaling above
            if netOut < attributedOut { netOut = attributedOut }
            let resIn = netIn - attributedIn, resOut = netOut - attributedOut
            if resIn > 0 || resOut > 0 {
                let cat: TrafficCategory = isRelay ? .dpiRelay : (isCarrier ? .vpnTunnel : .other)
                var cats = appCat[appKey] ?? [:]
                let prev = cats[cat] ?? (0, 0, nil)
                cats[cat] = (prev.0 + resIn, prev.1 + resOut, prev.2)
                appCat[appKey] = cats
                let dk = appKey + "|" + cat.rawValue + "|"
                var d = deltas[dk] ?? UsageStore.Delta(app: appKey, name: ident.groupName, category: cat.rawValue, host: nil, bytesIn: 0, bytesOut: 0)
                d.bytesIn += resIn; d.bytesOut += resOut
                deltas[dk] = d
            }

            if netIn > 0 || netOut > 0 || apps[appKey] == nil {
                var a = apps[appKey] ?? NetAppUsage(id: appKey, name: ident.groupName, path: ident.groupPath, bundleID: ident.bundleID)
                if apps[appKey] == nil {
                    a.firstSeen = now
                    let base = todayBaseline[appKey] ?? UsageStore.TodayTotal()
                    a.todayIn = base.bytesIn; a.todayOut = base.bytesOut; a.todayLocal = base.local
                    if primed { snap.newApps.append((appKey, ident.groupName)) }
                }
                a.sessionIn += netIn; a.sessionOut += netOut
                a.todayIn += max(0, netIn - localIn); a.todayOut += max(0, netOut - localOut)
                a.todayLocal += localIn + localOut
                a.isApple = ident.isAppleSystem
                a.isVPNCarrier = a.isVPNCarrier || isCarrier
                a.isDPIRelay = a.isDPIRelay || isRelay
                if netIn + netOut > 0 { a.lastActive = now }
                apps[appKey] = a
            }
            var r = appRates[appKey] ?? (0, 0)
            r.0 += Double(netIn) / dt
            r.1 += Double(netOut) / dt
            appRates[appKey] = r
            if localIn + localOut > 0 {
                var lr = appLocalRates[appKey] ?? (0, 0)
                lr.0 += Double(localIn) / dt
                lr.1 += Double(localOut) / dt
                appLocalRates[appKey] = lr
            }
            if isCarrier && !isRelay { carrierRate += Double(netIn + netOut) / dt }
        }

        // Finalize apps
        var totalIn = 0.0, totalOut = 0.0
        var result: [NetAppUsage] = []
        for (key, var a) in apps {
            let r = appRates[key] ?? (0, 0)
            a.inRate = r.0
            a.outRate = r.1
            let lr = appLocalRates[key] ?? (0, 0)
            a.localInRate = lr.0
            a.localOutRate = lr.1
            a.connectionCount = appConn[key] ?? 0
            a.pids = appPids[key] ?? []
            let v = appVPN[key] ?? (0, 0)
            a.vpnFlows = v.0
            a.bypassFlows = v.1
            a.history.append(r.0 + r.1)
            if a.history.count > 120 { a.history.removeFirst(a.history.count - 120) }
            a.categories = (appCat[key] ?? [:]).map { CategoryUsage(category: $0.key, bytesIn: $0.value.0, bytesOut: $0.value.1, topLabel: $0.value.2) }
                .sorted { $0.total > $1.total }
            a.hosts = Array((appHosts[key] ?? [:]).values.sorted { $0.total > $1.total }.prefix(100))
            apps[key] = a
            if !a.isVPNCarrier {
                // The totals are internet traffic: what stayed on the local network is left out.
                totalIn += a.internetInRate
                totalOut += a.internetOutRate
                snap.sessionIn += a.sessionIn
                snap.sessionOut += a.sessionOut
                snap.todayIn += a.todayIn
                snap.todayOut += a.todayOut
                snap.todayLocal += a.todayLocal
            }
            // Drop long-idle apps with no live process from the live list, but keep their totals for the session
            if a.pids.isEmpty && now.timeIntervalSince(a.lastActive) > 900 && a.sessionTotal < 1024 { continue }
            result.append(a)
        }
        // Apps seen only in history today (not running now)
        for (key, base) in todayBaseline where apps[key] == nil {
            snap.todayIn += base.bytesIn
            snap.todayOut += base.bytesOut
            snap.todayLocal += base.local
        }
        snap.appsInRate = totalIn
        snap.appsOutRate = totalOut
        snap.vpnOverheadRate = max(0, carrierRate - (totalIn + totalOut))
        snap.apps = result.sorted { ($0.totalRate, $0.sessionTotal) > ($1.totalRate, $1.sessionTotal) }
        snap.flows = flowOut.sorted { ($0.inRate + $0.outRate, $0.totalBytes) > ($1.inRate + $1.outRate, $1.totalBytes) }
        snap.listening = listenOut.sorted { $0.localPort < $1.localPort }

        // Cleanup
        procPrev = procPrev.filter { aliveProcs.contains($0.key) }
        flowPrev = flowPrev.filter { aliveFlows.contains($0.key) }
        flowClass = flowClass.filter { aliveFlows.contains($0.key) }
        carrierCache = carrierCache.filter { aliveProcs.contains($0.key) }
        primed = true

        if !deltas.isEmpty { UsageStore.shared.add(Array(deltas.values)) }
        return snap
    }

    func invalidateClassification() {
        flowClass.removeAll()
        carrierCache.removeAll()
    }

    private static let vpnKeywords = ["vpn", "wireguard", "openvpn", "tunnelblick", "hydra", "warp", "tailscale", "mullvad", "nordlynx",
                                      "expressvpn", "protonvpn", "surfshark", "anyconnect", "globalprotect", "pangp", "forticlient",
                                      "zscaler", "packettunnel", "packet-tunnel", "networkextension", "network-extension", "hssnetwork", "windscribe", "ipvanish", "pia"]

    private func isVPNCarrier(pid: Int32, ident: ProcIdentity) -> Bool {
        guard vpn.active else { return false }
        if let c = carrierCache[pid] { return c }
        var result = false
        let lowerPath = (ident.path ?? "").lowercased()
        let lowerName = ident.execName.lowercased()
        if let path = ident.path {
            // Network extension bundles (.appex / .systemextension) of a connected VPN provider
            var url = URL(fileURLWithPath: path)
            while url.path != "/" {
                let ext = url.pathExtension
                if ext == "appex" || ext == "systemextension" {
                    if let bid = Bundle(path: url.path)?.bundleIdentifier?.lowercased() {
                        for provider in vpn.connectedProviderIDs where !provider.isEmpty {
                            let p = provider.lowercased()
                            let root = p.split(separator: ".").prefix(2).joined(separator: ".")
                            if bid.hasPrefix(p) || (!root.isEmpty && bid.hasPrefix(root)) { result = true }
                        }
                    }
                }
                url.deleteLastPathComponent()
            }
        }
        if !result {
            for k in NetworkEngine.vpnKeywords where lowerName.contains(k) || (lowerPath.contains(".appex") && lowerPath.contains(k)) {
                result = true
                break
            }
        }
        if ident.execName == "neagent" || ident.execName == "racoon" { result = true }
        carrierCache[pid] = result
        return result
    }
}

enum PortNames {
    static let tcp: [Int: String] = [
        20: "FTP-veri", 21: "FTP", 22: "SSH", 23: "Telnet", 25: "SMTP", 53: "DNS", 80: "HTTP", 110: "POP3", 123: "NTP", 143: "IMAP",
        443: "HTTPS", 445: "SMB", 465: "SMTPS", 548: "AFP", 587: "SMTP", 631: "IPP", 853: "DNS-over-TLS", 993: "IMAPS", 995: "POP3S",
        1080: "SOCKS", 1194: "OpenVPN", 1433: "MSSQL", 1883: "MQTT", 3000: String(localized: "Development"), 3306: "MySQL", 3389: "RDP", 5000: String(localized: "Development"),
        5222: "XMPP", 5223: "Apple Push", 5228: "Google Push", 5432: "PostgreSQL", 5900: "VNC", 6379: "Redis", 7000: "AirPlay",
        8080: "HTTP-alt", 8443: "HTTPS-alt", 9000: String(localized: "Development"), 27017: "MongoDB", 27036: "Steam", 51820: "WireGuard",
    ]
    static let udp: [Int: String] = [
        53: "DNS", 67: "DHCP", 68: "DHCP", 123: "NTP", 137: "NetBIOS", 138: "NetBIOS", 319: String(localized: "PTP clock sync"), 320: String(localized: "PTP clock sync"),
        443: "QUIC (HTTP/3)", 500: "IKE (VPN)",
        1900: "SSDP", 3478: "STUN", 4500: "IPsec NAT-T", 5353: "mDNS", 19302: "STUN (Google)", 51820: "WireGuard",
    ]
    static func name(_ port: Int, udp: Bool, appKey: String? = nil) -> String? {
        // Control Center listens on 5000 and 7000 for "AirPlay Receiver"; elsewhere 5000 is usually a dev server.
        if let appKey, appKey.hasSuffix("/ControlCenter.app"), port == 5000 || port == 7000 { return String(localized: "AirPlay receiver") }
        return udp ? (self.udp[port] ?? tcp[port]) : (tcp[port] ?? self.udp[port])
    }
}
