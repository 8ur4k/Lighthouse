import SwiftUI
import WatchtowerKit

// MARK: - Packet row (live lists)

struct PacketRow: View {
    var p: PacketEvent
    var readable: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(TR.time(p.time)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 60, alignment: .leading)
            Image(systemName: p.direction == "in" ? "arrow.down" : "arrow.up")
                .foregroundStyle(p.direction == "in" ? Color.wtDown : Color.wtUp).font(.caption2)
            if readable {
                let d = PacketDecoder.decode(p)
                if d.encrypted { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).help("Content encrypted") }
                Text(d.summary).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(Fmt.bytes(Int64(p.length))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text(p.proto).font(.caption2.weight(.semibold)).frame(width: 34, alignment: .leading)
                Text(p.direction == "in" ? p.src : p.dst).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(width: 190, alignment: .leading)
                Text("\(String(p.length)) B").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                Text(p.info).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Packet inspector (sheet)

struct PacketInspector: View {
    private var app: AppModel { AppModel.shared }
    var packet: PacketEvent
    @Environment(\.dismiss) private var dismiss
    @ViewState private var showHex = false

    var body: some View {
        let d = PacketDecoder.decode(packet)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: packet.direction == "in" ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                    .font(.title2).foregroundStyle(packet.direction == "in" ? Color.wtDown : Color.wtUp)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.summary).font(.headline).lineLimit(2)
                    Text("\(packet.direction == "in" ? "Gelen" : "Giden") · \(packet.process.isEmpty ? "?" : packet.process) · \(TR.time(packet.time)) · \(Fmt.bytes(Int64(packet.length)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                AIExplainButton(kind: String(localized: "network packet"), subject: d.summary, facts: { aiFacts(d) }, compact: true)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: d.encrypted ? "lock.fill" : "info.circle.fill").foregroundStyle(d.encrypted ? .orange : .blue)
                        Text(d.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill((d.encrypted ? Color.orange : Color.blue).opacity(0.08)))

                    ForEach(d.layers.reversed()) { layer in
                        Card(padding: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(layer.title, systemImage: layer.symbol).font(.callout.weight(.semibold))
                                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                                    ForEach(layer.fields) { f in
                                        GridRow {
                                            Text(f.name).font(.caption).foregroundStyle(.secondary)
                                            Text(f.value).font(.caption.monospaced()).textSelection(.enabled).lineLimit(3)
                                            Text(f.note ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if let text = d.readableText {
                        Card(padding: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Readable text", systemImage: "text.alignleft").font(.callout.weight(.semibold))
                                Text(d.encrypted
                                     ? String(localized: "Random strings of letters can show up in encrypted data too; ones that don't look meaningful are a side effect of encryption.")
                                     : String(localized: "Parts of the packet that can be read in the clear:"))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(String(text.prefix(4000))).font(.caption.monospaced()).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    Card(padding: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Raw bytes", systemImage: "number").font(.callout.weight(.semibold))
                                Text("\(String(d.capturedBytes)) bytes received (headers + up to 1 KB of content)").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button(showHex ? String(localized: "Hide") : String(localized: "Show")) { showHex.toggle() }.controlSize(.small)
                            }
                            if showHex, let raw = packet.raw {
                                Text(PacketDecoder.hexDump(raw)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 760, height: 640)
    }

    /// Metadata only (addresses, ports, protocol fields) — never the payload text.
    func aiFacts(_ d: DecodedPacket) -> [String: String] {
        var f: [String: String] = [String(localized: "summary"): d.summary, String(localized: "direction"): packet.direction == "in" ? String(localized: "incoming") : String(localized: "outgoing"), String(localized: "process"): packet.process,
                                   String(localized: "protocol"): packet.proto, String(localized: "remote end"): packet.remote, String(localized: "size"): String(localized: "\(packet.length) bytes"),
                                   String(localized: "encrypted"): d.encrypted ? String(localized: "yes") : String(localized: "no")]
        if let h = PacketDecoder.hostName(packet.remoteAddress) { f[String(localized: "remote name")] = h }
        for layer in d.layers {
            f[layer.title] = layer.fields.prefix(10).map { "\($0.name): \($0.value)" }.joined(separator: "; ")
        }
        return f
    }
}

// MARK: - Connection detail (Connections tab)

struct ConnectionDetail: View {
    private var app: AppModel { AppModel.shared }
    var flowID: String
    var onClose: () -> Void
    @ViewState private var last: FlowInfo?
    @ViewState private var downHist: [Double] = []
    @ViewState private var upHist: [Double] = []
    @ViewState private var inspected: PacketEvent?

    var body: some View {
        let live = app.network.flows.first { $0.id == flowID }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let f = live ?? last {
                    header(f, closed: live == nil)
                    traffic(f, closed: live == nil)
                    details(f)
                    ConnectionPackets(flow: f, inspected: $inspected)
                    ConnectionRuleCard(flow: f)
                    AIExplainButton(kind: String(localized: "network connection"), subject: "\(f.appName) → \(f.displayRemote)") { facts(f) }
                } else {
                    EmptyStateView(symbol: "point.3.connected.trianglepath.dotted", title: String(localized: "Connection not found"), message: String(localized: "This connection has closed.")) { EmptyView() }
                }
            }
            .padding(.vertical, 4)
        }
        .task(id: flowID) {
            last = nil
            downHist = []
            upHist = []
            while !Task.isCancelled {
                if let f = app.network.flows.first(where: { $0.id == flowID }) {
                    last = f
                    downHist.append(f.inRate)
                    upHist.append(f.outRate)
                    if downHist.count > 120 { downHist.removeFirst(); upHist.removeFirst() }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .sheet(item: $inspected) { PacketInspector(packet: $0) }
    }

    func header(_ f: FlowInfo, closed: Bool) -> some View {
        HStack(spacing: 12) {
            AppIconView(path: app.network.app(f.appKey)?.path, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.displayRemote).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text("\(f.appName)\(f.procName != f.appName ? " · \(f.procName)" : "") · PID \(String(f.pid))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if closed { Pill(text: String(localized: "Connection closed"), color: .secondary, symbol: "xmark.circle") }
            }
            Spacer()
            Button(action: onClose) { Image(systemName: "xmark.circle.fill").font(.title3) }.buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Close")
        }
    }

    func traffic(_ f: FlowInfo, closed: Bool) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    RateLabel(down: closed ? 0 : f.inRate, up: closed ? 0 : f.outRate)
                    Spacer()
                    Text("open \(TR.ago(f.firstSeen).replacingOccurrences(of: String(localized: " ago"), with: ""))").font(.caption).foregroundStyle(.secondary)
                }
                if downHist.count > 2 {
                    Sparkline(values: downHist, tint: .wtDown, secondary: upHist, secondaryTint: .wtUp).frame(height: 40)
                }
                HStack {
                    KVSmall(String(localized: "Incoming (total)"), Fmt.bytes(f.bytesIn))
                    KVSmall(String(localized: "Outgoing (total)"), Fmt.bytes(f.bytesOut))
                    KVSmall(String(localized: "Latency"), f.displayRTT.map { String(format: "%.0f ms", $0) } ?? "—")
                    KVSmall(String(localized: "Retransmissions"), String(f.retransmits))
                }
            }
        }
    }

    func details(_ f: FlowInfo) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                CardHeader(title: String(localized: "Details"), symbol: "info.circle", tint: .blue) { EmptyView() }
                KV(key: String(localized: "Remote address"), value: "\(f.remoteAddr) : \(String(f.remotePort))", mono: true)
                if let h = f.host { KV(key: String(localized: "Domain"), value: h + (f.hostSource.map { " (\(sourceName($0)))" } ?? "")) }
                if let o = f.org { KV(key: String(localized: "Organization"), value: o) }
                KV(key: String(localized: "Service"), value: "\(f.proto.uppercased()) \(String(f.remotePort))\(f.service.map { " · \($0)" } ?? "")")
                KV(key: String(localized: "Purpose"), value: f.label ?? f.category.title)
                KV(key: String(localized: "Local address"), value: "\(f.localAddr) : \(String(f.localPort))", mono: true)
                KV(key: String(localized: "Network path"), value: f.iface + (f.viaVPN ? String(localized: " · through the VPN tunnel") : "") + (f.viaDPI ? String(localized: " · through DPI Bypass") : "") + (f.bypassesVPN ? String(localized: " · bypassing the VPN") : ""))
                if !f.state.isEmpty { KV(key: String(localized: "Status"), value: f.state) }
            }
        }
    }

    func sourceName(_ s: String) -> String {
        switch s {
        case "sni": return String(localized: "From the TLS handshake")
        case "http": return String(localized: "From the HTTP request")
        case "dns": return String(localized: "From the DNS answer")
        case "ptr": return String(localized: "from reverse DNS")
        case "quic": return "QUIC'ten"
        default: return s
        }
    }

    func facts(_ f: FlowInfo) -> [String: String] {
        var o: [String: String] = [String(localized: "app"): f.appName, String(localized: "process"): f.procName, String(localized: "remote"): "\(f.remoteAddr):\(f.remotePort)",
                                   String(localized: "protocol"): f.proto, String(localized: "interface"): f.iface, String(localized: "total in"): Fmt.bytes(f.bytesIn), String(localized: "total out"): Fmt.bytes(f.bytesOut),
                                   String(localized: "now"): "↓\(Fmt.rate(f.inRate)) ↑\(Fmt.rate(f.outRate))", "kategori": f.label ?? f.category.title]
        if let h = f.host { o[String(localized: "domain")] = h }
        if let org = f.org { o[String(localized: "organization")] = org }
        if let s = f.service { o[String(localized: "service")] = s }
        if let r = f.displayRTT { o[String(localized: "latency")] = String(format: "%.0f ms", r) }
        if f.viaVPN { o["vpn"] = String(localized: "goes through the tunnel") }
        if f.bypassesVPN { o["vpn"] = String(localized: "bypasses the VPN") }
        return o
    }
}

/// Live packets of one connection: the app's packet watch, filtered to this connection's ports.
private struct ConnectionPackets: View {
    private var app: AppModel { AppModel.shared }
    var flow: FlowInfo
    @Binding var inspected: PacketEvent?

    var body: some View {
        let h = app.helper
        let watching = h.watchingApp == flow.appKey
        let packets = watching ? h.packetLog.filter { $0.localPort == flow.localPort && $0.remotePort == flow.remotePort } : []
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Incoming and outgoing packets"), symbol: "waveform.path.ecg", tint: .blue,
                           subtitle: watching ? String(localized: "\(String(packets.count)) packets · click for details") : String(localized: "Watch this connection's traffic live")) {
                    Toggle("Readable", isOn: Binding(get: { h.readablePackets }, set: { h.readablePackets = $0 })).toggleStyle(.switch).controlSize(.mini)
                }
                HStack {
                    Button(watching ? String(localized: "Stop watching") : String(localized: "Watch packets")) {
                        Task {
                            if watching { await h.watchPackets(app: nil, pids: []) }
                            else { await h.watchPackets(app: flow.appKey, pids: app.network.app(flow.appKey)?.pids.nilIfEmpty ?? [flow.pid]) }
                        }
                    }
                    .controlSize(.small)
                    .disabled(!h.isConnected)
                    if !watching, let other = h.watchingApp, let name = app.network.app(other)?.name {
                        Text("\(name) is being watched right now; it will switch to this connection.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if !h.isConnected {
                    Text("The helper service is needed to watch packets (Settings › Helper Service).").font(.caption).foregroundStyle(.secondary)
                } else if watching && packets.isEmpty {
                    Text("Waiting for packets… An idle connection may send none.").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(packets.suffix(40).reversed()) { p in
                        PacketRow(p: p, readable: h.readablePackets)
                            .onTapGesture { inspected = p }
                    }
                }
            }
        }
    }
}

/// Block or limit this app's traffic to this connection's target (host name or IP), leaving the app's other traffic alone.
private struct ConnectionRuleCard: View {
    private var app: AppModel { AppModel.shared }
    var flow: FlowInfo
    @ViewState private var scope = 0
    @ViewState private var mode = 0
    @ViewState private var down: Double = LimitSteps.defaultDown
    @ViewState private var up: Double = LimitSteps.defaultUp
    @ViewState private var loadedKey = ""

    struct Target: Hashable { var host: String?; var ip: String?; var title: String }

    var paths: [String] { [app.network.app(flow.appKey)?.path ?? flow.appKey] }

    var targets: [Target] {
        var t: [Target] = []
        if let h = flow.host?.lowercased(), !IPKit.isIPLiteral(h) {
            t.append(Target(host: h, ip: nil, title: h))
            let base = IPKit.baseDomain(h)
            if base != h { t.append(Target(host: base, ip: nil, title: String(localized: "\(base) (all subdomains)"))) }
        }
        if IPKit.isIPLiteral(flow.remoteAddr) { t.append(Target(host: nil, ip: flow.remoteAddr.lowercased(), title: String(localized: "Only the address \(flow.remoteAddr)"))) }
        return t
    }

    var body: some View {
        let ts = targets
        let target = ts.indices.contains(scope) ? ts[scope] : ts.first
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Rule for this destination"), symbol: "slider.horizontal.3", tint: .indigo,
                           subtitle: String(localized: "Only \(flow.appName)'s traffic to this destination")) { EmptyView() }
                if let target {
                    if ts.count > 1 {
                        Picker("Scope", selection: $scope) {
                            ForEach(ts.indices, id: \.self) { i in Text(ts[i].title).tag(i) }
                        }
                        .pickerStyle(.menu)
                    }
                    SegPicker($mode, [(0, String(localized: "Allowed")), (1, String(localized: "Speed limit")), (2, String(localized: "Blocked"))]).labelsHidden()
                    if mode == 1 { LimitEditor(down: $down, up: $up) }
                    if target.host != nil && flow.hostSource == "ptr" {
                        Text("This name was guessed from reverse DNS; if the rule doesn't hold, choose the IP address scope.").font(.caption2).foregroundStyle(.orange)
                    }
                    HStack {
                        Text(mode == 2 ? String(localized: "Can't connect to this destination; the app's other traffic continues.") : (mode == 1 ? String(localized: "Connections to this destination drop to the chosen speed.") : String(localized: "No restriction for this destination.")))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Apply") { apply(target) }.buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    HelperRequiredNote(feature: String(localized: "Per-connection block and speed limit"))
                } else {
                    Text("This connection's destination could not be determined.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { load(target) }
        .onChange(of: target) { _, t in load(t) }
    }

    func load(_ t: Target?) {
        guard let t else { return }
        let key = "\(flow.appKey)|\(t.host ?? "")|\(t.ip ?? "")"
        guard key != loadedKey else { return }
        loadedKey = key
        if let r = app.targetRule(paths: paths, host: t.host, ip: t.ip), r.enabled {
            mode = r.action == .block ? 2 : 1
            down = Double(r.downKbps ?? Int(LimitSteps.defaultDown))
            up = Double(r.upKbps ?? Int(LimitSteps.defaultUp))
        } else {
            mode = 0
            down = LimitSteps.defaultDown
            up = LimitSteps.defaultUp
        }
    }

    func apply(_ t: Target) {
        let action: NetPolicyRule.Action? = mode == 2 ? .block : (mode == 1 ? .limit : nil)
        app.setTargetRule(name: flow.appName, paths: paths, host: t.host, ip: t.ip, action: action, downKbps: Int(down), upKbps: Int(up))
        let name = t.host ?? t.ip ?? ""
        app.flash(mode == 0 ? String(localized: "Restriction removed for \(name)") : (mode == 1 ? String(localized: "\(flow.appName) → \(name) speed limited") : String(localized: "\(flow.appName) → \(name) blocked")))
    }
}
