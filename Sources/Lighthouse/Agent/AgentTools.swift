import Foundation
import AppKit

/// One capability exposed to AI agents (MCP clients and the built-in DeepSeek assistant).
struct AgentTool {
    enum Kind { case read, action, ui }
    let name: String
    let title: String
    let description: String
    let schema: JSONValue
    let kind: Kind
    let handler: @MainActor (JSONValue, AgentContext) async throws -> JSONValue
}

struct AgentContext {
    let agentName: String
    let session: AgentSession?
    let app: AppModel

    /// Every action goes through this: an approval card inside Lighthouse, never in a chat window.
    @MainActor
    func approve(_ title: String, _ detail: String, risk: Int, symbol: String = "hand.raised.fill") async -> ApprovalResult {
        if let session { session.note(String(localized: "Waiting for approval: \(title)")) }
        return await app.agent.requestApproval(agent: agentName, title: title, detail: detail, risk: risk, symbol: symbol)
    }
}

struct ToolError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - JSON helpers

enum J {
    static func s(_ v: String?) -> JSONValue { v.map { .string($0) } ?? .null }
    static func n(_ v: Double) -> JSONValue { .number((v * 100).rounded() / 100) }
    static func n(_ v: Int) -> JSONValue { .number(Double(v)) }
    static func n(_ v: Int64) -> JSONValue { .number(Double(v)) }
    static func b(_ v: Bool) -> JSONValue { .bool(v) }
    static func bytes(_ v: Int64) -> JSONValue { .string(Fmt.bytes(v)) }
    static func bytes(_ v: UInt64) -> JSONValue { .string(Fmt.bytes(v)) }
    static func rate(_ v: Double) -> JSONValue { .string(Fmt.rate(v)) }
    static func date(_ d: Date?) -> JSONValue {
        guard let d else { return .null }
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return .string(f.string(from: d))
    }
    static func arr<T>(_ xs: [T], _ f: (T) -> JSONValue) -> JSONValue { .array(xs.map(f)) }

    static func schema(_ props: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) })]
    }
    static func str(_ d: String) -> JSONValue { ["type": "string", "description": .string(d)] }
    static func int(_ d: String) -> JSONValue { ["type": "integer", "description": .string(d)] }
    static func num(_ d: String) -> JSONValue { ["type": "number", "description": .string(d)] }
    static func bool(_ d: String) -> JSONValue { ["type": "boolean", "description": .string(d)] }
    static func oneOf(_ values: [String], _ d: String) -> JSONValue { ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(d)] }
    static func strings(_ d: String) -> JSONValue { ["type": "array", "items": ["type": "string"], "description": .string(d)] }
}

extension JSONValue {
    func str(_ k: String) -> String? { self[k]?.stringValue }
    func int(_ k: String) -> Int? { self[k]?.intValue ?? self[k]?.stringValue.flatMap { Int($0) } }
    func dbl(_ k: String) -> Double? { self[k]?.doubleValue ?? self[k]?.stringValue.flatMap { Double($0) } }
    func flag(_ k: String) -> Bool? { self[k]?.boolValue }
}

// MARK: - Registry

@MainActor
enum AgentTools {
    /// Only the tools of installed modules: a removed module's abilities disappear from the Assistant and from MCP.
    static func all(_ app: AppModel) -> [AgentTool] {
        (readTools(app) + actionTools(app) + uiTools(app)).filter { t in
            guard let m = module[t.name] else { return true }
            return app.isInstalled(m)
        } + StudioTools.all(app)
    }

    /// The built-in assistant (DeepSeek) gets no Studio tools: those read module code, which only MCP clients the user
    /// connected for module work may see.
    static func forAssistant(_ app: AppModel) -> [AgentTool] {
        let studio = Set(StudioTools.all(app).map(\.name))
        return all(app).filter { !studio.contains($0.name) }
    }

    /// The module a tool belongs to; tools not listed are the app's own (overview, activity, asking, showing).
    static let module: [String: LHModule] = [
        "list_apps_by_resource": .performance, "get_app_details": .performance, "list_processes": .performance, "get_process": .performance,
        "quit_app": .performance, "kill_process": .performance, "pause_process": .performance, "set_process_priority": .performance,
        "purge_memory": .performance,
        "get_network_overview": .network, "get_app_network_usage": .network, "list_connections": .network, "list_domains": .network,
        "get_network_history": .network, "run_network_diagnostics": .network, "flush_dns": .network,
        "block_app_network": .network, "limit_app_network": .network, "remove_network_rules": .network, "list_rules": .network,
        "block_domain": .rules, "unblock_domain": .rules, "add_alert_rule": .rules,
        "get_security_overview": .security, "list_startup_items": .security, "list_browser_extensions": .security,
        "list_privacy_permissions": .security, "disable_startup_item": .security,
        "list_devices": .devices, "disconnect_bluetooth_device": .devices,
        "get_storage_overview": .storage, "scan_storage": .storage, "get_folder_contents": .storage, "get_cleanup_suggestions": .storage,
        "find_large_files": .storage, "get_file_info": .storage, "move_to_trash": .storage, "list_installed_apps": .storage,
    ]

    // MARK: Lookups

