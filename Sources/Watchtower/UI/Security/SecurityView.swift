import SwiftUI

struct SecurityView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let s = app.security
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Güvenlik", subtitle: "Zararlı yazılım belirtileri, açılışta çalışanlar, izinler ve sistem korumaları", symbol: "shield.lefthalf.filled", tint: .red) {
                HStack(spacing: 10) {
                    if s.scanning { ProgressView().controlSize(.small) }
                    if let d = s.lastScan { Text("Son tarama \(TR.ago(d))").font(.caption).foregroundStyle(.secondary) }
                    Button { s.refresh() } label: { Label("Yeniden Tara", systemImage: "arrow.clockwise") }.disabled(s.scanning)
                }
            }
            TabStrip(items: SecurityTab.allCases, selection: $app.securityTab, title: \.title, badge: { tab in
                switch tab {
                case .startup: return s.launchItems.filter { $0.riskLevel >= 1 && !$0.disabled }.count
                case .extensions: return s.browserExtensions.filter { $0.riskLevel >= 2 }.count
                case .processes: return s.suspiciousProcesses.filter { $0.level >= 2 }.count
                default: return nil
                }
            })
            Group {
                switch app.securityTab {
                case .overview: SecurityOverviewTab()
                case .startup: StartupItemsTab()
                case .extensions: ExtensionsTab()
                case .privacy: PrivacyTab()
                case .network: NetworkSecurityTab()
                case .processes: ProcessAuditTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }
}

// MARK: - Overview

struct SecurityOverviewTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    HStack(spacing: 20) {
                        RingGauge(value: Double(s.score) / 100, tint: s.score >= 80 ? .green : (s.score >= 60 ? .orange : .red), lineWidth: 9, label: "\(s.score)", caption: "güvenlik")
                            .frame(width: 110, height: 110)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verdict(s.score)).font(.title3.weight(.semibold))
                            Text("Puan; macOS korumalarının açık olup olmadığına, açılışta çalışan imzasız/şüpheli öğelere, güçlü tarayıcı uzantılarına ve imzasız çalışan süreçlere göre hesaplanır.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 14) {
                                CountChip(n: s.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count, label: "şüpheli başlangıç öğesi", color: .red)
                                CountChip(n: s.suspiciousProcesses.filter { $0.level >= 2 }.count, label: "şüpheli süreç", color: .red)
                                CountChip(n: s.browserExtensions.filter { $0.riskLevel >= 2 }.count, label: "geniş yetkili uzantı", color: .orange)
                            }
                        }
                        Spacer()
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(s.posture) { c in
                        Card(padding: 12) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: c.status.symbol).foregroundStyle(c.status.color).font(.title3)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(c.title).font(.callout.weight(.semibold))
                                        Spacer()
                                        Text(c.value).font(.caption.weight(.semibold)).foregroundStyle(c.status.color)
                                    }
                                    Text(c.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    if let a = c.settingsAnchor, c.status.rawValue >= 2 {
                                        Button("Ayarları Aç") { PermissionCenter.openSettings(a) }.controlSize(.small).padding(.top, 2)
                                    }
                                }
                            }
                        }
                    }
                }
                if let p = s.profilesSummary, !p.isEmpty {
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "person.badge.key.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Yapılandırma profilleri").font(.callout.weight(.semibold))
                                Text(p).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                AIExplainButton(kind: "güvenlik durumu", subject: "Mac'in güvenlik durumu", facts: {
                    var f: [String: String] = ["puan": "\(s.score)/100"]
                    for c in s.posture { f[c.title] = c.value }
                    f["şüpheli başlangıç öğeleri"] = s.launchItems.filter { $0.riskLevel >= 1 && !$0.disabled }.prefix(10).map { "\($0.displayName) (\($0.reasons.joined(separator: "; ")))" }.joined(separator: " | ")
                    f["şüpheli süreçler"] = s.suspiciousProcesses.prefix(10).map { "\($0.name): \($0.reason)" }.joined(separator: " | ")
                    f["geniş yetkili uzantılar"] = s.browserExtensions.filter { $0.riskLevel >= 1 }.prefix(10).map { "\($0.name) (\($0.browser))" }.joined(separator: ", ")
                    return f
                })
            }
        }
    }

    func verdict(_ score: Int) -> String {
        if score >= 85 { return "Mac'iniz iyi korunuyor" }
        if score >= 65 { return "Birkaç konu dikkatinizi istiyor" }
        return "Önemli güvenlik sorunları var"
    }
}

