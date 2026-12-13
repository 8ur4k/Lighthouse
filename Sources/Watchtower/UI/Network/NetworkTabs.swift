import SwiftUI
import Charts

// MARK: - Connections

struct ConnectionsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var search = ""
    @ViewState private var onlyBypass = false
    @ViewState private var hideLocal = true
    @ViewState private var onlyActive = false
    @ViewState private var sort = [KeyPathComparator(\FlowInfo.totalBytes, order: .reverse)]
    @ViewState private var selection: FlowInfo.ID?

    var body: some View {
        let rows = app.network.flows.filter { f in
            !f.isListening
            && (!onlyBypass || f.bypassesVPN)
            && (!hideLocal || f.category != .local)
            && (!onlyActive || f.inRate + f.outRate > 0)
            && (search.isEmpty || f.appName.localizedCaseInsensitiveContains(search) || f.displayRemote.localizedCaseInsensitiveContains(search) || f.remoteAddr.contains(search))
        }.sorted(using: sort)
        HStack(spacing: 14) {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                TextField("Uygulama, alan adı veya IP ara", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Toggle("Yalnız etkin", isOn: $onlyActive).toggleStyle(.checkbox)
                Toggle("Yerel ağı gizle", isOn: $hideLocal).toggleStyle(.checkbox)
                if app.network.vpn.active { Toggle("Yalnız VPN dışı", isOn: $onlyBypass).toggleStyle(.checkbox) }
                Spacer()
                Text("\(rows.count) bağlantı · ayrıntı için tıklayın").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, selection: $selection, sortOrder: $sort) {
                TableColumn("Uygulama", value: \.appName) { f in
                    HStack(spacing: 6) {
                        AppIconView(path: app.network.app(f.appKey)?.path, size: 16)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(f.appName).lineLimit(1)
                            if f.procName != f.appName { Text(f.procName).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                }.width(min: 140, ideal: 170)
                TableColumn("Hedef", value: \.displayRemote) { f in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(f.displayRemote).lineLimit(1).truncationMode(.middle)
                        Text([f.host != nil ? f.remoteAddr : nil, f.org].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.width(min: 180, ideal: 250)
                TableColumn("Ne için") { f in
                    HStack(spacing: 4) {
                        Image(systemName: f.category.symbol).foregroundStyle(f.category.color)
                        Text(f.label ?? f.category.title).lineLimit(1)
                    }.font(.caption)
                }.width(min: 110, ideal: 150)
                TableColumn("Port") { f in Text("\(f.proto.uppercased()) \(String(f.remotePort))\(f.service.map { " \($0)" } ?? "")").font(.caption.monospaced()).foregroundStyle(.secondary) }
                    .width(min: 80, ideal: 100)
                TableColumn("Yol") { f in
                    HStack(spacing: 4) {
                        Image(systemName: f.ifaceKind.symbol)
                        Text(f.iface)
                        if f.viaVPN { Image(systemName: "lock.fill").foregroundStyle(.green) }
                        if f.viaDPI { Image(systemName: "globe.europe.africa.fill").foregroundStyle(.mint).help("DPI Bypass üzerinden gidiyor") }
                        if f.bypassesVPN { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("VPN açıkken doğrudan internete çıkıyor") }
                    }.font(.caption)
                }.width(80)
                TableColumn("Anlık") { f in
                    if f.inRate + f.outRate > 0 { RateLabel(down: f.inRate, up: f.outRate, compact: true) } else { Text("—").foregroundStyle(.tertiary) }
                }.width(min: 110, ideal: 130)
                TableColumn("Toplam", value: \.totalBytes) { f in Text(Fmt.bytes(f.totalBytes)).monospacedDigit() }.width(70)
                TableColumn("Gecikme") { f in Text(f.displayRTT.map { String(format: "%.0f ms", $0) } ?? "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }.width(60)
            }
            .contextMenu(forSelectionType: FlowInfo.ID.self) { ids in
                if let id = ids.first, let f = app.network.flows.first(where: { $0.id == id }) {
                    if let h = f.host, !IPKit.isIPLiteral(h) { Button("\(IPKit.baseDomain(h)) alan adını engelle") { app.rules.blockDomain(IPKit.baseDomain(h)); app.flash("\(IPKit.baseDomain(h)) engellendi") } }
                    Button("Bağlantı ayrıntılarını aç") { selection = f.id }
                    Button("\(f.appName) ayrıntılarını aç") { app.networkTab = .apps; app.selectedNetApp = f.appKey }
                    Button("IP adresini kopyala") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(f.remoteAddr, forType: .string) }
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
            if let id = selection {
                ConnectionDetail(flowID: id, onClose: { selection = nil })
                    .id(id)
                    .frame(width: 420)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: selection)
    }
}

// MARK: - Domains

struct DomainRow: Identifiable {
    var id: String { domain }
    var domain: String
    var bytes: Int64
    var apps: [String]
    var category: TrafficCategory
}

struct DomainsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var search = ""
    @ViewState private var sort = [KeyPathComparator(\DomainRow.bytes, order: .reverse)]
    var body: some View {
        let rows = app.network.domains.map { DomainRow(domain: $0.domain, bytes: $0.bytes, apps: $0.apps, category: $0.category) }
            .filter { search.isEmpty || $0.domain.localizedCaseInsensitiveContains(search) }
            .sorted(using: sort)
        VStack(spacing: 8) {
            HStack {
                TextField("Alan adı ara", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                Spacer()
                Text("\(rows.count) alan adı · sağ tıklayarak engelleyebilirsiniz").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, sortOrder: $sort) {
                TableColumn("Alan adı", value: \.domain) { d in
                    HStack(spacing: 6) {
                        Image(systemName: d.category.symbol).foregroundStyle(d.category.color).frame(width: 16)
                        Text(d.domain)
                        if app.rules.blockedDomains.contains(d.domain) { Pill(text: "Engelli", color: .red) }
                    }
                }
                TableColumn("Ne için") { d in Text(d.category.title).foregroundStyle(.secondary) }.width(175)
                TableColumn("Uygulamalar") { d in Text(d.apps.joined(separator: ", ")).lineLimit(1).foregroundStyle(.secondary) }
                TableColumn("Veri", value: \.bytes) { d in Text(Fmt.bytes(d.bytes)).monospacedDigit() }.width(90)
            }
            .contextMenu(forSelectionType: DomainRow.ID.self) { ids in
                if let d = ids.first {
                    if app.rules.blockedDomains.contains(d) {
                        Button("Engeli kaldır") { app.rules.unblockDomain(d) }
                    } else if !IPKit.isIPLiteral(d) {
                        Button("\(d) alan adını engelle") { app.rules.blockDomain(d); app.flash("\(d) engellendi") }
                    }
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - History

struct HistoryTab: View {
    @ViewState private var days = 7
    @ViewState private var totals: [UsageStore.AppTotal] = []
    @ViewState private var daily: [UsageStore.DayTotal] = []
    @ViewState private var hourly: [UsageStore.HourPoint] = []
    @ViewState private var loading = false

    var body: some View {
        let top = Array(totals.prefix(6).map(\.app))
        let sum = Double(max(1, totals.reduce(Int64(0)) { $0 + $1.total }))
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Dönem").foregroundStyle(.secondary)
                    SegPicker($days, [(1, "Bugün"), (7, "7 gün"), (30, "30 gün"), (90, "90 gün")])
                        .frame(width: 280)
                    if loading { ProgressView().controlSize(.small) }
                    Spacer()
                    Text("Toplam \(Fmt.bytes(Int64(sum)))").font(.callout.weight(.semibold))
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: days == 1 ? "Saatlik kullanım" : "Günlük kullanım", symbol: "chart.bar.fill", tint: .blue, subtitle: "İnternet trafiği · yerel ağda kalan aktarımlar sayılmaz")
                        if days == 1 {
                            Chart(hourly) { h in
                                BarMark(x: .value("Saat", h.hour), y: .value("İndirme", h.bytesIn)).foregroundStyle(Color.wtDown)
                                BarMark(x: .value("Saat", h.hour), y: .value("Yükleme", h.bytesOut)).foregroundStyle(Color.wtUp)
                            }
                            .chartYAxis { AxisMarks { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.bytes(d)) } } } }
                            .frame(height: 220)
                        } else {
                            // The whole period stays on the axis, so a single recorded day is one day-wide bar among
                            // empty days instead of a bar stretched over hour ticks.
                            let cal = Calendar.current
                            let lastDay = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
                            let firstDay = cal.date(byAdding: .day, value: -days, to: lastDay) ?? lastDay
                            Chart(daily) { d in
                                BarMark(x: .value("Gün", d.date, unit: .day), y: .value("Veri", d.bytesIn + d.bytesOut))
                                    .foregroundStyle(by: .value("Uygulama", top.contains(d.app) ? d.name : "Diğer"))
                            }
                            .chartXScale(domain: firstDay...lastDay)
                            .chartXAxis {
                                AxisMarks(values: .stride(by: .day, count: days <= 7 ? 1 : (days <= 30 ? 5 : 15))) { _ in
                                    AxisGridLine().foregroundStyle(Color.white.opacity(0.04))
                                    AxisValueLabel(format: .dateTime.day().month(.abbreviated), centered: true).font(.caption2)
                                }
                            }
                            .chartYAxis { AxisMarks { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.bytes(d)) } } } }
                            .frame(height: 240)
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Uygulamalara göre", symbol: "list.number", tint: .blue)
                        ForEach(totals.prefix(40)) { t in
                            HStack(spacing: 10) {
                                Text(t.name).lineLimit(1).frame(width: 220, alignment: .leading)
                                UsageBar(fraction: Double(t.total) / sum, tint: .blue, height: 6)
                                Text(Fmt.bytes(t.total)).monospacedDigit().frame(width: 80, alignment: .trailing)
                                Text("↓\(Fmt.bytes(t.bytesIn)) ↑\(Fmt.bytes(t.bytesOut))").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 160, alignment: .trailing)
                            }
                            .font(.callout)
                        }
                        if totals.isEmpty && !loading { Text("Bu dönem için kayıt yok. Watchtower açık kaldıkça geçmiş birikir.").foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .task(id: days) { await load() }
    }

    func load() async {
        loading = true
        let d = days
        let r = await Task.detached { (UsageStore.shared.appTotals(sinceDays: d), UsageStore.shared.dailyByApp(days: d), UsageStore.shared.hourly(app: nil, days: 1)) }.value
        totals = r.0; daily = r.1; hourly = r.2
        loading = false
    }
}

// MARK: - Listening

struct ListeningTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let rows = app.network.snapshot.listening
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bu programlar dışarıdan gelen bağlantıları kabul etmek için bir kapı (port) açık tutuyor. \"Tüm ağlara açık\" olanlara aynı ağdaki başka cihazlar ulaşabilir.")
                    .font(.callout).foregroundStyle(.secondary)
                if rows.isEmpty { EmptyStateView(symbol: "door.left.hand.closed", title: "Dinleyen port yok", message: "Hiçbir uygulama dışarıdan bağlantı beklemiyor.") }
                LazyVStack(spacing: 8) {
                    ForEach(rows) { f in
                        let open = ["*", "0.0.0.0", "::", ""].contains(f.localAddr)
                        Card(padding: 12) {
                            HStack(spacing: 12) {
                                AppIconView(path: app.network.app(f.appKey)?.path, size: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.appName).font(.callout.weight(.semibold))
                                    Text("\(f.procName) · \(f.proto.uppercased()) port \(String(f.localPort))\(PortNames.name(f.localPort, udp: f.proto.hasPrefix("udp"), appKey: f.appKey).map { " (\($0))" } ?? "")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Pill(text: open ? "Tüm ağlara açık" : "Yalnız bu Mac", color: open ? .orange : .green, symbol: open ? "globe" : "lock.fill")
                                AIExplainButton(kind: "dinleyen port", subject: "\(f.appName) · port \(f.localPort)", facts: { ["süreç": f.procName, "uygulama": f.appName, "protokol": f.proto, "port": String(f.localPort), "adres": f.localAddr.isEmpty ? "*" : f.localAddr] }, compact: true)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Wi-Fi & VPN

struct WiFiVPNTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let n = app.network
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: "Wi‑Fi", symbol: "wifi", tint: .blue)
                            if let w = n.wifi, w.powerOn {
                                HStack(spacing: 16) {
                                    SignalBars(rssi: w.rssi).frame(width: 46, height: 36)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(w.ssid ?? "Ad gizli (Konum izni gerekli)").font(.title3.weight(.semibold))
                                        Text(w.quality).foregroundStyle(.secondary)
                                    }
                                }
                                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                                    GridRow { Text("Sinyal").foregroundStyle(.secondary); Text("\(w.rssi) dBm") ; Text("Gürültü").foregroundStyle(.secondary); Text("\(w.noise) dBm") }
                                    GridRow { Text("SNR").foregroundStyle(.secondary); Text("\(w.snr) dB"); Text("Hız").foregroundStyle(.secondary); Text("\(Int(w.txRate)) Mbit/s") }
                                    GridRow { Text("Bant").foregroundStyle(.secondary); Text(w.band); Text("Kanal").foregroundStyle(.secondary); Text("\(w.channel) · \(w.width)") }
                                    GridRow { Text("Standart").foregroundStyle(.secondary); Text(w.phyMode); Text("Güvenlik").foregroundStyle(.secondary); Text(w.security) }
                                }
                                .font(.callout)
                                if w.ssid == nil {
                                    Button("Wi‑Fi adını görmek için Konum izni ver") { app.permissions.requestLocation() }.controlSize(.small)
                                }
                            } else {
                                Text("Wi‑Fi kapalı veya kullanılmıyor.").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: "VPN", symbol: "lock.shield", tint: .green) {
                                Pill(text: n.vpn.active ? "Etkin" : "Kapalı", color: n.vpn.active ? .green : .secondary)
                            }
                            if n.vpn.active {
                                Text("Trafik \(n.vpn.interfaces.sorted().joined(separator: ", ")) tüneli üzerinden \(n.vpn.carrierName ?? "VPN uygulaması") ile şifreleniyor. Watchtower uygulamaların tünele girmeden önceki gerçek hedeflerini görür; böylece VPN açıkken bile hangi uygulamanın nereye bağlandığını bilirsiniz.")
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                let via = n.flows.filter(\.viaVPN).count, bypass = n.flows.filter(\.bypassesVPN).count
                                HStack(spacing: 20) {
                                    KVSmall("Tünelden geçen", "\(via) bağlantı")
                                    KVSmall("VPN'i atlayan", "\(bypass) bağlantı")
                                    KVSmall("Tünel yükü", Fmt.rate(n.snapshot.vpnOverheadRate))
                                }
                            } else {
                                Text("VPN bağlı değil; tüm trafik doğrudan internet sağlayıcınıza gidiyor.").font(.callout).foregroundStyle(.secondary)
                            }
                            if !n.vpn.services.isEmpty {
                                Divider().opacity(0.4)
                                ForEach(n.vpn.services) { s in
                                    HStack {
                                        Image(systemName: s.isConnected ? "lock.fill" : "lock.open").foregroundStyle(s.isConnected ? .green : .secondary)
                                        Text(s.name)
                                        Spacer()
                                        Text(s.isConnected ? "Bağlı" : (s.status == "Disconnected" ? "Bağlı değil" : s.status)).foregroundStyle(.secondary)
                                    }.font(.callout)
                                }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: "Ağ arayüzleri", symbol: "point.3.connected.trianglepath.dotted", tint: .teal)
                        ForEach(n.interfaces.filter { $0.isUp && ($0.bytesIn + $0.bytesOut > 0 || !$0.ipv4.isEmpty) && $0.kind != .loopback }) { i in
                            HStack(spacing: 10) {
                                Image(systemName: i.kind.symbol).frame(width: 22).foregroundStyle(Color.wtAccent)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(i.displayName.contains("(") ? "\(i.displayName) · \(i.name)" : "\(i.displayName) (\(i.name))").font(.callout.weight(.medium))
                                        if i.isPrimary { Pill(text: "Varsayılan yol", color: .blue) }
                                    }
                                    Text((i.ipv4 + i.ipv6.prefix(1)).joined(separator: " · ")).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                RateLabel(down: i.inRate, up: i.outRate, compact: true)
                                Text("Σ \(Fmt.bytes(i.bytesIn + i.bytesOut))").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "DNS sunucuları", symbol: "signpost.right.and.left", tint: .purple)
                            ForEach(n.dnsServers, id: \.self) { d in
                                HStack { Text(d).font(.callout.monospaced()); Spacer(); Text(DNSNames.name(d)).font(.caption).foregroundStyle(.secondary) }
                            }
                            if n.dnsServers.isEmpty { Text("Bilinmiyor").foregroundStyle(.secondary) }
                            HStack {
                                Spacer()
                                Button("DNS önbelleğini temizle") { Task { if let e = await app.flushDNS() { app.flash(e, ok: false) } else { app.flash("DNS önbelleği temizlendi") } } }
                                    .controlSize(.small).disabled(!app.helper.isConnected)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Proxy", symbol: "arrow.triangle.branch", tint: .orange)
                            if n.proxies.isEmpty { Text("Sistem proxy'si yok — trafik aracı sunucudan geçmiyor.").font(.callout).foregroundStyle(.secondary) }
                            ForEach(n.proxies.sorted { $0.key < $1.key }, id: \.key) { k, v in KV(key: k, value: v, mono: true) }
                        }
                    }
                }
            }
        }
    }
}

enum DNSNames {
    static func name(_ ip: String) -> String {
        switch ip {
        case "1.1.1.1", "1.0.0.1", "2606:4700:4700::1111": return "Cloudflare"
        case "8.8.8.8", "8.8.4.4", "2001:4860:4860::8888": return "Google"
        case "9.9.9.9", "149.112.112.112": return "Quad9"
        case "208.67.222.222", "208.67.220.220": return "OpenDNS"
        case "94.140.14.14", "94.140.15.15": return "AdGuard"
        default:
            if IPKit.isLocal(ip) { return "Yerel modem / VPN" }
            return IPKit.organization(ip) ?? ""
        }
    }
}

struct SignalBars: View {
    var rssi: Int
    var body: some View {
        let level = rssi > -55 ? 4 : rssi > -65 ? 3 : rssi > -72 ? 2 : rssi > -80 ? 1 : 0
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 2).fill(i < level ? (level >= 3 ? Color.green : (level == 2 ? .yellow : .orange)) : Color.white.opacity(0.12))
                    .frame(height: CGFloat(9 + i * 8))
            }
        }
    }
}

