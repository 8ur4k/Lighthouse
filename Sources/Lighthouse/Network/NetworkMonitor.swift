import Foundation
import Observation
import SwiftUI

struct RatePoint: Identifiable, Sendable {
    var id: Date { time }
    var time: Date
    var down: Double
    var up: Double
}

@MainActor
@Observable
final class NetworkMonitor {
    // Live state
    var snapshot = NetworkSnapshot()
    var history: [RatePoint] = []
    var interfaces: [NetInterface] = []
    var wireInRate: Double = 0
    var wireOutRate: Double = 0
    var vpn = VPNState()
    var wifi: WiFiInfo?
    var dnsServers: [String] = []
    var proxies: [String: String] = [:]
    var lastDiagnostics: DiagnosticsReport?
    var diagnosticsRunning = false
    var isRunning = false
    var nettopError: String?
    var peakDown: Double = 0
    var peakUp: Double = 0

    var apps: [NetAppUsage] { snapshot.apps }
    var flows: [FlowInfo] { snapshot.flows }

    @ObservationIgnored private let runner = NettopRunner(intervalSeconds: 1)
    @ObservationIgnored private let engine = NetworkEngine()
    @ObservationIgnored private let engineQueue = DispatchQueue(label: "wt.net-engine", qos: .userInitiated)
    @ObservationIgnored private var prevIfCounters: [String: (UInt64, UInt64, Date)] = [:]
    @ObservationIgnored private var slowTimer: Timer?
    @ObservationIgnored private var beatHooked = false
    @ObservationIgnored private var flushTimer: Timer?
    @ObservationIgnored var onNewApp: ((String, String) -> Void)?
    @ObservationIgnored var onSnapshot: ((NetworkSnapshot) -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        refreshInterfacesAndVPN()
        runner.onSample = { [weak self] sample in
            guard let self else { return }
            self.engineQueue.async {
                let snap = SelfMeter.measure("network") { self.engine.process(sample) }
                DispatchQueue.main.async { UIBeat.shared.post { self.apply(snap) } }
            }
        }
        runner.onError = { [weak self] msg in DispatchQueue.main.async { self?.nettopError = msg } }
        runner.start()
        if !beatHooked {
            beatHooked = true
            UIBeat.shared.repeating { [weak self] in
                guard let self, self.isRunning else { return }
                self.sampleInterfaceCounters()
            }
        }
        slowTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInterfacesAndVPN() }
        }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in SelfMeter.measure("network") { UsageStore.shared.flush() } }
    }

    /// Seconds between nettop reports (Self Control mode; 1 = normal).
    func setNettopInterval(_ s: Int) { runner.setInterval(s) }

    func stop() {
        guard isRunning else { return }
        runner.stop()
        slowTimer?.invalidate(); flushTimer?.invalidate()
        UsageStore.shared.flush(sync: true)
        isRunning = false
    }

    private func apply(_ snap: NetworkSnapshot) {
        snapshot = snap
        let point = RatePoint(time: snap.time, down: snap.appsInRate, up: snap.appsOutRate)
        history.append(point)
        if history.count > 600 { history.removeFirst(history.count - 600) }
        peakDown = max(peakDown * 0.999, snap.appsInRate)
        peakUp = max(peakUp * 0.999, snap.appsOutRate)
        for (key, name) in snap.newApps where key != Bundle.main.bundlePath {
            UsageStore.shared.markSeen(app: key, name: name) { [weak self] first in
                guard first else { return }
                DispatchQueue.main.async { self?.onNewApp?(key, name) }
            }
        }
        onSnapshot?(snap)
    }

    private func sampleInterfaceCounters() {
        let counters = InterfaceKit.counters()
        let now = Date()
        var wireIn = 0.0, wireOut = 0.0
        var updated = interfaces
        for i in updated.indices {
            let name = updated[i].name
            guard let c = counters[name] else { continue }
            updated[i].bytesIn = c.0
            updated[i].bytesOut = c.1
            updated[i].packetsIn = c.2
            updated[i].packetsOut = c.3
            updated[i].errorsIn = c.4
            updated[i].errorsOut = c.5
            updated[i].baudrate = c.6
            updated[i].isUp = c.7
            if let p = prevIfCounters[name] {
                let dt = max(0.2, now.timeIntervalSince(p.2))
                updated[i].inRate = c.0 >= p.0 ? Double(c.0 - p.0) / dt : 0
                updated[i].outRate = c.1 >= p.1 ? Double(c.1 - p.1) / dt : 0
            }
            prevIfCounters[name] = (c.0, c.1, now)
            if updated[i].kind == .wifi || updated[i].kind == .ethernet || updated[i].kind == .cellular {
                wireIn += updated[i].inRate
                wireOut += updated[i].outRate
            }
        }
        interfaces = updated
        wireInRate = wireIn
        wireOutRate = wireOut
    }

    func refreshInterfacesAndVPN() {
        Task.detached(priority: .utility) { [weak self] in
            let sc = InterfaceKit.scInterfaces()
            let addrs = InterfaceKit.addresses()
            let counters = InterfaceKit.counters()
            let primary = InterfaceKit.primaryInterface()
            let services = InterfaceKit.vpnServices()
            let wifi = InterfaceKit.wifi()
            let dns = InterfaceKit.dnsServers()
            let proxies = InterfaceKit.proxies()
            var list: [NetInterface] = []
            for (name, c) in counters {
                let kind = InterfaceKit.kind(name: name, scType: sc[name]?.1)
                let a = addrs[name] ?? ([], [])
                // Hide idle virtual interfaces without addresses
                if (kind == .other || kind == .vpn || kind == .bridge) && a.0.isEmpty && c.0 == 0 { continue }
                if kind == .vpn && a.0.isEmpty && !a.1.contains(where: { !$0.lowercased().hasPrefix("fe80") }) && c.0 < 1_000_000 { continue }
                var display = sc[name]?.0 ?? name
                if kind == .vpn { display = String(localized: "VPN tunnel") }
                if kind == .loopback { display = "Loopback" }
                if kind == .awdl { display = name.hasPrefix("awdl") ? "AirDrop (AWDL)" : String(localized: "Low-latency Wi‑Fi (LLW)") }
                list.append(NetInterface(name: name, displayName: display, kind: kind, ipv4: a.0, ipv6: a.1,
                                         bytesIn: c.0, bytesOut: c.1, isUp: c.7, isPrimary: name == primary))
            }
            list.sort { ($0.isPrimary ? 0 : 1, $0.kind.rawValue, $0.name) < ($1.isPrimary ? 0 : 1, $1.kind.rawValue, $1.name) }
            let connected = services.filter { $0.isConnected }
            var vpnIfaces = Set<String>()
            for i in list where i.kind == .vpn && (!i.ipv4.isEmpty) { vpnIfaces.insert(i.name) }
            let vpnActive = !connected.isEmpty || (primary.map { $0.hasPrefix("utun") || $0.hasPrefix("ipsec") || $0.hasPrefix("ppp") } ?? false)
            var state = VPNState()
            state.active = vpnActive
            state.interfaces = vpnIfaces
            state.services = services
            state.connectedProviderIDs = connected.map { $0.providerID }
            state.primaryInterface = primary
            state.carrierName = connected.first?.name
            let kinds = Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0.kind) })
            await MainActor.run {
                guard let self else { return }
                self.engineQueue.async {
                    let changed = self.engine.vpn.active != state.active
                    self.engine.vpn = state
                    self.engine.ifaceKinds = kinds
                    if changed { self.engine.invalidateClassification() }
                }
                UIBeat.shared.post { [weak self] in
                    guard let self else { return }
                    let old = self.interfaces
                    self.interfaces = list.map { n in
                        var x = n
                        if let o = old.first(where: { $0.name == n.name }) { x.inRate = o.inRate; x.outRate = o.outRate }
                        return x
                    }
                    self.vpn = state
                    self.wifi = wifi
                    self.dnsServers = dns
                    self.proxies = proxies
                }
            }
        }
    }

    func runDiagnostics(speedTest: Bool) {
        guard !diagnosticsRunning else { return }
        diagnosticsRunning = true
        let wifi = self.wifi
        let vpnActive = vpn.active
        let top = Array(apps.prefix(10))
        Task.detached(priority: .userInitiated) {
            let report = NetDiagnostics.run(includeSpeedTest: speedTest, wifi: wifi, vpnActive: vpnActive, topApps: top)
            await MainActor.run { [weak self] in
                self?.lastDiagnostics = report
                self?.diagnosticsRunning = false
            }
        }
    }

    func app(_ key: String) -> NetAppUsage? { snapshot.apps.first { $0.id == key } }
    func flows(for appKey: String) -> [FlowInfo] { snapshot.flows.filter { $0.appKey == appKey } }

    /// Aggregated domains across all apps (current session).
    var domains: [(domain: String, bytes: Int64, apps: [String], category: TrafficCategory)] {
        var map: [String: (Int64, Set<String>, TrafficCategory)] = [:]
        for a in snapshot.apps where !a.isVPNCarrier {
            for h in a.hosts {
                let d = h.host.contains("(") ? h.host : IPKit.baseDomain(h.host)
                var e = map[d] ?? (0, [], h.category)
                e.0 += h.total
                e.1.insert(a.name)
                map[d] = e
            }
        }
        return map.map { (domain: $0.key, bytes: $0.value.0, apps: Array($0.value.1).sorted(), category: $0.value.2) }
            .sorted { $0.bytes > $1.bytes }
    }
}