struct CountChip: View {
    var n: Int
    var label: String
    var color: Color
    var body: some View {
        HStack(spacing: 4) {
            Text("\(n)").font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(n > 0 ? color : .secondary)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Startup items

struct StartupItemsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var filter = 0
    @ViewState private var search = ""
    @ViewState private var confirm: LaunchItem?
    @ViewState private var working: String?

    var body: some View {
        let s = app.security
        let items = s.launchItems.filter { i in
            (filter == 0 || (filter == 1 && i.riskLevel >= 1) || (filter == 2 && i.signing?.kind != .apple))
            && (search.isEmpty || i.displayName.localizedCaseInsensitiveContains(search) || i.label.localizedCaseInsensitiveContains(search))
        }.sorted { ($0.riskScore, $0.displayName) > ($1.riskScore, $1.displayName) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Bunlar Mac açıldığında veya oturum açtığınızda kendiliğinden çalışan programlardır. Zararlı yazılımlar kalıcı olmak için çoğunlukla buraya yerleşir. Devre dışı bıraktığınız öğe güvenli bir yere taşınır; istediğiniz zaman geri yükleyebilirsiniz.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Picker("", selection: $filter) { Text("Tümü").tag(0); Text("İncelenmesi gerekenler").tag(1); Text("Apple dışı").tag(2) }
                        .pickerStyle(.segmented).frame(width: 380)
                    TextField("Ara", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
                    Spacer()
                    Button("Giriş Öğeleri Ayarları") { PermissionCenter.openSettings("login") }
                }
                ForEach(items) { item in
                    LaunchItemRow(item: item, working: working == item.id, disable: { confirm = item })
                }
                if !s.quarantined.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Devre dışı bıraktıklarınız", symbol: "archivebox.fill", tint: .secondary, subtitle: "Geri yüklenebilir")
                            ForEach(s.quarantined) { q in
                                HStack {
                                    Text(q.label).font(.callout)
                                    Text(TR.ago(q.date)).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Geri Yükle") {
                                        Task { if let e = await s.restore(q, helper: app.helper) { app.flash(e, ok: false) } else { app.flash("\(q.label) geri yüklendi") } }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("\(confirm?.displayName ?? "") devre dışı bırakılsın mı?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("Devre Dışı Bırak") {
                guard let item = confirm else { return }
                working = item.id
                Task {
                    if let e = await s.disable(item, helper: app.helper) { app.flash(e, ok: false) } else { app.flash("\(item.displayName) artık açılışta çalışmayacak") }
                    working = nil
                }
            }
        } message: { Text("Öğe durdurulur ve dosyası Watchtower'ın karantina klasörüne taşınır. Bir uygulamanın parçasıysa o uygulamanın bazı özellikleri çalışmayabilir.") }
    }
}

struct LaunchItemRow: View {
    private var app: AppModel { AppModel.shared }
    var item: LaunchItem
    var working: Bool
    var disable: () -> Void
    @ViewState private var expanded = false
    var body: some View {
        let i = item
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    AppIconView(path: i.executable.flatMap { ProcKit.outermostAppBundle(of: $0) } ?? i.executable, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(i.displayName).font(.callout.weight(.semibold)).lineLimit(1)
                            if i.isRunning { Pill(text: "Çalışıyor", color: .green) }
                            if i.disabled { Pill(text: "Devre dışı", color: .secondary) }
                            if !i.exists { Pill(text: "Programı silinmiş", color: .orange) }
                        }
                        Text("\(scopeTitle(i.scope)) · \(i.label)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    SignatureBadge(info: i.signing)
                    Pill(text: i.riskTitle, color: i.riskColor)
                    if working { ProgressView().controlSize(.small) }
                    else if !i.disabled && i.scope != .loginItem {
                        Button("Devre Dışı Bırak") { disable() }.controlSize(.small).disabled(i.scope == .daemon && !app.helper.isConnected)
                            .help(i.scope == .daemon && !app.helper.isConnected ? "Sistem servisleri için yardımcı servis gerekir" : "")
                    }
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: { Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 0 : -90)) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if !i.reasons.isEmpty {
                    Text(i.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(i.riskLevel >= 1 ? i.riskColor : .secondary).fixedSize(horizontal: false, vertical: true)
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        if let e = i.executable { KV(key: "Program", value: AIPrivacy.path(e), mono: true) }
                        if !i.arguments.isEmpty { KV(key: "Argümanlar", value: i.arguments.joined(separator: " "), mono: true) }
                        if let p = i.plistPath { KV(key: "Tanım dosyası", value: AIPrivacy.path(p), mono: true) }
                        KV(key: "Ne zaman çalışır", value: [i.runAtLoad ? "açılışta" : nil, i.keepAlive ? "sürekli (kapanınca yeniden başlar)" : nil, i.interval.map { "her \(Fmt.duration(Double($0)))" }].compactMap { $0 }.joined(separator: ", ").ifEmpty("istek üzerine"))
                        if let c = i.created { KV(key: "Eklenme", value: TR.date(c)) }
                        HStack {
                            if let p = i.plistPath { Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }.controlSize(.small) }
                            Spacer()
                            AIExplainButton(kind: "başlangıç öğesi", subject: i.displayName, facts: {
                                var f: [String: String] = ["etiket": i.label, "tür": scopeTitle(i.scope), "imza": i.signing?.label ?? "bilinmiyor", "risk nedenleri": i.reasons.joined(separator: "; ")]
                                if let e = i.executable { f["program"] = AIPrivacy.path(e) }
                                if !i.arguments.isEmpty { f["argümanlar"] = AIPrivacy.text(i.arguments.prefix(8).joined(separator: " ")) }
                                if let o = i.ownerApp { f["uygulama"] = o }
                                return f
                            }, compact: true)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    func scopeTitle(_ s: LaunchItem.Scope) -> String {
        switch s {
        case .userAgent: return "Kullanıcı ajanı"
        case .globalAgent: return "Tüm kullanıcılar için ajan"
        case .daemon: return "Sistem servisi (root)"
        case .loginItem: return "Giriş öğesi"
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

// MARK: - Extensions

struct ExtensionsTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Tarayıcı uzantıları", symbol: "puzzlepiece.extension.fill", tint: .orange, subtitle: "Geniş yetkili uzantılar ziyaret ettiğiniz her sayfayı okuyabilir")
                        if s.browserExtensions.isEmpty { Text("Uzantı bulunamadı.").foregroundStyle(.secondary) }
                        ForEach(s.browserExtensions.sorted { $0.riskLevel > $1.riskLevel }) { e in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "puzzlepiece.fill").foregroundStyle([Color.green, .orange, .red][e.riskLevel]).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(e.name).font(.callout.weight(.medium))
                                        Text("\(e.browser) · \(e.profile) · v\(e.version)").font(.caption2).foregroundStyle(.secondary)
                                        if !e.enabled { Pill(text: "Kapalı", color: .secondary) }
                                    }
                                    if !e.powerful.isEmpty {
                                        Text("Yetkiler: " + e.powerful.joined(separator: ", ")).font(.caption).foregroundStyle(e.riskLevel >= 2 ? .orange : .secondary).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: e.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                                AIExplainButton(kind: "tarayıcı uzantısı", subject: e.name, facts: { ["ad": e.name, "tarayıcı": e.browser, "kimlik": e.extID, "sürüm": e.version, "yetkiler": e.permissions.prefix(30).joined(separator: ", ")] }, compact: true)
                            }
                            .padding(.vertical, 2)
                        }
                        Text("Bir uzantıyı kaldırmak için ilgili tarayıcının Uzantılar sayfasını kullanın.").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Sistem uzantıları", symbol: "gearshape.2.fill", tint: .blue, subtitle: "Ağ filtreleri, VPN'ler, sürücüler ve güvenlik yazılımları")
                        if s.systemExtensions.isEmpty { Text("Yüklü sistem uzantısı yok.").foregroundStyle(.secondary) }
                        ForEach(s.systemExtensions) { x in
                            HStack {
                                Image(systemName: x.enabled ? "checkmark.circle.fill" : "circle").foregroundStyle(x.enabled ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(x.name).font(.callout)
                                    Text("\(x.category) · \(x.bundleID) · Takım \(x.teamID)").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(x.state).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !s.kernelExtensions.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Üçüncü taraf çekirdek uzantıları", symbol: "cpu", tint: .red, subtitle: "Eski tip sürücüler; sistemin en derinine erişir")
                            ForEach(s.kernelExtensions, id: \.self) { k in Text(k).font(.callout.monospaced()) }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Privacy (TCC)

struct PrivacyTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var search = ""
    var body: some View {
        let s = app.security
        let entries = s.tcc.filter { search.isEmpty || $0.clientName.localizedCaseInsensitiveContains(search) || $0.serviceTitle.localizedCaseInsensitiveContains(search) }
        let byService = Dictionary(grouping: entries, by: \.serviceTitle).sorted { $0.key < $1.key }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !s.tccAvailable {
                    Card(padding: 12) {
                        HStack {
                            Image(systemName: "lock.shield").foregroundStyle(.orange).font(.title3)
                            Text("Hangi uygulamanın kameranıza, mikrofonunuza, ekranınıza ve dosyalarınıza erişebildiğini görmek için Watchtower'a Tam Disk Erişimi verin.")
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("İzin Ver") { PermissionCenter.openSettings("fda") }
                        }
                    }
                }
                HStack {
                    TextField("Uygulama veya izin ara", text: $search).textFieldStyle(.roundedBorder).frame(width: 260)
                    Spacer()
                    Button("Gizlilik Ayarlarını Aç") { PermissionCenter.openSettings("privacy") }
                }
                // Top-aligned: cards of different heights otherwise float in the middle of their row.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(byService, id: \.key) { title, list in
                        Card(padding: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                CardHeader(title: title, symbol: list.first?.symbol ?? "lock", tint: .blue, subtitle: "\(list.filter(\.allowed).count) izinli")
                                ForEach(list.sorted { ($0.allowed ? 0 : 1, $0.clientName) < ($1.allowed ? 0 : 1, $1.clientName) }) { e in
                                    HStack(spacing: 8) {
                                        AppIconView(path: e.clientPath, size: 18)
                                        Text(e.clientName).font(.callout).lineLimit(1)
                                        Spacer()
                                        if let m = e.modified { Text(TR.day(m)).font(.caption2).foregroundStyle(.tertiary) }
                                        Image(systemName: e.allowed ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(e.allowed ? .green : .secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Network security

struct NetworkSecurityTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        let n = app.network
        let open = n.snapshot.listening.filter { ["*", "0.0.0.0", "::", ""].contains($0.localAddr) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Dışarıya açık kapılar", symbol: "door.left.hand.open", tint: open.isEmpty ? .green : .orange, subtitle: "Aynı ağdaki cihazların ulaşabildiği programlar")
                            if open.isEmpty { Text("Dışarıdan bağlantı kabul eden program yok.").font(.callout).foregroundStyle(.secondary) }
                            ForEach(open) { f in
                                HStack {
                                    Text(f.appName).font(.callout)
                                    if let what = PortNames.name(f.localPort, udp: f.proto.hasPrefix("udp"), appKey: f.appKey) {
                                        Text(what).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(f.proto.uppercased()) \(String(f.localPort))").font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "VPN sızıntı kontrolü", symbol: "lock.trianglebadge.exclamationmark", tint: .green)
                            if !n.vpn.active { Text("VPN kapalı.").font(.callout).foregroundStyle(.secondary) }
                            else {
                                let bypass = n.apps.filter { $0.bypassFlows > 0 && !$0.isVPNCarrier }
                                if bypass.isEmpty { Label("Tüm trafik VPN tünelinden geçiyor.", systemImage: "checkmark.shield.fill").foregroundStyle(.green).font(.callout) }
                                ForEach(bypass) { a in
                                    HStack { Text(a.name).font(.callout); Spacer(); Text("\(a.bypassFlows) bağlantı VPN dışı").font(.caption).foregroundStyle(.orange) }
                                }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Hosts dosyası", symbol: "doc.text.fill", tint: .purple, subtitle: "Alan adlarını yönlendiren sistem dosyası (/etc/hosts)")
                        let custom = s.hosts.filter { !$0.managedByWatchtower }
                        if custom.isEmpty { Text("Değiştirilmemiş — yalnız standart kayıtlar var\(s.hosts.contains { $0.managedByWatchtower } ? " (ve Watchtower'ın engel listesi)" : "").").font(.callout).foregroundStyle(.secondary) }
                        ForEach(custom) { h in
                            HStack {
                                Text(h.host).font(.callout.monospaced())
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                                Text(h.ip).font(.callout.monospaced()).foregroundStyle(.secondary)
                                Spacer()
                                if h.suspicious { Pill(text: "Şüpheli yönlendirme", color: .red) }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "DNS ve proxy", symbol: "signpost.right.and.left.fill", tint: .blue)
                        ForEach(n.dnsServers, id: \.self) { d in
                            HStack { Text(d).font(.callout.monospaced()); Spacer(); Text(DNSNames.name(d)).font(.caption).foregroundStyle(.secondary) }
                        }
                        if !n.proxies.isEmpty {
                            Label("Sistem proxy'si tanımlı: trafiğiniz aracı bir sunucudan geçiyor. Bunu siz kurmadıysanız inceleyin.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Process audit

struct ProcessAuditTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.security
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Watchtower çalışan her programın dijital imzasını ve konumunu denetler: imzasız, geçici klasörlerden çalışan, gizli adlı veya diskten silinmiş halde çalışmaya devam eden programlar şüphelidir.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if s.suspiciousProcesses.isEmpty {
                    EmptyStateView(symbol: "checkmark.shield.fill", title: "Şüpheli süreç yok", message: "Çalışan tüm programlar imzalı ve olağan konumlarda.")
                }
                ForEach(s.suspiciousProcesses.sorted { $0.level > $1.level }) { p in
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: p.level >= 2 ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill").foregroundStyle(p.level >= 2 ? .red : .orange).font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(p.name).font(.callout.weight(.semibold))
                                    Text("PID \(String(p.pid))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    SignatureBadge(info: p.signing)
                                }
                                Text(p.reason).font(.caption).foregroundStyle(.secondary)
                                Text(AIPrivacy.path(p.path)).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 6) {
                                HStack {
                                    Button("Durdur") { Task { if let e = await app.signal(pid: p.pid, SIGSTOP) { app.flash(e, ok: false) } else { app.flash("\(p.name) duraklatıldı") } } }.controlSize(.small)
                                    Button("Sonlandır") { Task { if let e = await app.signal(pid: p.pid, SIGKILL) { app.flash(e, ok: false) } else { app.flash("\(p.name) sonlandırıldı") } } }.controlSize(.small)
                                }
                                AIExplainButton(kind: "şüpheli süreç", subject: p.name, facts: { ["ad": p.name, "konum": AIPrivacy.path(p.path), "neden şüpheli": p.reason, "imza": p.signing?.label ?? "imzasız"] }, compact: true)
                            }
                        }
                    }
                }
            }
        }
    }
}