// MARK: - Diagnostics

struct DiagnosticsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var speed = true
    var body: some View {
        let n = app.network
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    HStack(spacing: 16) {
                        Image(systemName: "stethoscope").font(.system(size: 30)).foregroundStyle(Color.wtAccent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("İnternet neden yavaş?").font(.title3.weight(.semibold))
                            Text("Modeme ve internete gecikme/kayıp ölçülür, DNS hızı test edilir, isterseniz hız testi yapılır; sonuç sade bir dille açıklanır.").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Hız testi (~15 sn)", isOn: $speed).toggleStyle(.checkbox)
                        Button {
                            n.runDiagnostics(speedTest: speed)
                        } label: {
                            if n.diagnosticsRunning { HStack { ProgressView().controlSize(.small); Text("Ölçülüyor…") } } else { Text("Tanılamayı Başlat") }
                        }
                        .buttonStyle(.borderedProminent).disabled(n.diagnosticsRunning)
                    }
                }
                if let r = n.lastDiagnostics {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(r.verdict).font(.title3.weight(.semibold))
                            HStack(spacing: 14) {
                                if let d = r.downloadMbps { DiagGauge(title: "İndirme", value: d, unit: "Mbit/s", max: 1000, tint: .wtDown) }
                                if let u = r.uploadMbps { DiagGauge(title: "Yükleme", value: u, unit: "Mbit/s", max: 500, tint: .wtUp) }
                                if let rpm = r.responsivenessRPM { DiagGauge(title: "Tepkisellik", value: Double(rpm), unit: "RPM", max: 3000, tint: .green) }
                                if let dns = r.dnsMs { DiagGauge(title: "DNS", value: dns, unit: "ms", max: 300, tint: .purple, lowerIsBetter: true) }
                            }
                            Divider().opacity(0.4)
                            ForEach(r.pings, id: \.target) { p in
                                HStack {
                                    Text(p.label).frame(width: 200, alignment: .leading)
                                    Text(p.avgMs.map { String(format: "%.0f ms", $0) } ?? "yanıt yok").monospacedDigit().frame(width: 90, alignment: .trailing)
                                    Text("kayıp %\(Int(p.lossPercent))").foregroundStyle(p.lossPercent > 0 ? .orange : .secondary).frame(width: 90, alignment: .trailing)
                                    Spacer()
                                }.font(.callout)
                            }
                        }
                    }
                    ForEach(r.findings) { f in
                        Card(padding: 12) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: f.severity == 0 ? "checkmark.circle.fill" : (f.severity == 1 ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                                    .foregroundStyle(f.severity == 0 ? .green : (f.severity == 1 ? .orange : .red))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.title).font(.callout.weight(.semibold))
                                    Text(f.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct DiagGauge: View {
    var title: String
    var value: Double
    var unit: String
    var max: Double
    var tint: Color
    var lowerIsBetter = false
    var body: some View {
        VStack(spacing: 6) {
            RingGauge(value: lowerIsBetter ? 1 - min(1, value / max) : min(1, value / max), tint: tint, lineWidth: 7,
                      label: value >= 100 ? String(format: "%.0f", value) : String(format: "%.1f", value), caption: unit)
                .frame(width: 84, height: 84)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Packets & DNS (helper)

struct PacketsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var watchApp: String = ""
    @ViewState private var capturing = false
    @ViewState private var inspected: PacketEvent?
    @ViewState private var filter = ""

    var body: some View {
        let h = app.helper
        let selectedPids = app.network.app(watchApp)?.pids ?? []
        let packets = h.packetLog.suffix(500).reversed().filter { p in
            filter.isEmpty || p.src.contains(filter) || p.dst.contains(filter) || p.info.localizedCaseInsensitiveContains(filter)
                || (h.readablePackets && PacketDecoder.decode(p).summary.localizedCaseInsensitiveContains(filter))
        }
        VStack(alignment: .leading, spacing: 12) {
            HelperRequiredNote(feature: "Paket ve DNS izleme")
            HStack(alignment: .top, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "DNS sorguları", symbol: "signpost.right.and.left.fill", tint: .purple, subtitle: "Hangi uygulama hangi adresi sordu (canlı)")
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(h.dnsLog.suffix(400).reversed()) { q in
                                    HStack(spacing: 8) {
                                        Text(TR.time(q.time)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 60, alignment: .leading)
                                        Text(q.process.isEmpty ? "—" : q.process).font(.caption).foregroundStyle(q.process.isEmpty ? .tertiary : .primary)
                                            .lineLimit(1).truncationMode(.tail).frame(width: 150, alignment: .leading)
                                            .help(q.process.isEmpty ? "Sorguyu soran uygulama paketten anlaşılamadı (çoğunlukla sistemin DNS servisi)" : q.process)
                                        Text(q.name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(h.readablePackets ? dnsTypeWords(q.type) : q.type).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(minHeight: 300)
                    }
                }
                .frame(maxWidth: 420)
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Paket izleyici", symbol: "waveform.path.ecg", tint: .blue,
                                   subtitle: "Seçilen uygulamanın paketleri · ayrıntı için pakete tıklayın") {
                            Toggle("İnsan okuyabilir", isOn: Binding(get: { h.readablePackets }, set: { h.readablePackets = $0 }))
                                .toggleStyle(.switch).controlSize(.small)
                                .help("Açıkken paketler sade dille anlatılır (\"Şifreli veri alındı\", \"Bağlantı açılıyor\"); kapalıyken ham başlık özeti görünür")
                        }
                        HStack {
                            Picker("Uygulama", selection: $watchApp) {
                                Text("Seçin…").tag("")
                                ForEach(app.network.apps.filter { !$0.pids.isEmpty }) { a in Text(a.name).tag(a.id) }
                            }
                            .frame(maxWidth: 260)
                            Button(h.watchingApp == nil ? "İzle" : "Durdur") {
                                Task {
                                    if h.watchingApp != nil { await h.watchPackets(app: nil, pids: []) }
                                    else { await h.watchPackets(app: watchApp, pids: selectedPids) }
                                }
                            }
                            .disabled(!h.isConnected || (watchApp.isEmpty && h.watchingApp == nil))
                            if h.watchingApp != nil {
                                Button { h.packetLog.removeAll() } label: { Image(systemName: "trash") }
                                    .help("Listeyi temizle").accessibilityLabel("Listeyi temizle")
                            }
                            TextField("Süz", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 140)
                            Spacer()
                            Button {
                                Task { await captureFile() }
                            } label: { capturing ? AnyView(ProgressView().controlSize(.small)) : AnyView(Label("30 sn kaydet (.pcap)", systemImage: "record.circle")) }
                            .disabled(!h.isConnected || capturing)
                            .help("Wireshark ile açılabilen tam paket kaydı")
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(packets) { p in
                                    PacketRow(p: p, readable: h.readablePackets)
                                        .onTapGesture { inspected = p }
                                }
                            }
                        }
                        .frame(minHeight: 300)
                        .overlay {
                            if h.packetLog.isEmpty {
                                EmptyStateView(symbol: "waveform.path.ecg",
                                               title: h.watchingApp == nil ? "Paket izlenmiyor" : "Paket bekleniyor…",
                                               message: h.isConnected
                                                   ? "Bir uygulama seçip İzle'ye basın. Pakete tıklayınca başlıklar, okunabilir içerik ve ham baytlar görünür. HTTPS gibi şifreli içerik anahtarsız okunamaz; açıkta giden kısımlar (site adı, DNS, şifresiz HTTP) gösterilir."
                                                   : "Paket izlemek için yardımcı servisi kurun (Ayarlar › Yardımcı Servis).")
                            }
                        }
                    }
                }
            }
        }
        .onAppear { if let w = h.watchingApp { watchApp = w } }
        // Switching apps while watching moves the watch to the new app and starts a fresh list.
        .onChange(of: watchApp) { _, new in
            guard h.watchingApp != nil, new != h.watchingApp else { return }
            Task { await h.watchPackets(app: new.isEmpty ? nil : new, pids: app.network.app(new)?.pids ?? []) }
        }
        // New helper processes of the watched app (a browser opening a tab) join the watch.
        .onChange(of: h.watchingApp.flatMap { app.network.app($0)?.pids.sorted() } ?? []) { _, pids in
            guard let w = h.watchingApp, !pids.isEmpty, pids != h.watchingPids else { return }
            Task { await h.watchPackets(app: w, pids: pids) }
        }
        .onChange(of: h.watchingApp) { _, w in if let w, w != watchApp { watchApp = w } }
        .sheet(item: $inspected) { PacketInspector(packet: $0) }
    }

    func dnsTypeWords(_ t: String) -> String {
        switch t {
        case "A": return "IPv4 adresi"
        case "AAAA": return "IPv6 adresi"
        case "HTTPS", "SVCB": return "bağlantı bilgisi"
        case "PTR": return "ters arama"
        case "CNAME": return "takma ad"
        case "SRV": return "hizmet"
        case "TXT": return "metin"
        case "MX": return "e-posta sunucusu"
        default: return t
        }
    }

    func captureFile() async {
        capturing = true
        let pid = app.network.app(watchApp)?.pids.first
        let dir = AppPaths.capturesDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("watchtower-\(Int(Date().timeIntervalSince1970)).pcap").path
        do {
            let r = try await app.helper.request(HelperCmd.captureFile, ["pid": pid.map { .number(Double($0)) } ?? .null, "seconds": 30, "path": .string(file), "uid": .number(Double(getuid()))], timeout: 75)
            if let tmp = r["tempPath"]?.stringValue {
                try? FileManager.default.removeItem(atPath: file)
                try FileManager.default.copyItem(atPath: tmp, toPath: file)
            }
            app.flash("30 saniyelik kayıt kaydedildi: İndirilenler/Watchtower Kayıtları")
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
        } catch { app.flash("Kayıt alınamadı: \(error.localizedDescription)", ok: false) }
        capturing = false
    }
}