    static func group(_ app: AppModel, _ q: String?) -> AppGroup? {
        guard let q = q?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return nil }
        let l = q.lowercased()
        let gs = app.processes.groups
        return gs.first { $0.id == q } ?? gs.first { $0.name.lowercased() == l } ?? gs.first { $0.bundleID?.lowercased() == l }
            ?? gs.filter { $0.name.lowercased().contains(l) }.max { $0.cpu + Double($0.memory) / 1e9 < $1.cpu + Double($1.memory) / 1e9 }
    }

    static func netApp(_ app: AppModel, _ q: String?) -> NetAppUsage? {
        guard let q = q?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return nil }
        let l = q.lowercased()
        let a = app.network.apps
        return a.first { $0.id == q } ?? a.first { $0.name.lowercased() == l } ?? a.first { $0.bundleID?.lowercased() == l } ?? a.first { $0.name.lowercased().contains(l) }
    }

    static func groupJSON(_ g: AppGroup) -> JSONValue {
        ["id": .string(g.id), "name": .string(g.name), "bundle_id": J.s(g.bundleID), "path": J.s(g.path.map(AIPrivacy.path)),
         "processes": J.n(g.processCount), "cpu_percent": J.n(CPUScale.share(g.cpu)), "gpu_percent": J.n(g.gpu), "memory": J.bytes(g.memory),
         "energy_mw": J.n(g.power), "wakeups_per_s": J.n(g.wakeups), "disk_read": J.rate(g.diskReadRate), "disk_write": J.rate(g.diskWriteRate),
         "net_down": J.rate(g.netInRate), "net_up": J.rate(g.netOutRate), "apple": J.b(g.isApple), "rosetta": J.b(g.isTranslated)]
    }

    static func netAppJSON(_ a: NetAppUsage, detail: Bool = false) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(a.id), "name": .string(a.name), "download_now": J.rate(a.inRate), "upload_now": J.rate(a.outRate),
                                      "today_down": J.bytes(a.todayIn), "today_up": J.bytes(a.todayOut), "today_local_network": J.bytes(a.todayLocal),
                                      "session_total": J.bytes(a.sessionTotal),
                                      "connections": J.n(a.connectionCount), "is_vpn_app": J.b(a.isVPNCarrier), "flows_via_vpn": J.n(a.vpnFlows), "flows_bypassing_vpn": J.n(a.bypassFlows)]
        o["categories"] = J.arr(Array(a.categories.prefix(detail ? 20 : 4))) { c in
            ["category": .string(c.category.title), "down": J.bytes(c.bytesIn), "up": J.bytes(c.bytesOut), "top": J.s(c.topLabel)]
        }
        if detail {
            o["hosts"] = J.arr(Array(a.hosts.prefix(40))) { h in
                ["host": .string(h.host), "category": .string(h.category.title), "label": J.s(h.label), "down": J.bytes(h.bytesIn), "up": J.bytes(h.bytesOut), "org": J.s(h.org)]
            }
        }
        return .object(o)
    }

    static func flowJSON(_ f: FlowInfo) -> JSONValue {
        ["app": .string(f.appName), "process": .string(f.procName), "pid": J.n(Int(f.pid)), "proto": .string(f.proto),
         "remote": .string(f.displayRemote), "remote_ip": .string(f.remoteAddr), "port": J.n(f.remotePort), "service": J.s(f.service),
         "org": J.s(f.org), "category": .string(f.category.title), "interface": .string(f.iface), "via_vpn": J.b(f.viaVPN), "bypasses_vpn": J.b(f.bypassesVPN),
         "down_now": J.rate(f.inRate), "up_now": J.rate(f.outRate), "total_down": J.bytes(f.bytesIn), "total_up": J.bytes(f.bytesOut),
         "rtt_ms": f.rtt.map { J.n($0) } ?? .null, "state": .string(f.state)]
    }

    // MARK: Read tools

    static func readTools(_ app: AppModel) -> [AgentTool] {
        [
            AgentTool(name: "get_system_overview", title: String(localized: "Reading the system overview"),
                      description: "Overall Mac health: health score, CPU/GPU/memory/disk/battery/thermal state, current network speed, top resource consumers and Lighthouse's current insights. Every CPU percent (total, apps, processes) is a share of the whole Mac: 100 = every core busy. Start here.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let a = ctx.app, s = a.system.snapshot, m = s.memory
                let groups = a.processes.groups
                return [
                    "health": ["overall": J.n(a.health.overall), "performance": J.n(a.health.performance), "network": J.n(a.health.network),
                               "storage": J.n(a.health.storage), "security": J.n(a.health.security), "summary": .string(a.health.summary)],
                    "machine": ["chip": .string(a.system.chipName), "model": .string(a.system.modelID), "os": .string(OSInfo.display),
                                "uptime": .string(Fmt.duration(Date().timeIntervalSince(s.bootTime)))],
                    "cpu": ["total_percent": J.n(s.cpuTotal), "efficiency_cores": J.n(s.eCoreLoad), "performance_cores": J.n(s.pCoreLoad),
                            "load_avg_1m": J.n(s.loadAvg.0), "processes": J.n(a.processes.processes.count), "threads": J.n(a.processes.threadCount)],
                    "memory": ["total": J.bytes(m.total), "used": J.bytes(m.used), "apps": J.bytes(m.app), "wired": J.bytes(m.wired), "compressed": J.bytes(m.compressed),
                               "cached_files": J.bytes(m.cached), "swap_used": J.bytes(m.swapUsed), "pressure": .string(a.system.memoryPressureText)],
                    "gpu": ["model": .string(s.gpu.model), "utilization_percent": J.n(s.gpu.utilization)],
                    "disk_io": ["read": J.rate(s.diskReadRate), "write": J.rate(s.diskWriteRate)],
                    "thermal": .string(a.system.thermalText),
                    "battery": s.battery.present ? ["percent": J.n(s.battery.percent), "charging": J.b(s.battery.isCharging), "health_percent": J.n(s.battery.healthPercent), "cycles": J.n(s.battery.cycleCount)] : .null,
                    "network_now": ["download": J.rate(a.network.snapshot.appsInRate), "upload": J.rate(a.network.snapshot.appsOutRate), "vpn_active": J.b(a.network.vpn.active),
                                    "wifi": J.s(a.network.wifi.flatMap { $0.connected ? String(localized: "connected") : nil })],
                    "top_cpu": .array(groups.sorted { $0.cpu > $1.cpu }.prefix(5).map(groupJSON)),
                    "top_memory": .array(groups.sorted { $0.memory > $1.memory }.prefix(5).map(groupJSON)),
                    "top_network": .array(a.network.apps.sorted { $0.totalRate > $1.totalRate }.prefix(5).map { netAppJSON($0) }),
                    "insights": J.arr(a.insights) { i in ["severity": J.n(i.severity.rawValue), "area": .string(i.area.title), "title": .string(i.title), "detail": .string(i.detail)] },
                    "helper_installed": J.b(a.helper.isConnected),
                ]
            },
            AgentTool(name: "list_apps_by_resource", title: String(localized: "Sorting apps by resource use"),
                      description: "Running applications (processes grouped by app) sorted by a resource. Use to find what slows the Mac or drains battery.",
                      schema: J.schema(["sort_by": J.oneOf(["cpu", "memory", "gpu", "energy", "disk", "network", "wakeups"], "Resource to sort by"), "limit": J.int("Max results (default 15)")]),
                      kind: .read) { args, ctx in
                let by = args.str("sort_by") ?? "cpu"
                let key: (AppGroup) -> Double = {
                    switch by {
                    case "memory": return { Double($0.memory) }
                    case "gpu": return { $0.gpu }
                    case "energy": return { $0.power }
                    case "disk": return { $0.diskReadRate + $0.diskWriteRate }
                    case "network": return { $0.netInRate + $0.netOutRate }
                    case "wakeups": return { $0.wakeups }
                    default: return { $0.cpu }
                    }
                }()
                return ["apps": .array(ctx.app.processes.groups.sorted { key($0) > key($1) }.prefix(args.int("limit") ?? 15).map(groupJSON))]
            },
            AgentTool(name: "get_app_details", title: String(localized: "Looking at app details"),
                      description: "Everything about one app: its processes (with roles like renderer/GPU/network helpers), resource use, code signature, network usage by category and destination, and active rules.",
                      schema: J.schema(["app": J.str("App id or name, e.g. 'Discord'")], required: ["app"]), kind: .read) { args, ctx in
                let a = ctx.app
                let g = group(a, args.str("app"))
                let n = netApp(a, args.str("app")) ?? g.flatMap { gg in a.network.apps.first { $0.name == gg.name || $0.path == gg.path } }
                guard g != nil || n != nil else { throw ToolError(message: String(localized: "No running app named '\(args.str("app") ?? "")' was found.")) }
                var o: [String: JSONValue] = [:]
                if let g {
                    o["resources"] = groupJSON(g)
                    o["processes"] = .array(a.processes.processes(in: g.id).sorted { $0.cpu > $1.cpu }.prefix(40).map { p in
                        ["pid": J.n(Int(p.pid)), "name": .string(p.name), "role": J.s(p.identity.role), "cpu_percent": J.n(CPUScale.share(p.cpu)), "memory": J.bytes(p.memory), "threads": J.n(p.threads), "user": .string(p.user)]
                    })
                    if let path = g.path ?? a.processes.processes(in: g.id).first?.identity.path {
                        let sig = SignatureCache.shared.lookupSync(path)
                        o["signature"] = ["kind": .string(sig.label), "team": J.s(sig.teamID), "authority": J.s(sig.authority), "notarized": sig.notarized.map { J.b($0) } ?? .null]
                    }
                }
                if let n { o["network"] = netAppJSON(n, detail: true) }
                let paths = [g?.path, n?.path].compactMap { $0 }
                o["rules"] = J.arr(a.rules.rules(forPaths: paths)) { r in ["id": .string(r.id), "action": .string(r.action.rawValue), "down_kbps": r.downKbps.map { J.n($0) } ?? .null, "up_kbps": r.upKbps.map { J.n($0) } ?? .null, "enabled": J.b(r.enabled)] }
                return .object(o)
            },
            AgentTool(name: "list_processes", title: String(localized: "Listing processes"),
                      description: "Individual processes (not grouped) with pid, owner, cpu, memory, energy, disk and network rates. Optional name filter.",
                      schema: J.schema(["sort_by": J.oneOf(["cpu", "memory", "energy", "disk", "network", "threads"], "Sort key"), "filter": J.str("Substring of process name"), "limit": J.int("Default 25")]),
                      kind: .read) { args, ctx in
                var ps = ctx.app.processes.processes
                if let f = args.str("filter")?.lowercased(), !f.isEmpty { ps = ps.filter { $0.name.lowercased().contains(f) || $0.identity.execName.lowercased().contains(f) } }
                switch args.str("sort_by") ?? "cpu" {
                case "memory": ps.sort { $0.memory > $1.memory }
                case "energy": ps.sort { $0.power > $1.power }
                case "disk": ps.sort { $0.diskReadRate + $0.diskWriteRate > $1.diskReadRate + $1.diskWriteRate }
                case "network": ps.sort { $0.netInRate + $0.netOutRate > $1.netInRate + $1.netOutRate }
                case "threads": ps.sort { $0.threads > $1.threads }
                default: ps.sort { $0.cpu > $1.cpu }
                }
                return ["processes": .array(ps.prefix(args.int("limit") ?? 25).map { p in
                    ["pid": J.n(Int(p.pid)), "name": .string(p.name), "app": .string(p.identity.groupName), "role": J.s(p.identity.role), "user": .string(p.user),
                     "cpu_percent": J.n(CPUScale.share(p.cpu)), "memory": J.bytes(p.memory), "energy_mw": J.n(p.power), "disk_write": J.rate(p.diskWriteRate), "net_down": J.rate(p.netInRate), "net_up": J.rate(p.netOutRate)]
                })]
            },
            AgentTool(name: "get_process", title: String(localized: "Looking at the process"),
                      description: "Details of a process by pid: executable path, arguments (home folder masked), parent, start time, signature and Lighthouse's knowledge-base explanation.",
                      schema: J.schema(["pid": J.int("Process id")], required: ["pid"]), kind: .read) { args, ctx in
                guard let pid = args.int("pid").map(Int32.init), let p = ctx.app.processes.process(pid) else { throw ToolError(message: String(localized: "Process not found.")) }
                let k = KnownProcesses.lookup(p.identity.execName)
                let sig = p.identity.path.map { SignatureCache.shared.lookupSync($0) }
                return ["pid": J.n(Int(pid)), "name": .string(p.name), "executable": J.s(p.identity.path.map(AIPrivacy.path)),
                        "arguments": .array(p.identity.args.prefix(12).map { .string(AIPrivacy.text($0)) }), "parent_pid": J.n(Int(p.ppid)),
                        "parent": .string(IdentityCache.shared.identity(pid: p.ppid).displayName), "user": .string(p.user),
                        "started": J.date(p.startTime), "cpu_percent": J.n(CPUScale.share(p.cpu)), "memory": J.bytes(p.memory), "threads": J.n(p.threads),
                        "signature": J.s(sig?.label), "team_id": J.s(sig?.teamID),
                        "known": k.map { ["friendly_name": .string($0.friendly), "summary": .string($0.summary), "busy_reason": J.s($0.busyReason)] } ?? .null]
            },
            AgentTool(name: "get_network_overview", title: String(localized: "Reading the network state"),
                      description: "Current internet usage: total speed, today's usage, top apps, VPN state and carrier, Wi‑Fi quality, DNS servers, proxies and interfaces.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let n = ctx.app.network
                let w = n.wifi
                return ["download_now": J.rate(n.snapshot.appsInRate), "upload_now": J.rate(n.snapshot.appsOutRate),
                        "today_down": J.bytes(n.snapshot.todayIn), "today_up": J.bytes(n.snapshot.todayOut),
                        "today_local_network": J.bytes(n.snapshot.todayLocal),
                        "top_apps": .array(n.apps.sorted { $0.todayTotal > $1.todayTotal }.prefix(12).map { netAppJSON($0) }),
                        "vpn": ["active": J.b(n.vpn.active), "interfaces": .array(n.vpn.interfaces.sorted().map { .string($0) }), "carrier_app": J.s(n.vpn.carrierName),
                                "services": J.arr(n.vpn.services) { ["name": .string($0.name), "status": .string($0.status)] }],
                        "wifi": w.map { ["connected": J.b($0.connected), "rssi_dbm": J.n($0.rssi), "noise_dbm": J.n($0.noise), "quality": .string($0.quality), "band": .string($0.band), "channel": J.n($0.channel), "tx_rate_mbps": J.n($0.txRate), "security": .string($0.security)] } ?? .null,
                        "dns_servers": .array(n.dnsServers.map { .string($0) }),
                        "proxies": .object(n.proxies.mapValues { .string($0) }),
                        "interfaces": J.arr(n.interfaces.filter(\.isUp)) { i in ["name": .string(i.name), "kind": .string(i.kind.title), "down": J.rate(i.inRate), "up": J.rate(i.outRate), "primary": J.b(i.isPrimary)] }]
            },
            AgentTool(name: "get_app_network_usage", title: String(localized: "Breaking down the app's internet use"),
                      description: "Breaks one app's traffic into categories (voice/video, updates, streaming, telemetry, ads…) and destinations, e.g. what inside Discord uses the data.",
                      schema: J.schema(["app": J.str("App id or name")], required: ["app"]), kind: .read) { args, ctx in
                guard let a = netApp(ctx.app, args.str("app")) else { throw ToolError(message: String(localized: "This app has no network activity or was not found.")) }
                var o = netAppJSON(a, detail: true)
                if case .object(var d) = o {
                    d["live_connections"] = .array(ctx.app.network.flows(for: a.id).sorted { $0.totalBytes > $1.totalBytes }.prefix(25).map(flowJSON))
                    o = .object(d)
                }
                return o
            },
            AgentTool(name: "list_connections", title: String(localized: "Listing live connections"),
                      description: "Live network connections with destination hostnames (even through VPN), category, interface, VPN status and speed.",
                      schema: J.schema(["app": J.str("Optional app filter"), "only_bypassing_vpn": J.bool("Only flows going around the VPN"), "limit": J.int("Default 40")]),
                      kind: .read) { args, ctx in
                var fl = ctx.app.network.flows.filter { !$0.isListening }
                if let q = args.str("app"), let a = netApp(ctx.app, q) { fl = fl.filter { $0.appKey == a.id } }
                if args.flag("only_bypassing_vpn") == true { fl = fl.filter(\.bypassesVPN) }
                fl.sort { ($0.inRate + $0.outRate, $0.totalBytes) > ($1.inRate + $1.outRate, $1.totalBytes) }
                return ["count": J.n(fl.count), "connections": .array(fl.prefix(args.int("limit") ?? 40).map(flowJSON))]
            },
            AgentTool(name: "list_domains", title: String(localized: "Collecting domains"),
                      description: "Domains this Mac talks to, aggregated across apps, with total data and category.",
                      schema: J.schema(["limit": J.int("Default 40")]), kind: .read) { args, ctx in
                ["domains": .array(ctx.app.network.domains.prefix(args.int("limit") ?? 40).map { d in
                    ["domain": .string(d.domain), "total": J.bytes(d.bytes), "apps": .array(d.apps.map { .string($0) }), "category": .string(d.category.title)]
                })]
            },
            AgentTool(name: "get_network_history", title: String(localized: "Reading network history"),
                      description: "Per-app internet usage over the last N days from Lighthouse's database.",
                      schema: J.schema(["days": J.int("1-120, default 7")]), kind: .read) { args, ctx in
                let days = max(1, min(120, args.int("days") ?? 7))
                let totals = await Task.detached { UsageStore.shared.appTotals(sinceDays: days) }.value
                return ["days": J.n(days), "apps": .array(totals.prefix(30).map { ["name": .string($0.name), "down": J.bytes($0.bytesIn), "up": J.bytes($0.bytesOut), "total": J.bytes($0.total)] })]
            },
            AgentTool(name: "run_network_diagnostics", title: String(localized: "Running network diagnostics"),
                      description: "Measures latency/packet loss to router and internet, DNS speed and optionally download/upload speed; returns findings explaining why the internet is slow.",
                      schema: J.schema(["speed_test": J.bool("Also run a ~15 s speed test (uses data)")]), kind: .read) { args, ctx in
                let n = ctx.app.network
                if !n.diagnosticsRunning { n.runDiagnostics(speedTest: args.flag("speed_test") ?? false) }
                for _ in 0..<180 where n.diagnosticsRunning { try await Task.sleep(nanoseconds: 500_000_000) }
                guard let r = n.lastDiagnostics else { throw ToolError(message: String(localized: "Diagnostics could not be completed.")) }
                return ["verdict": .string(r.verdict), "download_mbps": r.downloadMbps.map { J.n($0) } ?? .null, "upload_mbps": r.uploadMbps.map { J.n($0) } ?? .null,
                        "dns_ms": r.dnsMs.map { J.n($0) } ?? .null, "responsiveness_rpm": r.responsivenessRPM.map { J.n($0) } ?? .null,
                        "pings": J.arr(r.pings) { ["target": .string($0.label), "avg_ms": $0.avgMs.map { J.n($0) } ?? .null, "loss_percent": J.n($0.lossPercent)] },
                        "findings": J.arr(r.findings) { ["severity": J.n($0.severity), "title": .string($0.title), "detail": .string($0.detail)] }]
            },
            AgentTool(name: "get_security_overview", title: String(localized: "Checking security"),
                      description: "Security posture (SIP, Gatekeeper, FileVault, firewall, XProtect, sharing), risky startup items, suspicious running processes, extensions and MDM status.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let s = ctx.app.security
                return ["score": J.n(s.score),
                        "checks": J.arr(s.posture) { ["check": .string($0.title), "value": .string($0.value), "status": .string([String(localized: "good"), String(localized: "info"), String(localized: "warning"), String(localized: "bad")][$0.status.rawValue]), "detail": .string($0.detail)] },
                        "risky_startup_items": J.arr(s.launchItems.filter { $0.riskLevel >= 1 }) { ["name": .string($0.displayName), "label": .string($0.label), "risk": .string($0.riskTitle), "reasons": .array($0.reasons.map { .string($0) })] },
                        "suspicious_processes": J.arr(s.suspiciousProcesses) { ["pid": J.n(Int($0.pid)), "name": .string($0.name), "reason": .string($0.reason), "level": J.n($0.level)] },
                        "system_extensions": J.arr(s.systemExtensions) { ["name": .string($0.name), "type": .string($0.category), "enabled": J.b($0.enabled)] },
                        "third_party_kexts": .array(s.kernelExtensions.map { .string($0) }),
                        "browser_extensions_count": J.n(s.browserExtensions.count),
                        "mdm": J.s(s.profilesSummary)]
            },
            AgentTool(name: "list_startup_items", title: String(localized: "Listing startup items"),
                      description: "LaunchAgents/LaunchDaemons (things that start automatically) with owner app, signature, risk score and reasons.",
                      schema: J.schema(["only_risky": J.bool("Only medium/high risk")]), kind: .read) { args, ctx in
                var items = ctx.app.security.launchItems
                if args.flag("only_risky") == true { items = items.filter { $0.riskLevel >= 1 } }
                return ["items": J.arr(items) { i in
                    ["id": .string(i.id), "label": .string(i.label), "owner": J.s(i.ownerApp), "scope": .string(i.scope.title), "executable": J.s(i.executable.map(AIPrivacy.path)),
                     "signature": J.s(i.signing?.label), "running": J.b(i.isRunning), "disabled": J.b(i.disabled), "risk": .string(i.riskTitle), "risk_score": J.n(i.riskScore),
                     "reasons": .array(i.reasons.map { .string($0) })]
                }]
            },
            AgentTool(name: "list_browser_extensions", title: String(localized: "Looking at browser extensions"),
                      description: "Installed Chrome/Brave/Edge/Arc/Firefox/Safari extensions with their powerful permissions.",
                      schema: J.schema(), kind: .read) { _, ctx in
                ["extensions": J.arr(ctx.app.security.browserExtensions) { e in
                    ["browser": .string(e.browser), "name": .string(e.name), "version": .string(e.version), "enabled": J.b(e.enabled),
                     "powerful_permissions": .array(e.powerful.map { .string($0) }), "installed": J.date(e.installed)]
                }]
            },
            AgentTool(name: "list_privacy_permissions", title: String(localized: "Reading privacy permissions"),
                      description: "Which apps have camera, microphone, screen recording, accessibility, full disk access, etc. (needs Full Disk Access).",
                      schema: J.schema(["service": J.str(String(localized: "Optional filter, e.g. 'Camera' or 'Microphone'"))]), kind: .read) { args, ctx in
                var t = ctx.app.security.tcc
                if let s = args.str("service")?.lowercased(), !s.isEmpty { t = t.filter { $0.serviceTitle.lowercased().contains(s) || $0.service.lowercased().contains(s) } }
                return ["available": J.b(ctx.app.security.tccAvailable),
                        "permissions": J.arr(t) { ["permission": .string($0.serviceTitle), "app": .string($0.clientName), "allowed": J.b($0.allowed), "changed": J.date($0.modified)] }]
            },
            AgentTool(name: "list_devices", title: String(localized: "Scanning devices"),
                      description: "Bluetooth devices (with battery levels), USB devices, audio devices, which apps use the microphone, camera state and displays.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let d = ctx.app.devices
                return ["bluetooth_on": J.b(d.controller.poweredOn),
                        "bluetooth": J.arr(d.bluetooth) { b in ["name": .string(b.name), "address": .string(b.address), "connected": J.b(b.connected), "type": J.s(b.minorType), "vendor": J.s(b.vendorName), "rssi": b.rssi.map { J.n($0) } ?? .null, "battery": .array(b.batteries.map { ["part": .string($0.label), "percent": J.n($0.percent)] })] },
                        "usb": J.arr(d.usb.filter { !$0.isBus }) { ["name": .string($0.name), "vendor": J.s($0.vendor), "speed": J.s($0.speed), "power": J.s($0.power)] },
                        "audio_devices": J.arr(d.audioDevices) { ["name": .string($0.name), "input": J.b($0.hasInput), "output": J.b($0.hasOutput), "default_in": J.b($0.isDefaultInput), "default_out": J.b($0.isDefaultOutput), "in_use": J.b($0.inUse), "transport": .string($0.transport)] },
                        "microphone_users": J.arr(d.micClients) { ["app": .string($0.name), "pid": J.n(Int($0.pid))] },
                        "camera_in_use": J.b(d.cameraInUse),
                        "displays": J.arr(d.displays) { ["name": .string($0.name), "resolution": .string("\($0.width)×\($0.height)"), "refresh_hz": J.n($0.refresh), "builtin": J.b($0.builtin)] }]
            },
            AgentTool(name: "get_storage_overview", title: String(localized: "Reading the storage overview"),
                      description: "Disks with used/free/purgeable space, current scan status, and the smart-cleanup summary per category.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let s = ctx.app.storage
                return ["volumes": J.arr(s.volumes) { v in ["name": .string(v.name), "total": J.bytes(v.total), "used": J.bytes(v.used), "free": J.bytes(v.available), "purgeable": J.bytes(v.purgeable), "internal": J.b(v.isInternal)] },
                        "scan": ["target": J.s(s.target.map { AIPrivacy.path($0.path) }), "scanning": J.b(s.scanning), "files": J.n(s.progress.files), "bytes": J.bytes(s.progress.bytes), "done": J.b(s.tree != nil)],
                        "cleanup": J.arr(s.cleanupGroups) { g in ["category": .string(g.kind.title), "total": J.bytes(g.total), "items": J.n(g.items.count), "lowest_risk": .string(g.risk.title)] },
                        "safe_to_clean_total": J.bytes(s.safeCleanupTotal)]
            },
            AgentTool(name: "scan_storage", title: String(localized: "Scanning the disk"),
                      description: "Starts a storage scan (read-only). Paths: '/' for the whole startup disk, '~' for home, or a folder. Optionally waits for completion (up to 3 minutes).",
                      schema: J.schema(["path": J.str("Folder to scan; '/' or '~' allowed"), "wait": J.bool("Wait until the scan finishes")]), kind: .read) { args, ctx in
                let s = ctx.app.storage
                var p = args.str("path") ?? "/"
                if p == "~" || p.isEmpty { p = NSHomeDirectory() } else if p.hasPrefix("~/") { p = NSHomeDirectory() + p.dropFirst(1) }
                let target = p == "/" ? ScanTarget(path: "/System/Volumes/Data", name: "Macintosh HD", symbol: "internaldrive") : ScanTarget(path: p, name: (p as NSString).lastPathComponent, symbol: "folder")
                guard FileManager.default.fileExists(atPath: target.path) else { throw ToolError(message: String(localized: "Folder not found.")) }
                ctx.app.section = .storage
                s.tab = .map
                s.scan(target)
                if args.flag("wait") == true {
                    for _ in 0..<360 where s.scanning { try await Task.sleep(nanoseconds: 500_000_000) }
                }
                return ["scanning": J.b(s.scanning), "files": J.n(s.progress.files), "bytes": J.bytes(s.progress.bytes)]
            },
            AgentTool(name: "get_folder_contents", title: String(localized: "Looking at the folder's contents"),
                      description: "Largest items inside a folder with sizes and last-modified/opened dates (from the latest scan when available). Names only, never contents.",
                      schema: J.schema(["path": J.str("Folder path ('~' allowed)"), "limit": J.int("Default 30")], required: ["path"]), kind: .read) { args, ctx in
                var p = args.str("path") ?? "~"
                if p == "~" { p = NSHomeDirectory() } else if p.hasPrefix("~/") { p = NSHomeDirectory() + p.dropFirst(1) }
                let limit = args.int("limit") ?? 30
                let s = ctx.app.storage
                if let tree = s.tree, let i = tree.index(of: p) ?? tree.index(of: "/System/Volumes/Data" + p) {
                    let kids = tree.sortedChildren(i).filter { !tree.isDeleted($0) }.prefix(limit)
                    return ["path": .string(AIPrivacy.path(p)), "total": J.bytes(tree.size[Int(i)]), "items": .array(kids.map { k in
                        ["name": .string(tree.name(k)), "folder": J.b(tree.isDir(k)), "size": J.bytes(tree.size[Int(k)]), "modified": J.date(tree.modified(k)), "accessed": J.date(tree.accessed(k)), "ai_verdict": J.s(s.aiVerdicts[s.realPath(k)]?.verdict)]
                    })]
                }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []
                guard !names.isEmpty else { throw ToolError(message: String(localized: "The folder is empty or cannot be read.")) }
                let measured = await Task.detached { names.prefix(200).map { n in (n, PathSize.measure(p + "/" + n, limitSeconds: 2)) } }.value
                return ["path": .string(AIPrivacy.path(p)), "items": .array(measured.sorted { $0.1.size > $1.1.size }.prefix(limit).map { n, m in
                    ["name": .string(n), "size": J.bytes(m.size), "newest_change": J.date(m.newest), "files": J.n(m.count)]
                })]
            },
            AgentTool(name: "get_cleanup_suggestions", title: String(localized: "Preparing cleanup suggestions"),
                      description: "Lighthouse's smart cleanup findings (caches, logs, leftovers of uninstalled apps, old downloads, unused apps, iOS backups…) with risk level and explanation.",
                      schema: J.schema(["limit": J.int("Items per category, default 8")]), kind: .read) { args, ctx in
                let s = ctx.app.storage
                if s.cleanupGroups.isEmpty && !s.cleanupRunning { s.runCleanupAnalysis() }
                for _ in 0..<240 where s.cleanupRunning { try await Task.sleep(nanoseconds: 500_000_000) }
                let lim = args.int("limit") ?? 8
                return ["groups": J.arr(s.cleanupGroups) { g in
                    ["category": .string(g.kind.title), "total": J.bytes(g.total), "items": .array(g.items.prefix(lim).map { i in
                        ["path": .string(AIPrivacy.path(i.path)), "title": .string(i.title), "detail": .string(i.detail), "size": J.bytes(i.size), "risk": .string(i.risk.title), "regenerates": J.b(i.regenerates), "owner": J.s(i.ownerApp)]
                    })]
                }]
            },
            AgentTool(name: "find_large_files", title: String(localized: "Looking for large files"),
                      description: "Largest files from the latest storage scan (run scan_storage first).",
                      schema: J.schema(["min_mb": J.int("Minimum size in MB (default 200)"), "limit": J.int("Default 30")]), kind: .read) { args, ctx in
                let s = ctx.app.storage
                guard let tree = s.tree else { throw ToolError(message: String(localized: "Run a scan with scan_storage first.")) }
                let min = Int64(args.int("min_mb") ?? 200) * 1_000_000
                let files = tree.files(minSize: min).sorted { tree.size[Int($0)] > tree.size[Int($1)] }.prefix(args.int("limit") ?? 30)
                return ["files": .array(files.map { i in ["path": .string(AIPrivacy.path(s.realPath(i))), "size": J.bytes(tree.size[Int(i)]), "modified": J.date(tree.modified(i)), "accessed": J.date(tree.accessed(i))] })]
            },
            AgentTool(name: "get_file_info", title: String(localized: "Reading file info"),
                      description: "Metadata of a file/folder: size, created/modified/last-opened dates, where it was downloaded from, which app made/owns it, and Lighthouse's safety note. Never returns contents.",
                      schema: J.schema(["path": J.str("Path ('~' allowed)")], required: ["path"]), kind: .read) { args, _ in
                var p = args.str("path") ?? ""
                if p.hasPrefix("~/") { p = NSHomeDirectory() + p.dropFirst(1) }
                guard FileManager.default.fileExists(atPath: p) else { throw ToolError(message: String(localized: "File not found.")) }
                let d = await Task.detached { FileDetails.load(path: p, treeSize: nil, itemCount: nil) }.value
                return ["path": .string(AIPrivacy.path(d.path)), "kind": .string(d.kind), "folder": J.b(d.isDirectory), "size": J.bytes(d.allocatedSize),
                        "created": J.date(d.created), "modified": J.date(d.modified), "last_opened": J.date(d.lastOpened), "open_count": d.useCount.map { J.n($0) } ?? .null,
                        "downloaded_from": .array(d.whereFrom.prefix(2).map { .string($0) }), "downloaded_by": J.s(d.downloadedBy), "owner_app": J.s(d.ownerApp),
                        "owner_installed": d.ownerInstalled.map { J.b($0) } ?? .null, "note": J.s(d.smartNote), "risk": J.s(d.risk?.title)]
            },
            AgentTool(name: "list_rules", title: String(localized: "Reading rules"),
                      description: "Active per-app internet block/limit rules, blocked domains and alert rules.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let r = ctx.app.rules
                return ["network_rules": J.arr(r.netRules) { x in ["id": .string(x.id), "app": .string(x.appName), "action": .string(x.action == .block ? String(localized: "block") : String(localized: "limit")), "down_kbps": x.downKbps.map { J.n($0) } ?? .null, "up_kbps": x.upKbps.map { J.n($0) } ?? .null, "enabled": J.b(x.enabled)] },
                        "blocked_domains": .array(r.blockedDomains.map { .string($0) }),
                        "alerts": J.arr(r.alertRules) { ["id": .string($0.id), "rule": .string($0.summary), "enabled": J.b($0.enabled)] },
                        "enforcement_available": J.b(ctx.app.helper.isConnected)]
            },
            AgentTool(name: "get_activity_log", title: String(localized: "Reading the activity log"),
                      description: "Recent events recorded by Lighthouse (new apps online, device changes, actions taken, alerts).",
                      schema: J.schema(["limit": J.int("Default 40")]), kind: .read) { args, ctx in
                ["events": .array(ctx.app.activity.events.prefix(args.int("limit") ?? 40).map { e in
                    ["time": J.date(e.time), "area": .string(e.kind.title), "title": .string(AIPrivacy.text(e.title)), "detail": J.s(e.detail.map(AIPrivacy.text)), "by": J.s(e.actor)]
                })]
            },
            AgentTool(name: "list_installed_apps", title: String(localized: "Listing installed apps"),
                      description: "Installed apps with size and when they were last opened; optionally only apps unused for N days.",
                      schema: J.schema(["unused_days": J.int("Only apps not opened for at least this many days")]), kind: .read) { args, ctx in
                let s = ctx.app.storage
                if s.apps.isEmpty { s.loadApps(); for _ in 0..<60 where s.apps.isEmpty { try await Task.sleep(nanoseconds: 500_000_000) } }
                var apps = s.apps
                if let d = args.int("unused_days") { apps = apps.filter { ($0.lastUsed ?? .distantPast) < Date().addingTimeInterval(-Double(d) * 86400) } }
                return ["apps": J.arr(apps) { a in ["name": .string(a.name), "bundle_id": J.s(a.bundleID), "version": J.s(a.version), "size": J.bytes(a.size), "last_opened": J.date(a.lastUsed)] }]
            },
        ]
    }

    // MARK: Action tools (always approval-gated)

    static func denied(_ r: ApprovalResult) -> JSONValue {
        ["status": "denied", "message": .string(String(localized: "The user did not approve this action.") + (r.note.map { String(localized: " User's note: \($0)") } ?? ""))]
    }
    static func done(_ msg: String, note: String? = nil) -> JSONValue {
        ["status": "done", "message": .string(msg + (note.map { String(localized: " (User's note: \($0))") } ?? ""))]
    }

    static func actionTools(_ app: AppModel) -> [AgentTool] {
        [
            AgentTool(name: "quit_app", title: String(localized: "Request to quit an app"),
                      description: "Quits an app (all its processes). Asks the user for approval inside Lighthouse first.",
                      schema: J.schema(["app": J.str("App id or name"), "force": J.bool("Force quit (unsaved work is lost)"), "reason": J.str("Why, shown to the user")], required: ["app"]), kind: .action) { args, ctx in
                guard let g = group(ctx.app, args.str("app")) else { throw ToolError(message: String(localized: "App not found.")) }
                let force = args.flag("force") ?? false
                let r = await ctx.approve(String(localized: "Quit \(g.name)\(force ? String(localized: " by force") : "")?"),
                                          (args.str("reason").map { String(localized: "Reason: \($0)\n") } ?? "") + String(localized: "\(g.processCount) processes · \(TR.cpu(g.cpu)) CPU · \(Fmt.memory(g.memory)) memory.") + (force ? String(localized: "\nUnsaved work will be lost.") : ""),
                                          risk: force ? 2 : 1, symbol: "xmark.app")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.quit(group: g, force: force, actor: ctx.agentName) { throw ToolError(message: e) }
                return done(String(localized: "\(g.name) was quit."), note: r.note)
            },
            AgentTool(name: "kill_process", title: String(localized: "Request to end a process"),
                      description: "Terminates a single process by pid (approval required).",
                      schema: J.schema(["pid": J.int("Process id"), "force": J.bool("SIGKILL instead of SIGTERM"), "reason": J.str("Why")], required: ["pid"]), kind: .action) { args, ctx in
                guard let pid = args.int("pid").map(Int32.init) else { throw ToolError(message: String(localized: "pid required")) }
                let name = IdentityCache.shared.identity(pid: pid).displayName
                let r = await ctx.approve(String(localized: "End \(name) (\(pid))?"), args.str("reason") ?? String(localized: "The process will be ended."), risk: 2, symbol: "xmark.octagon")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.signal(pid: pid, (args.flag("force") ?? false) ? SIGKILL : SIGTERM, actor: ctx.agentName) { throw ToolError(message: e) }
                return done(String(localized: "\(name) was ended."), note: r.note)
            },
            AgentTool(name: "pause_process", title: String(localized: "Request to pause a process"),
                      description: "Pauses (SIGSTOP) or resumes (SIGCONT) a process — useful to temporarily freeze something heavy without quitting it.",
                      schema: J.schema(["pid": J.int("Process id"), "pause": J.bool("true = pause, false = resume")], required: ["pid", "pause"]), kind: .action) { args, ctx in
                guard let pid = args.int("pid").map(Int32.init) else { throw ToolError(message: String(localized: "pid required")) }
                let pause = args.flag("pause") ?? true
                let name = IdentityCache.shared.identity(pid: pid).displayName
                let r = await ctx.approve((pause ? String(localized: "Pause \(name)?") : String(localized: "Resume \(name)?")), pause ? String(localized: "The process freezes and does nothing until it is resumed.") : String(localized: "The process continues where it left off."), risk: 1, symbol: pause ? "pause.circle" : "play.circle")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.signal(pid: pid, pause ? SIGSTOP : SIGCONT, actor: ctx.agentName) { throw ToolError(message: e) }
                return done(pause ? String(localized: "\(name) paused.") : String(localized: "\(name) resumed."), note: r.note)
            },
            AgentTool(name: "set_process_priority", title: String(localized: "Request to change priority"),
                      description: "Lowers or restores a process' CPU priority; 'background' moves it to efficiency cores only.",
                      schema: J.schema(["pid": J.int("Process id"), "mode": J.oneOf(["low", "normal", "background", "foreground"], "Priority mode")], required: ["pid", "mode"]), kind: .action) { args, ctx in
                guard let pid = args.int("pid").map(Int32.init) else { throw ToolError(message: String(localized: "pid required")) }
                let mode = args.str("mode") ?? "low"
                let name = IdentityCache.shared.identity(pid: pid).displayName
                let r = await ctx.approve(String(localized: "Change the priority of \(name)?"), String(localized: "New mode: \(["low": String(localized: "low priority"), "normal": "normal", "background": String(localized: "background (efficiency cores)"), "foreground": String(localized: "back to normal")][mode] ?? mode)"), risk: 0, symbol: "dial.low")
                guard r.isApproved else { return denied(r) }
                var err: String?
                switch mode {
                case "background": err = await ctx.app.setBackground(pid: pid, on: true, actor: ctx.agentName)
                case "foreground": err = await ctx.app.setBackground(pid: pid, on: false, actor: ctx.agentName)
                case "normal": err = await ctx.app.setPriority(pid: pid, nice: 0, actor: ctx.agentName)
                default: err = await ctx.app.setPriority(pid: pid, nice: 15, actor: ctx.agentName)
                }
                if let err { throw ToolError(message: err) }
                return done(String(localized: "Priority of \(name) updated."), note: r.note)
            },
            AgentTool(name: "block_app_network", title: String(localized: "Request to block internet access"),
                      description: "Blocks all internet access for an app (enforced by Lighthouse's helper with the macOS packet filter).",
                      schema: J.schema(["app": J.str("App id or name"), "reason": J.str("Why")], required: ["app"]), kind: .action) { args, ctx in
                let a = netApp(ctx.app, args.str("app"))
                let g = group(ctx.app, args.str("app"))
                guard let name = a?.name ?? g?.name else { throw ToolError(message: String(localized: "App not found.")) }
                let paths = [a?.path ?? g?.path].compactMap { $0 }
                let r = await ctx.approve(String(localized: "Block internet access for \(name)?"), (args.str("reason").map { String(localized: "Reason: \($0)\n") } ?? "") + String(localized: "The app can't reach the internet at all. You can remove this any time on the Rules screen.") + (ctx.app.helper.isConnected ? "" : String(localized: "\nNote: the helper service must be installed for this to apply.")), risk: 1, symbol: "network.slash")
                guard r.isApproved else { return denied(r) }
                ctx.app.blockApp(key: a?.id ?? g?.id ?? name, name: name, paths: paths, actor: ctx.agentName)
                return done(String(localized: "Internet access blocked for \(name)."), note: r.note)
            },
            AgentTool(name: "limit_app_network", title: String(localized: "Request to limit speed"),
                      description: "Limits an app's download/upload speed in kilobits per second (e.g. 2000 = 2 Mbit/s). 0 stops that direction entirely.",
                      schema: J.schema(["app": J.str("App id or name"), "down_kbps": J.int("Download limit in kbit/s"), "up_kbps": J.int("Upload limit in kbit/s"), "reason": J.str("Why")], required: ["app"]), kind: .action) { args, ctx in
                let a = netApp(ctx.app, args.str("app"))
                let g = group(ctx.app, args.str("app"))
                guard let name = a?.name ?? g?.name else { throw ToolError(message: String(localized: "App not found.")) }
                let d = args.int("down_kbps"), u = args.int("up_kbps")
                guard d != nil || u != nil else { throw ToolError(message: String(localized: "down_kbps or up_kbps is required.")) }
                let r = await ctx.approve(String(localized: "Limit the speed of \(name)?"), String(localized: "Download: \(LimitText.kbps(d)) · Upload: \(LimitText.kbps(u))") + (args.str("reason").map { String(localized: "\nReason: \($0)") } ?? ""), risk: 0, symbol: "gauge.with.dots.needle.33percent")
                guard r.isApproved else { return denied(r) }
                ctx.app.limitApp(key: a?.id ?? name, name: name, paths: [a?.path ?? g?.path].compactMap { $0 }, downKbps: d, upKbps: u, actor: ctx.agentName)
                return done(String(localized: "Speed limit applied to \(name)."), note: r.note)
            },
            AgentTool(name: "remove_network_rules", title: String(localized: "Request to remove network rules"),
                      description: "Removes block/limit rules for an app, restoring normal internet access.",
                      schema: J.schema(["app": J.str("App name or rule id")], required: ["app"]), kind: .action) { args, ctx in
                let q = args.str("app") ?? ""
                let matches = ctx.app.rules.netRules.filter { $0.id == q || $0.appName.lowercased().contains(q.lowercased()) }
                guard !matches.isEmpty else { throw ToolError(message: String(localized: "There are no rules for this app.")) }
                let r = await ctx.approve(String(localized: "Remove \(matches.count) network rules for \(matches[0].appName)?"), String(localized: "The app gets normal internet access again."), risk: 0, symbol: "network")
                guard r.isApproved else { return denied(r) }
                for m in matches { ctx.app.rules.remove(ruleID: m.id) }
                ctx.app.log(.rule, String(localized: "Network rules for \(matches[0].appName) removed"), actor: ctx.agentName)
                return done(String(localized: "Rules removed."), note: r.note)
            },
            AgentTool(name: "block_domain", title: String(localized: "Request to block a domain"),
                      description: "Blocks a domain system-wide (all apps) via Lighthouse's managed hosts block list.",
                      schema: J.schema(["domain": J.str("e.g. ads.example.com"), "reason": J.str("Why")], required: ["domain"]), kind: .action) { args, ctx in
                guard let d = args.str("domain"), d.contains(".") else { throw ToolError(message: String(localized: "A valid domain is required.")) }
                let r = await ctx.approve(String(localized: "Block \(d)?"), String(localized: "No app on this Mac can reach this address.") + (args.str("reason").map { String(localized: "\nReason: \($0)") } ?? ""), risk: 1, symbol: "hand.raised.slash")
                guard r.isApproved else { return denied(r) }
                ctx.app.rules.blockDomain(d)
                ctx.app.log(.rule, String(localized: "\(d) blocked"), actor: ctx.agentName)
                return done(String(localized: "\(d) blocked."), note: r.note)
            },
            AgentTool(name: "unblock_domain", title: String(localized: "Request to unblock a domain"),
                      description: "Removes a domain from Lighthouse's block list.",
                      schema: J.schema(["domain": J.str("Domain")], required: ["domain"]), kind: .action) { args, ctx in
                guard let d = args.str("domain"), ctx.app.rules.blockedDomains.contains(d) else { throw ToolError(message: String(localized: "This domain is not blocked.")) }
                let r = await ctx.approve(String(localized: "Unblock \(d)?"), "", risk: 0, symbol: "checkmark.circle")
                guard r.isApproved else { return denied(r) }
                ctx.app.rules.unblockDomain(d)
                return done(String(localized: "\(d) unblocked."), note: r.note)
            },
            AgentTool(name: "move_to_trash", title: String(localized: "Request to move to Trash"),
                      description: "Moves files/folders to the Trash (recoverable). Protected system locations are always refused. The user sees the full list and total size before approving.",
                      schema: J.schema(["paths": J.strings("Paths ('~' allowed)"), "reason": J.str("Why these are safe to remove")], required: ["paths"]), kind: .action) { args, ctx in
                let raw = args["paths"]?.arrayValue?.compactMap(\.stringValue) ?? []
                let paths = raw.map { $0.hasPrefix("~/") ? NSHomeDirectory() + $0.dropFirst(1) : $0 }.filter { FileManager.default.fileExists(atPath: $0) }
                guard !paths.isEmpty else { throw ToolError(message: String(localized: "No valid path.")) }
                let blocked = paths.filter(StorageModel.isProtected)
                guard blocked.isEmpty else { throw ToolError(message: String(localized: "Protected locations cannot be deleted: ") + blocked.map(AIPrivacy.path).joined(separator: ", ")) }
                let sizes = await Task.detached { paths.map { PathSize.measure($0, limitSeconds: 4).size } }.value
                let total = sizes.reduce(0, +)
                let list = zip(paths, sizes).prefix(12).map { "• \(AIPrivacy.path($0)) — \(Fmt.bytes($1))" }.joined(separator: "\n") + (paths.count > 12 ? String(localized: "\n… and \(paths.count - 12) more items") : "")
                let r = await ctx.approve(String(localized: "Move \(paths.count) items to the Trash? (\(Fmt.bytes(total)))"), (args.str("reason").map { String(localized: "Reason: \($0)\n\n") } ?? "") + list + String(localized: "\n\nThey can be restored from the Trash."), risk: 2, symbol: "trash")
                guard r.isApproved else { return denied(r) }
                let fails = ctx.app.storage.trash(paths, actor: ctx.agentName)
                return ["status": "done", "moved": J.n(paths.count - fails.count), "freed": J.bytes(total), "failed": J.arr(fails) { ["path": .string(AIPrivacy.path($0.0)), "error": .string($0.1)] }]
            },
            AgentTool(name: "disable_startup_item", title: String(localized: "Request to disable a startup item"),
                      description: "Stops a LaunchAgent/LaunchDaemon and moves its plist to Lighthouse's quarantine (restorable).",
                      schema: J.schema(["id": J.str("Item id, label or owner name from list_startup_items")], required: ["id"]), kind: .action) { args, ctx in
                let q = args.str("id") ?? ""
                guard let item = ctx.app.security.launchItems.first(where: { $0.id == q || $0.label == q }) ?? ctx.app.security.launchItems.first(where: { $0.displayName.lowercased() == q.lowercased() }) else { throw ToolError(message: String(localized: "Item not found.")) }
                let r = await ctx.approve(String(localized: "Remove \(item.displayName) from startup?"), String(localized: "\(item.label)\n\(item.reasons.joined(separator: "\n"))\nIt is quarantined; it can be restored from the Security screen."), risk: 1, symbol: "power")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.security.disable(item, helper: ctx.app.helper) { throw ToolError(message: e) }
                ctx.app.log(.security, String(localized: "Startup item \(item.displayName) disabled"), actor: ctx.agentName)
                return done(String(localized: "\(item.displayName) disabled."), note: r.note)
            },
            AgentTool(name: "purge_memory", title: String(localized: "Request to free memory"),
                      description: "Frees inactive file cache from RAM (macOS 'purge'). Needs the helper.",
                      schema: J.schema(), kind: .action) { _, ctx in
                let r = await ctx.approve(String(localized: "Clear the disk cache held in memory?"), String(localized: "There may be a short slowdown; it temporarily lowers memory pressure."), risk: 0, symbol: "memorychip")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.purgeMemory(actor: ctx.agentName) { throw ToolError(message: e) }
                return done(String(localized: "Memory cache cleared."), note: r.note)
            },
            AgentTool(name: "flush_dns", title: String(localized: "Request to flush the DNS cache"),
                      description: "Clears the DNS cache (fixes some 'site not loading' problems). Needs the helper.",
                      schema: J.schema(), kind: .action) { _, ctx in
                let r = await ctx.approve(String(localized: "Flush the DNS cache?"), String(localized: "Domain name lookups are reset."), risk: 0, symbol: "arrow.clockwise")
                guard r.isApproved else { return denied(r) }
                if let e = await ctx.app.flushDNS(actor: ctx.agentName) { throw ToolError(message: e) }
                return done(String(localized: "DNS cache flushed."), note: r.note)
            },
            AgentTool(name: "disconnect_bluetooth_device", title: String(localized: "Request to disconnect Bluetooth"),
                      description: "Disconnects a connected Bluetooth device by name or address.",
                      schema: J.schema(["device": J.str("Name or address")], required: ["device"]), kind: .action) { args, ctx in
                let q = (args.str("device") ?? "").lowercased()
                guard let d = ctx.app.devices.bluetooth.first(where: { $0.address.lowercased() == q || $0.name.lowercased().contains(q) }) else { throw ToolError(message: String(localized: "Device not found.")) }
                let r = await ctx.approve(String(localized: "Disconnect \(d.name)?"), "", risk: 0, symbol: "dot.radiowaves.left.and.right")
                guard r.isApproved else { return denied(r) }
                if let e = ctx.app.devices.disconnect(d) { throw ToolError(message: e) }
                ctx.app.log(.device, String(localized: "\(d.name) disconnected"), actor: ctx.agentName)
                return done(String(localized: "\(d.name) disconnected."), note: r.note)
            },
            AgentTool(name: "add_alert_rule", title: String(localized: "Request to add an alert rule"),
                      description: "Adds a notification rule, e.g. notify when an app uses more than X MB per day or more than Y% of the whole Mac's CPU (100 = every core busy).",
                      schema: J.schema(["kind": J.oneOf(["appDataPerDay", "appCPU", "appMemory", "diskFree"], "Rule type"), "app": J.str("Optional app"), "threshold": J.num("MB, %, or GB depending on kind")], required: ["kind", "threshold"]), kind: .action) { args, ctx in
                guard let k = AlertRule.Kind(rawValue: args.str("kind") ?? "") else { throw ToolError(message: String(localized: "Invalid rule type.")) }
                let g = group(ctx.app, args.str("app")), a = netApp(ctx.app, args.str("app"))
                let rule = AlertRule(kind: k, appKey: k == .appDataPerDay ? a?.id : g?.id, appName: a?.name ?? g?.name, threshold: args.dbl("threshold") ?? 0, cpuWholeMac: k == .appCPU ? true : nil)
                let r = await ctx.approve(String(localized: "Add the alert rule?"), rule.summary, risk: 0, symbol: "bell.badge")
                guard r.isApproved else { return denied(r) }
                ctx.app.rules.upsertAlert(rule)
                ctx.app.log(.rule, String(localized: "Alert rule added"), detail: rule.summary, actor: ctx.agentName)
                return done(String(localized: "Rule added: \(rule.summary)"), note: r.note)
            },
        ]
    }

    // MARK: UI tools (no approval: they only show things)

    static func uiTools(_ app: AppModel) -> [AgentTool] {
        [
            AgentTool(name: "show_in_app", title: String(localized: "Showing in Lighthouse"),
                      description: "Opens a screen in Lighthouse so the user can see what you are talking about, and optionally highlights an item (app name, pid, path or startup item label).",
                      schema: J.schema(["section": J.oneOf(AppSection.allCases.filter { $0 != .custom && app.isAvailable($0) }.map(\.rawValue), "Screen"), "tab": J.str("Optional sub-tab id, e.g. connections, history, startup, cleanup"), "item": J.str("Optional item to select/highlight")], required: ["section"]), kind: .ui) { args, ctx in
                let a = ctx.app
                guard let sec = AppSection(rawValue: args.str("section") ?? "") else { throw ToolError(message: String(localized: "Invalid section")) }
                guard sec != .custom, a.isAvailable(sec) else { throw ToolError(message: String(localized: "The \(sec.title) module is not installed. The user can add it in the Modules window.")) }
                NSApp.activate(ignoringOtherApps: true)
                a.section = sec
                let tab = args.str("tab") ?? ""
                switch sec {
                case .network: if let t = NetworkTab(rawValue: tab) { a.networkTab = t }
                case .performance: if let t = PerformanceTab(rawValue: tab) { a.performanceTab = t }
                case .security: if let t = SecurityTab(rawValue: tab) { a.securityTab = t }
                case .devices: if let t = DevicesTab(rawValue: tab) { a.devicesTab = t }
                case .storage: if let t = StorageModel.Tab(rawValue: tab) { a.storage.tab = t }
                default: break
                }
                if let item = args.str("item"), !item.isEmpty {
                    if sec == .network, let n = netApp(a, item) { a.selectedNetApp = n.id; a.agent.highlight(n.id) }
                    else if sec == .performance, let g = group(a, item) { a.selectedGroup = g.id; a.agent.highlight(g.id) }
                    else if sec == .storage {
                        let p = item.hasPrefix("~/") ? NSHomeDirectory() + item.dropFirst(1) : item
                        if let tree = a.storage.tree, let i = tree.index(of: p) ?? tree.index(of: "/System/Volumes/Data" + p) {
                            if tree.isDir(i) { a.storage.drill(i) } else { a.storage.focus = tree.parentIndex(i); a.storage.select(i) }
                        } else { a.storage.loadDetails(path: p) }
                        a.agent.highlight(p)
                    } else { a.agent.highlight(item) }
                }
                return ["status": "shown"]
            },
            AgentTool(name: "ask_user", title: String(localized: "Asking the user"),
                      description: "Asks the user a question inside Lighthouse with buttons and/or a free-text answer; returns their answer. Use before deciding anything on their behalf.",
                      schema: J.schema(["question": J.str("Question in Turkish"), "details": J.str("Optional context"), "options": J.strings("Button labels (2-4)"), "allow_text": J.bool("Allow a typed answer (default true)")], required: ["question"]), kind: .ui) { args, ctx in
                let opts = (args["options"]?.arrayValue?.compactMap(\.stringValue) ?? []).prefix(4).enumerated().map { ApprovalOption(id: String($0.offset), title: $0.element, role: $0.offset == 0 ? .primary : .normal) }
                ctx.session?.note(String(localized: "Question: \(args.str("question") ?? "")"))
                let r = await ctx.app.agent.requestApproval(agent: ctx.agentName, title: args.str("question") ?? "?", detail: args.str("details") ?? "", risk: 0, symbol: "questionmark.bubble",
                                                            options: opts.isEmpty ? [ApprovalOption(id: "ok", title: String(localized: "OK"), role: .primary)] : Array(opts), allowsText: args.flag("allow_text") ?? true, isQuestion: true)
                switch r {
                case .answered(let o, let t):
                    let label = o.flatMap { id in opts.first { $0.id == id }?.title }
                    return ["choice": J.s(label), "text": J.s(t)]
                case .denied(let n): return ["choice": .null, "text": J.s(n), "dismissed": true]
                case .approved(let n): return ["choice": J.s(opts.first?.title), "text": J.s(n)]
                }
            },
            AgentTool(name: "report_progress", title: String(localized: "Reporting status"),
                      description: "Shows a short progress note in Lighthouse's AI activity panel (e.g. 'Looking at network traffic').",
                      schema: J.schema(["message": J.str("Short Turkish status")], required: ["message"]), kind: .ui) { args, ctx in
                ctx.session?.note(args.str("message") ?? "")
                return ["status": "ok"]
            },
        ]
    }
}
