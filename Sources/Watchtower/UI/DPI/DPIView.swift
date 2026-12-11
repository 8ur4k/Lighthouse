import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "DPI Bypass": the switch, the per-app choice, the techniques, secure DNS, a site test and the service itself.
struct DPIView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let dpi = app.dpi
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "DPI Bypass", subtitle: "VPN kullanmadan, DPI tabanlı internet engellerini aşar",
                             symbol: AppSection.dpi.symbol, tint: AppSection.dpi.tint) {
                    DPIStatePill()
                }
                if let err = dpi.actionError {
                    DPINotice(symbol: "exclamationmark.triangle.fill", color: .orange, title: err, detail: nil) {
                        Button("Kapat") { dpi.actionError = nil }.buttonStyle(.borderless)
                    }
                }
                switch dpi.state {
                case .notInstalled, .installing:
                    DPIInstallCard()
                case .disabled:
                    DPIDisabledCard()
                case .connecting:
                    Card { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("DPI Bypass servisine bağlanılıyor…").foregroundStyle(.secondary) } }
                case .failed(let message):
                    DPIFailedCard(message: message)
                case .running, .outdated:
                    if dpi.state == .outdated || dpi.updateAvailable { DPIUpdateBanner(required: dpi.state == .outdated) }
                    DPIMainCard()
                    if dpi.configLoaded {
                        DPIScopeCard()
                        if !dpi.hasSiteLists {
                            // An older service would apply the strong techniques to every site (no site lists there).
                            DPIMethodsLockedCard()
                        } else {
                            DPIMethodsCard()
                            DPISitesCard()
                        }
                        DPIDNSCard()
                    }
                    DPISiteTestCard()
                    DPIActivityCard()
                    DPIServiceCard()
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
    }
}

// MARK: - Pieces

private struct DPIStatePill: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        if dpi.isActive {
            HStack(spacing: 6) { LiveDot(color: .mint); Text("Etkin").font(.callout.weight(.semibold)).foregroundStyle(.mint) }
        } else if dpi.isRunning && dpi.status.safeMode {
            Pill(text: "Güvenli mod", color: .orange, symbol: "exclamationmark.shield.fill")
        } else if dpi.isRunning {
            Pill(text: "Kapalı", color: .secondary, symbol: "pause.fill")
        } else {
            Pill(text: dpi.state.title, color: .secondary)
        }
    }
}

private struct DPINotice<Actions: View>: View {
    var symbol: String
    var color: Color
    var title: String
    var detail: String?
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.25)))
    }
}

private extension DPINotice where Actions == EmptyView {
    init(symbol: String, color: Color, title: String, detail: String?) {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}

private struct FeatureRow: View {
    var symbol: String
    var title: String
    var detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.mint).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Not installed / disabled / failed

private struct DPIInstallCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "DPI Bypass servisini kurun", symbol: "shippingbox.fill", tint: .mint,
                           subtitle: "Watchtower'dan bağımsız çalışan küçük bir sistem servisi")
                VStack(alignment: .leading, spacing: 10) {
                    FeatureRow(symbol: "scissors", title: "Paket parçalama ve sıra bozma",
                               detail: "TLS ClientHello ve HTTP istekleri TCP parçalarına bölünür, gerekirse sırası bozulur; DPI cihazı site adını göremez.")
                    FeatureRow(symbol: "theatermasks.fill", title: "ClientHello manipülasyonu (SNI aldatma)",
                               detail: "İstenirse önce başka bir site adıyla sahte bir ClientHello gönderilir; sansür cihazı onu görür, asıl sunucuya ulaşmaz.")
                    FeatureRow(symbol: "lock.shield.fill", title: "Güvenli DNS",
                               detail: "DNS sorguları şifreli (DNS-over-HTTPS) gider; sahte DNS yanıtlarıyla yapılan engeller de aşılır.")
                    FeatureRow(symbol: "macwindow.on.rectangle", title: "Tüm Mac ya da seçili uygulamalar",
                               detail: "Varsayılan olarak tüm cihazda çalışır; dilerseniz yalnızca seçtiğiniz uygulamalara uygulanır.")
                    FeatureRow(symbol: "power", title: "Açılışta kendiliğinden başlar",
                               detail: "Watchtower'ı hiç açmasanız da bilgisayar açılınca devreye girer. İstediğiniz an devre dışı bırakabilir ya da tamamen kaldırabilirsiniz.")
                }
                HStack {
                    Button {
                        Task { await dpi.install() }
                    } label: {
                        Label(dpi.state == .installing ? "Kuruluyor…" : "Kur ve Başlat", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.mint)
                    .disabled(dpi.busy)
                    Text("Kurulumda Mac parolanız bir kez sorulur. VPN gerekmez.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DPIDisabledCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Servis devre dışı", symbol: "pause.circle.fill", tint: .orange,
                           subtitle: "DPI Bypass çalışmıyor ve bilgisayar açılınca da başlamayacak. Ayarlarınız saklanıyor.")
                HStack(spacing: 10) {
                    Button {
                        Task { await dpi.install() }
                    } label: { Label("Etkinleştir", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).tint(.mint)
                    .disabled(dpi.busy)
                    Button("Tamamen Kaldır…", role: .destructive) { confirmRemove = true }
                        .disabled(dpi.busy)
                    Spacer()
                    Text("Etkinleştirmek için Mac parolanız sorulur.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("DPI Bypass servisi kaldırılsın mı?", isPresented: $confirmRemove) {
            Button("Kaldır", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("Servis, ayarları ve güvenlik duvarı kuralları sistemden silinir. İstediğiniz zaman yeniden kurabilirsiniz.") }
    }
}

private struct DPIFailedCard: View {
    private var app: AppModel { AppModel.shared }
    var message: String
    @ViewState private var confirmRemove = false
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Servise ulaşılamıyor", symbol: "exclamationmark.triangle.fill", tint: .orange, subtitle: message)
                Text("Servis kurulu ama yanıt vermiyor. Yeniden kurmak çoğu zaman sorunu giderir; internetiniz bu sırada normal çalışır.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button { Task { await dpi.install() } } label: { Label("Yeniden Kur", systemImage: "arrow.clockwise") }
                        .buttonStyle(.borderedProminent).tint(.mint).disabled(dpi.busy)
                    Button("Devre Dışı Bırak") { Task { await dpi.disableService() } }.disabled(dpi.busy)
                    Button("Kaldır…", role: .destructive) { confirmRemove = true }.disabled(dpi.busy)
                }
            }
        }
        .confirmationDialog("DPI Bypass servisi kaldırılsın mı?", isPresented: $confirmRemove) {
            Button("Kaldır", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("Servis, ayarları ve güvenlik duvarı kuralları sistemden silinir.") }
    }
}

private struct DPIUpdateBanner: View {
    private var app: AppModel { AppModel.shared }
    var required: Bool
    var body: some View {
        let dpi = app.dpi
        DPINotice(symbol: "arrow.down.circle.fill", color: required ? .orange : .mint,
                  title: required ? "DPI Bypass servisinin güncellenmesi gerekiyor" : "DPI Bypass servisinin yeni sürümü hazır",
                  detail: required ? "Kurulu servis bu Watchtower sürümüyle tam uyumlu değil."
                    : "Bu güncelleme otomatik engelli site listesini kaldırır (normal siteleri yanlışlıkla ekliyordu); engelli siteler sahte paketle zaten ilk girişte açılıyor. Mac parolanız sorulur.") {
            Button(dpi.busy ? "Güncelleniyor…" : "Güncelle") { Task { await dpi.install() } }
                .buttonStyle(.borderedProminent).tint(required ? .orange : .mint).disabled(dpi.busy)
        }
    }
}

// MARK: - Main switch

private struct DPIMainCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle().fill((dpi.isActive ? Color.mint : Color.secondary).opacity(0.16)).frame(width: 54, height: 54)
                        Image(systemName: dpi.isActive ? "shield.lefthalf.filled" : "shield.slash")
                            .font(.system(size: 24, weight: .semibold)).foregroundStyle(dpi.isActive ? Color.mint : Color.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dpi.isActive ? "DPI Bypass açık" : (s.safeMode ? "Güvenli modda durduruldu" : "DPI Bypass kapalı"))
                            .font(.title3.weight(.semibold))
                        Text(headline).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { dpi.config.enabled && !s.safeMode }, set: { dpi.setEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.large).labelsHidden()
                        .disabled(!dpi.configLoaded)
                }
                if s.safeMode {
                    DPINotice(symbol: "exclamationmark.shield.fill", color: .orange, title: "Güvenli mod",
                              detail: s.safeReason ?? "İnternetiniz etkilenmesin diye DPI Bypass durduruldu.") {
                        Button("Yeniden Dene") { dpi.setEnabled(true) }.buttonStyle(.borderedProminent).tint(.orange)
                    }
                }
                if let e = s.error {
                    DPINotice(symbol: "xmark.octagon.fill", color: .red, title: "DPI Bypass başlatılamadı", detail: e)
                }
                ForEach(s.warnings, id: \.self) { w in
                    DPINotice(symbol: "exclamationmark.triangle.fill", color: .yellow, title: w, detail: nil)
                }
                if dpi.isActive || s.total > 0 {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        StatTile(title: "Aktarılan bağlantı", value: Fmt.count(s.total), subtitle: "Şu an açık: \(Fmt.count(s.relayActive))",
                                 symbol: "arrow.left.arrow.right", tint: .mint)
                        StatTile(title: "Yöntem uygulanan", value: Fmt.count(s.desynced),
                                 subtitle: s.retries > 0 ? "Başka yöntemle denenen: \(Fmt.count(s.retries)) · açılan: \(Fmt.count(s.retryWins))"
                                    : (s.untouched > 0 ? "Dokunulmayan: \(Fmt.count(s.untouched))" : "Tüm HTTPS/HTTP bağlantıları"),
                                 symbol: "scissors", tint: .teal)
                        StatTile(title: "Aktarılan veri", value: Fmt.bytes(s.bytesDown + s.bytesUp),
                                 subtitle: "↓ \(Fmt.bytes(s.bytesDown))  ↑ \(Fmt.bytes(s.bytesUp))", symbol: "externaldrive.connected.to.line.below", tint: .blue)
                        StatTile(title: "Güvenli DNS", value: dpi.config.secureDNS ? Fmt.count(s.dnsViaDoH) : "Kapalı",
                                 subtitle: dpi.config.secureDNS ? (s.dnsAvgMs > 0 ? "şifreli sorgu · ort. \(String(s.dnsAvgMs)) ms" : "şifreli sorgu") : "DNS olduğu gibi gidiyor",
                                 symbol: "lock.shield", tint: .indigo)
                    }
                }
                Divider().opacity(0.4)
                Toggle(isOn: Binding(get: { dpi.config.startAtBoot }, set: { v in dpi.update { $0.startAtBoot = v } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Bilgisayar açılınca otomatik başlat")
                        Text("Watchtower'ı açmasanız bile DPI Bypass açılışta kendiliğinden devreye girer.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!dpi.configLoaded)
                HStack(spacing: 10) {
                    verificationLabel
                    Spacer()
                    Button {
                        Task { await dpi.verify() }
                    } label: {
                        if s.verifying { ProgressView().controlSize(.small) } else { Label("Doğrula", systemImage: "checkmark.seal") }
                    }
                    .disabled(!dpi.isActive || s.verifying)
                    .help("Bir deneme bağlantısıyla trafiğin gerçekten DPI Bypass'tan geçtiğini sınar")
                }
            }
        }
    }

    private var headline: String {
        let dpi = app.dpi
        let s = dpi.status
        if dpi.isActive {
            let scope = dpi.config.scope == .all ? "Tüm Mac'teki" : "Seçili uygulamaların"
            return "\(scope) HTTPS ve HTTP bağlantıları DPI atlatma yöntemleriyle gönderiliyor."
        }
        if s.safeMode { return "Bir sorun algılandı; trafik doğrudan gidiyor." }
        if dpi.config.enabled { return "Başlatılıyor…" }
        return "Bağlantılar olduğu gibi gidiyor. Açmak için anahtarı kullanın."
    }

    @ViewBuilder private var verificationLabel: some View {
        let s = app.dpi.status
        if let msg = s.verificationMessage {
            HStack(spacing: 6) {
                Image(systemName: s.verificationOK == true ? "checkmark.circle.fill" : (s.verificationOK == false ? "xmark.circle.fill" : "questionmark.circle"))
                    .foregroundStyle(s.verificationOK == true ? Color.green : (s.verificationOK == false ? Color.red : Color.secondary))
                VStack(alignment: .leading, spacing: 0) {
                    Text(msg).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if let t = s.verificationTime { Text(TR.ago(t)).font(.caption2).foregroundStyle(.tertiary) }
                }
            }
        } else {
            Text("Açıldıktan birkaç saniye sonra servis kendini otomatik olarak sınar.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Scope (whole Mac / selected apps)

private struct DPIScopeCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        let scope = dpi.config.scope
        let list = scope == .all ? dpi.config.excludedApps : dpi.config.includedApps
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Uygulamalar", symbol: "macwindow.on.rectangle", tint: .mint,
                           subtitle: scope == .all ? "DPI Bypass tüm cihazda çalışır; listedekiler hariç." : "DPI Bypass yalnızca listedeki uygulamalara uygulanır.")
                Picker("", selection: Binding(get: { dpi.config.scope }, set: { v in dpi.update { $0.scope = v } })) {
                    Text("Tüm cihaz").tag(DPIScope.all)
                    Text("Seçili uygulamalar").tag(DPIScope.selected)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)

                Text(scope == .all ? "Hariç tutulan uygulamalar" : "DPI Bypass uygulanacak uygulamalar")
                    .font(.subheadline.weight(.semibold))
                if list.isEmpty {
                    Text(scope == .all ? "Hiçbir uygulama hariç tutulmadı: tüm uygulamalar DPI Bypass'tan geçiyor."
                                       : "Henüz uygulama seçilmedi: şu an hiçbir bağlantıya yöntem uygulanmıyor.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(list) { a in
                            HStack(spacing: 10) {
                                AppIconView(path: a.path, size: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(a.name).font(.callout)
                                    Text(a.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Button { remove(a) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain).help("Listeden çıkar")
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button { addFromPanel() } label: { Label("Uygulama Ekle…", systemImage: "plus") }
                    let suggestions = suggestionsList(excluding: Set(list.map(\.path)))
                    if !suggestions.isEmpty {
                        Menu {
                            ForEach(suggestions, id: \.path) { s in
                                Button(s.name) { add([s]) }
                            }
                        } label: { Label("Son görülenlerden", systemImage: "clock") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                }
                Text("Bir uygulamanın tüm yardımcı süreçleri (ör. tarayıcının ağ işlemi) de ona dahildir.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func suggestionsList(excluding: Set<String>) -> [DPIApp] {
        var seen = Set<String>()
        var out: [DPIApp] = []
        for a in app.dpi.status.apps where a.key.hasPrefix("/") && !excluding.contains(a.key) && seen.insert(a.key).inserted {
            out.append(DPIApp(name: a.name, path: a.key))
        }
        for a in app.network.apps where (a.path ?? "").hasSuffix(".app") && !a.isVPNCarrier {
            guard let p = a.path, !excluding.contains(p), seen.insert(p).inserted else { continue }
            out.append(DPIApp(name: a.name, path: p))
        }
        return Array(out.prefix(20))
    }

    private func add(_ apps: [DPIApp]) {
        app.dpi.update { c in
            if c.scope == .all { c.excludedApps += apps.filter { n in !c.excludedApps.contains { $0.path == n.path } } }
            else { c.includedApps += apps.filter { n in !c.includedApps.contains { $0.path == n.path } } }
        }
    }

    private func remove(_ a: DPIApp) {
        app.dpi.update { c in
            if c.scope == .all { c.excludedApps.removeAll { $0.path == a.path } } else { c.includedApps.removeAll { $0.path == a.path } }
        }
    }

    private func addFromPanel() {
        let p = NSOpenPanel()
        p.title = "Uygulama Seçin"
        p.prompt = "Ekle"
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowedContentTypes = [.applicationBundle, .unixExecutable]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK else { return }
        let apps = p.urls.map { url -> DPIApp in
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            return DPIApp(name: name, path: url.path)
        }
        add(apps)
    }
}

// MARK: - Techniques

private struct DPIMethodsCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var hostDraft = ""
    var body: some View {
        let dpi = app.dpi
        let c = dpi.config
        let preset = DPIPreset.detect(c)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Yöntemler", symbol: "scissors", tint: .teal, subtitle: "Bir site açılmazsa onu “Elle eklenen siteler”e ekleyin ya da daha güçlü bir seviye deneyin.")
                Picker("", selection: Binding(get: { preset }, set: { p in if p != .custom { dpi.update { p.apply(to: &$0) } } })) {
                    ForEach(DPIPreset.allCases) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                toggle("Açılmayan bağlantıda başka yöntem dene",
                       "Bir site yanıt vermeden bağlantıyı keserse sıradaki yöntem yeni bir bağlantıyla denenir; işe yarayan bir saat hatırlanır.",
                       \.autoFallback)

                Group {
                    Text("HTTPS (TLS)").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    Text("Parçalama ve ölçülmüş sahte paket her siteye uygulanır; diğer yöntemler yalnızca elle eklenen sitelere.").font(.caption).foregroundStyle(.secondary)
                    toggle("Her siteye sahte paket gönder",
                           "Engelli bir site ilk girişte açılır, beklemek gerekmez. Sahte paket yalnızca ağ ölçülebildiyse gider ve sunuculara ulaşmaz; VPN içinde gönderilmez.",
                           \.fakeEverySite)
                    toggle("ClientHello'yu parçalara böl", "İlk paket 1 bayt, ikinci kesim site adının (SNI) ortasından yapılır.", \.splitTLS)
                    toggle("TLS kaydını ikiye böl", "ClientHello, site adının ortasından iki ayrı TLS kaydına bölünür. Türk Telekom gibi parçaları birleştiren DPI'lar bunu çözemez.", \.tlsRecordSplit)
                    toggle("Sırayı boz (disorder)", "İlk parça yolda kaybolacak şekilde gönderilir ve en son ulaşır: parçalar ters sırayla gider.", \.disorder)
                    toggle("Sahte ClientHello gönder (SNI aldatma)", "Önce başka bir site adıyla, sunucuya ulaşmayacak sahte bir ClientHello gönderilir. Deneyseldir.", \.fakeClientHello)
                    if c.fakeClientHello {
                        HStack(spacing: 12) {
                            Text("Sahte site adı").font(.callout).foregroundStyle(.secondary)
                            TextField("www.google.com", text: $hostDraft)
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                                .onSubmit { commitHost() }
                        }
                        .padding(.leading, 28)
                        toggle("Ömrü (TTL) otomatik bul", "Her ağda internet sağlayıcısının ilk yönlendiricisi ölçülür; sahte paket onu geçecek kadar uzun, sunucuya ulaşmayacak kadar kısa ömürle gönderilir.", \.fakeAutoTTL).padding(.leading, 28)
                        HStack(spacing: 12) {
                            Stepper(value: Binding(get: { dpi.config.fakeTTL }, set: { v in dpi.update { $0.fakeTTL = v } }), in: 1...32) {
                                Text(c.fakeAutoTTL ? "Ölçülemezse TTL \(String(c.fakeTTL))" : "TTL \(String(c.fakeTTL))").font(.callout.monospacedDigit())
                            }
                            .help("Sahte paketin ömrü: sansür cihazına ulaşacak kadar uzun, sunucuya ulaşmayacak kadar kısa olmalı (genelde 3–8).")
                        }
                        .padding(.leading, 28)
                        toggle("Sahte pakete geçersiz sıra numarası ver", "Önerilmez: sıra numaralarını izleyen DPI'lar böyle bir paketi yok sayar.", \.fakeBadSeq).padding(.leading, 28)
                    }
                }
                Group {
                    Text("HTTP").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    toggle("HTTP isteğini parçalara böl", "İstek, yöntem ve site adı (Host) ortasından bölünerek gönderilir.", \.splitHTTP)
                    toggle("Host başlığını değiştir", "“Host:” başlığı “hoSt:” olarak ve boşluksuz yazılır.", \.httpHostTricks)
                }
                Group {
                    Text("Diğer").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    toggle("QUIC'i (HTTP/3) engelle", "Tarayıcılar QUIC yerine TCP kullanır; yöntemler yalnızca TCP'de işe yarar. Yalnızca “Tüm cihaz” kapsamında uygulanır.", \.blockQUIC)
                }
            }
        }
        .onAppear { hostDraft = dpi.config.fakeHost }
        .onChange(of: dpi.config.fakeHost) { _, v in hostDraft = v }
    }

    private func commitHost() {
        let h = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if DPIConfig.isPlainHostname(h) {
            app.dpi.update { $0.fakeHost = h }
        } else {
            hostDraft = app.dpi.config.fakeHost
        }
    }

    private func toggle(_ title: String, _ detail: String, _ kp: WritableKeyPath<DPIConfig, Bool>) -> some View {
        let dpi = app.dpi
        return Toggle(isOn: Binding(get: { dpi.config[keyPath: kp] }, set: { v in dpi.update { $0[keyPath: kp] = v } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }
}

private struct DPIMethodsLockedCard: View {
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: "Yöntemler", symbol: "scissors", tint: .teal, subtitle: "Servis güncellenince açılır.")
                Text("Kurulu servis eski sürüm: yeni yöntemleri her siteye uygular ve bazı banka ve e-Devlet sitelerini bozabilir. Yöntem ayarları ve engelli site listesi, yukarıdaki “Güncelle” ile servis güncellendikten sonra kullanılabilir.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Blocked sites

private struct DPISitesCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var draft = ""
    var body: some View {
        let dpi = app.dpi
        let c = dpi.config
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Elle eklenen siteler", symbol: "hand.raised.fill", tint: .orange,
                           subtitle: "Genelde gerekmez: engelli siteler sahte paketle ilk girişte açılır.")
                Text("Yine de açılmayan bir site olursa buraya ekleyin; ona güçlü yöntemler (TLS kaydı bölme, sırayı bozma) uygulanır. Bunlar her siteye uygulanmaz, çünkü bazı banka, e-Devlet ve operatör siteleri reddeder. Liste kendiliğinden dolmaz.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                if c.strongHosts.isEmpty {
                    Text("Liste boş.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(c.strongHosts, id: \.self) { h in
                            HStack(spacing: 8) {
                                Image(systemName: "globe").foregroundStyle(.secondary)
                                Text(h).font(.callout)
                                Spacer()
                                Button { dpi.update { $0.strongHosts.removeAll { $0 == h } } } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain).help("Listeden çıkar")
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    TextField("ör. site.com", text: $draft)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit { add() }
                    Button { add() } label: { Label("Ekle", systemImage: "plus") }
                        .disabled(DPIConfig.siteName(draft) == nil)
                }

                Divider().opacity(0.4)
                Toggle(isOn: Binding(get: { dpi.config.strongForAll }, set: { v in dpi.update { $0.strongForAll = v } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Güçlü yöntemleri tüm sitelere uygula")
                        Text("Önerilmez: bunları reddeden siteler (bazı bankalar, e-Devlet, Microsoft girişi) otomatik denemeyle yine açılır ama ilk bağlantı birkaç saniye gecikebilir.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }

    private func add() {
        guard let h = DPIConfig.siteName(draft) else { return }
        app.dpi.update { c in if !c.strongHosts.contains(h) { c.strongHosts.append(h) } }
        draft = ""
    }
}

// MARK: - DNS

private struct DPIDNSCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var flushing = false
    var body: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Güvenli DNS", symbol: "lock.shield.fill", tint: .indigo,
                           subtitle: "Sahte DNS yanıtlarıyla yapılan engelleri aşar (DNS-over-HTTPS).")
                Toggle(isOn: Binding(get: { dpi.config.secureDNS }, set: { v in dpi.update { $0.secureDNS = v } })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DNS sorgularını şifreli gönder")
                        Text("Yerel ağ adları (yazıcı, modem) ve VPN içindeki sorgular olduğu gibi gider.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                if dpi.config.secureDNS {
                    Picker("Sağlayıcı", selection: Binding(get: { dpi.config.dnsProvider }, set: { v in dpi.update { $0.dnsProvider = v } })) {
                        ForEach(DPIDNSProvider.allCases) { p in Text(p.title).tag(p) }
                    }
                    .frame(maxWidth: 320)
                    HStack(spacing: 14) {
                        if s.dnsOK == false || s.dnsDegraded {
                            Label("Sağlayıcıya ulaşılamıyor\(s.dnsError.map { ": \($0)" } ?? "")", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.caption)
                        } else if s.dnsOK == true {
                            Label("Çalışıyor", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                        }
                        Text("Sorgu: \(Fmt.count(s.dnsQueries)) · şifreli: \(Fmt.count(s.dnsViaDoH))" + (s.dnsFallbacks > 0 ? " · yedek: \(Fmt.count(s.dnsFallbacks))" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            flushing = true
                            Task { await dpi.flushDNS(); flushing = false }
                        } label: { Label(flushing ? "Temizleniyor…" : "DNS Önbelleğini Temizle", systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(flushing)
                    }
                }
            }
        }
    }
}

// MARK: - Site test

private struct DPISiteTestCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var host = "discord.com"
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: "Site Testi", symbol: "stethoscope", tint: .blue, subtitle: "Bir sitenin şu an açılıp açılmadığını dener.")
                HStack(spacing: 10) {
                    TextField("discord.com", text: $host)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                        .onSubmit { run() }
                    Button { run() } label: {
                        if dpi.testingSite { ProgressView().controlSize(.small) } else { Label("Test Et", systemImage: "play.fill") }
                    }
                    .disabled(dpi.testingSite)
                }
                HStack(spacing: 6) {
                    Text("Hızlı:").font(.caption).foregroundStyle(.secondary)
                    ForEach(["discord.com", "www.roblox.com", "gateway.discord.gg", "cdn.discordapp.com"], id: \.self) { h in
                        Button(h) { host = h; run() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(dpi.testingSite)
                    }
                }
                if let t = dpi.siteTest {
                    HStack(spacing: 8) {
                        Image(systemName: t.ok ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(t.ok ? Color.green : Color.red)
                        Text(t.host).font(.callout.weight(.semibold))
                        Text(t.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func run() {
        let h = host
        Task { await app.dpi.testSite(h) }
    }
}

// MARK: - Activity

private struct DPIActivityCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.dpi.status
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: "Son bağlantılar", symbol: "list.bullet.rectangle", tint: .mint,
                           subtitle: "DPI Bypass'tan geçen son bağlantılar ve uygulanan yöntem")
                if s.recent.isEmpty {
                    Text(app.dpi.isActive ? "Henüz bağlantı yok. Bir site açtığınızda burada görünür." : "DPI Bypass açıkken bağlantılar burada listelenir.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(s.recent.prefix(14)) { e in
                            HStack(spacing: 8) {
                                AppIconView(path: e.appKey.hasPrefix("/") ? e.appKey : nil, size: 16)
                                Text(e.host).font(.callout).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(e.app).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Pill(text: methodTitle(e.method), color: e.method == "—" ? .secondary : .teal)
                                Text(TR.time(e.time)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                if !s.apps.isEmpty {
                    Divider().opacity(0.4)
                    Text("Uygulamalara göre").font(.subheadline.weight(.semibold))
                    VStack(spacing: 5) {
                        ForEach(s.apps.prefix(8)) { a in
                            HStack(spacing: 8) {
                                AppIconView(path: a.key.hasPrefix("/") ? a.key : nil, size: 16)
                                Text(a.name).font(.callout).lineLimit(1)
                                Spacer()
                                Text("\(Fmt.count(a.connections)) bağlantı · \(Fmt.count(a.desynced)) yöntemli").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func methodTitle(_ m: String) -> String {
        if m == "—" || m.isEmpty { return "dokunulmadı" }
        return m.split(separator: "+").map { part -> String in
            switch part {
            case "split": return "parçalama"
            case "tlsrec": return "TLS kaydı"
            case "disorder": return "sıra bozma"
            case "fake": return "sahte SNI"
            case "hoSt": return "Host"
            case "none": return "yöntemsiz"
            case "auto": return "otomatik"
            default: return String(part)
            }
        }.joined(separator: " + ")
    }
}

// MARK: - Service

private struct DPIServiceCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    @ViewState private var confirmDisable = false
    var body: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Servis", symbol: "gearshape.2.fill", tint: .gray,
                           subtitle: "DPI Bypass, Watchtower'dan bağımsız bir sistem servisi olarak çalışır.")
                VStack(spacing: 6) {
                    KV(key: "Durum", value: dpi.state.title)
                    if let started = s.startedAt { KV(key: "Çalışma süresi", value: "\(TR.ago(started)) başladı") }
                    KV(key: "Protokol", value: "v\(String(s.version))")
                    KV(key: "Kayıt dosyası", value: DPI.logPath, mono: true)
                }
                HStack(spacing: 10) {
                    Button("Devre Dışı Bırak…") { confirmDisable = true }.disabled(dpi.busy)
                    Button("Yeniden Kur") { Task { await dpi.install() } }.disabled(dpi.busy)
                    Button("Kaldır…", role: .destructive) { confirmRemove = true }.disabled(dpi.busy)
                    Spacer()
                    Button("Kaydı Göster") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: DPI.logPath)]) }
                        .buttonStyle(.borderless)
                }
                Text("“Devre dışı bırak” servisi durdurur ve açılışta başlatmaz; ayarlar kalır. “Kaldır” her şeyi sistemden siler.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("DPI Bypass servisi devre dışı bırakılsın mı?", isPresented: $confirmDisable) {
            Button("Devre Dışı Bırak") { Task { await dpi.disableService() } }
        } message: { Text("Servis durur ve bilgisayar açılınca başlamaz. Yeniden etkinleştirmek için Mac parolanız sorulur.") }
        .confirmationDialog("DPI Bypass servisi kaldırılsın mı?", isPresented: $confirmRemove) {
            Button("Kaldır", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("Servis, ayarları ve güvenlik duvarı kuralları sistemden silinir. İstediğiniz zaman yeniden kurabilirsiniz.") }
    }
}
