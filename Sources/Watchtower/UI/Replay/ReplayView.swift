import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Carbon.HIToolbox

/// "Replay Buffer": the last minutes of the screen kept on disk, saved with a shortcut; settings, recordings and the
/// service itself.
struct ReplayView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let r = app.replay
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Replay Buffer", subtitle: "Ekranın son dakikalarını hep hazırda tutar; bir kısayolla anında kaydedersiniz",
                             symbol: AppSection.replay.symbol, tint: AppSection.replay.tint) {
                    ReplayStatePill()
                }
                if let err = r.actionError {
                    RNotice(symbol: "exclamationmark.triangle.fill", color: .orange, title: err, detail: nil) {
                        Button("Kapat") { r.actionError = nil }.buttonStyle(.borderless)
                    }
                }
                switch r.state {
                case .notInstalled, .installing:
                    ReplayInstallCard()
                case .disabled:
                    ReplayDisabledCard()
                case .connecting:
                    Card { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Replay Buffer servisine bağlanılıyor…").foregroundStyle(.secondary) } }
                case .failed(let message):
                    ReplayFailedCard(message: message)
                case .running, .outdated:
                    if r.state == .outdated || r.updateAvailable { ReplayUpdateBanner(required: r.state == .outdated) }
                    ReplayAttentionCard()
                    // The recordings come first: they are what this screen is opened for most of the time.
                    ReplayRecordingsCard()
                    ReplayMainCard()
                    ReplayHotkeyCard()
                    ReplayQualityCard()
                    ReplayAppsCard()
                    ReplayAudioCard()
                    ReplayBehaviorCard()
                }
                if !(r.state == .running || r.state == .outdated) { ReplayRecordingsCard() }
                if r.isInstalled { ReplayServiceCard() }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
    }
}

// MARK: - Pieces

private struct ReplayStatePill: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        if r.isRecording {
            HStack(spacing: 6) { LiveDot(color: .red); Text("Kaydediyor").font(.callout.weight(.semibold)).foregroundStyle(.red) }
        } else if r.isRunning {
            Pill(text: r.status.stateTitle.isEmpty ? "Bekliyor" : r.status.stateTitle, color: r.needsAttention ? .orange : .secondary)
        } else {
            Pill(text: r.state.title, color: .secondary)
        }
    }
}

private struct RNotice<Actions: View>: View {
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

private extension RNotice where Actions == EmptyView {
    init(symbol: String, color: Color, title: String, detail: String?) {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}

private struct RFeature: View {
    var symbol: String
    var title: String
    var detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.red).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A row in a settings card: title + explanation on the left, the control on the right.
private struct RRow<Control: View>: View {
    var title: String
    var detail: String? = nil
    @ViewBuilder var control: Control
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

// MARK: - Not installed / disabled / failed / update

private struct ReplayInstallCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "Replay Buffer servisini kurun", symbol: "shippingbox.fill", tint: .red,
                           subtitle: "Watchtower'dan bağımsız çalışan küçük bir menü çubuğu uygulaması")
                VStack(alignment: .leading, spacing: 10) {
                    RFeature(symbol: "keyboard", title: "İstediğiniz kısayolla anında kayıt",
                             detail: "Varsayılan ⌥F10. Basınca tampondaki son dakikalar kaydedilir ve bir bildirim çıkar; bildirime tıklarsanız düzenleyici açılır.")
                    RFeature(symbol: "eye.slash.fill", title: "Uygulama sansürleme, gizleme ya da yalnızca seçilenler",
                             detail: "WhatsApp gibi bir uygulamanın pencerelerini bulanıklaştırın ya da hiç yokmuş gibi gizleyin; isterseniz yalnızca Discord gibi seçtiğiniz uygulamaları kaydedin. Bu uygulamaların sesi de kayda girmez.")
                    RFeature(symbol: "mic.fill", title: "Mikrofon önceliği ve gürültü engelleme",
                             detail: "Mikrofonlarınızı sıralayın; en öncelikli bağlı mikrofona kendiliğinden geçilir. Apple'ın ses ayrıştırma filtresiyle gürültü engellenir.")
                    RFeature(symbol: "scissors", title: "Dahili video düzenleyici",
                             detail: "Baştan ve sondan kırpın, ortadan bölüm silin, bölüm bölüm sistem sesini ve mikrofonu kısın, yükseltin ya da kapatın.")
                    RFeature(symbol: "power", title: "Oturum açılınca kendiliğinden başlar",
                             detail: "Watchtower kapalıyken de çalışır. İstediğiniz an devre dışı bırakabilir ya da tüm izleriyle kaldırabilirsiniz.")
                }
                Text("Kurulumdan sonra macOS, “Watchtower Replay” için ekran kaydı izni ister. Kayıt sürerken menü çubuğunda macOS'un mor kayıt simgesi görünür.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        Task { await r.install() }
                    } label: {
                        if r.state == .installing { ProgressView().controlSize(.small).padding(.horizontal, 20) } else { Label("Kur ve Başlat", systemImage: "arrow.down.circle.fill") }
                    }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(r.busy)
                    Spacer()
                }
            }
        }
    }
}

private struct ReplayDisabledCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Replay Buffer servisi devre dışı", symbol: "pause.circle.fill", tint: .secondary,
                           subtitle: "Servis kurulu ama çalışmıyor; oturum açılınca da başlamıyor. Ayarlar ve kayıtlar duruyor.")
                HStack {
                    Button { Task { await r.enableService() } } label: { Label("Etkinleştir", systemImage: "play.circle.fill") }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(r.busy)
                    Spacer()
                }
            }
        }
    }
}

private struct ReplayFailedCard: View {
    private var app: AppModel { AppModel.shared }
    var message: String
    var body: some View {
        let r = app.replay
        RNotice(symbol: "exclamationmark.triangle.fill", color: .orange, title: message,
                detail: "Servis çalışmıyor olabilir. Yeniden kurmak ayarlarınızı ve kayıtlarınızı silmez.") {
            Button("Yeniden kur") { Task { await r.install() } }.disabled(r.busy)
        }
    }
}

private struct ReplayUpdateBanner: View {
    private var app: AppModel { AppModel.shared }
    var required: Bool
    var body: some View {
        let r = app.replay
        RNotice(symbol: "arrow.down.circle.fill", color: required ? .orange : .green,
                title: required ? "Replay Buffer servisi güncellenmeli" : "Replay Buffer servisi için güncelleme var",
                detail: "Güncelleme ayarları ve kayıtları korur; birkaç saniye sürer.") {
            Button("Güncelle") { Task { await r.install() } }.buttonStyle(.borderedProminent).disabled(r.busy)
        }
    }
}

// MARK: - Main

private struct ReplayMainCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        let s = r.status
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle().fill((r.isRecording ? Color.red : Color.secondary).opacity(0.16)).frame(width: 54, height: 54)
                        Image(systemName: r.isRecording ? "record.circle.fill" : "record.circle").font(.system(size: 28)).foregroundStyle(r.isRecording ? .red : .secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Replay Buffer").font(.title3.weight(.semibold))
                        Text(s.stateTitle.isEmpty ? "—" : s.stateTitle).font(.callout).foregroundStyle(r.isRecording ? .red : .secondary)
                        if let m = s.message, !r.isRecording { Text(m).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { r.config.enabled }, set: { v in r.update { $0.enabled = v } }))
                        .toggleStyle(.switch).controlSize(.large).labelsHidden()
                }
                if !r.config.enabled {
                    Text("Kapalıyken tamponda hiçbir görüntü tutulmaz: kapattığınız anda silinir, açınca kayıt sıfırdan başlar.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if r.config.enabled {
                    let fill = s.target > 0 ? min(1, s.buffered / s.target) : 0
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Tampon: \(ReplayFormat.duration(Int(s.buffered))) / \(ReplayFormat.duration(r.config.bufferSeconds))").font(.callout.monospacedDigit())
                            Spacer()
                            Text("Diskte \(Fmt.bytes(s.bytes))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        ProgressView(value: fill).tint(.red)
                    }
                    HStack(spacing: 18) {
                        Label("\(String(Int(s.fps.rounded()))) FPS", systemImage: "speedometer").foregroundStyle(.secondary)
                        if let m = s.mic {
                            Label(m.name, systemImage: "mic.fill").foregroundStyle(.secondary).lineLimit(1)
                        } else if r.config.micEnabled {
                            Label("Mikrofon bağlı değil", systemImage: "mic.slash").foregroundStyle(.orange)
                        }
                        if r.config.appMode == .include {
                            Label("Yalnızca \(String(r.config.included.count)) uygulama", systemImage: "app.badge.checkmark").foregroundStyle(.secondary)
                        } else if !r.config.rules.isEmpty {
                            Label("\(String(r.config.rules.count)) uygulama sansürlü/gizli", systemImage: "eye.slash").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .font(.caption)
                }
                HStack(spacing: 10) {
                    Button {
                        r.saveNow()
                    } label: {
                        Label(s.saving ? "Kaydediliyor…" : "Son \(ReplayFormat.duration(r.config.bufferSeconds))'yı şimdi kaydet", systemImage: "square.and.arrow.down.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!r.isRecording || s.saving)
                    if let h = r.config.saveHotkey {
                        Text("ya da \(h.display) tuşlarına basın").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        try? FileManager.default.createDirectory(at: r.recordingsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(r.recordingsDir)
                    } label: { Label("Kayıtlar klasörü", systemImage: "folder") }
                }
            }
        }
    }
}

private struct ReplayAttentionCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        let s = r.status
        VStack(spacing: 10) {
            if !s.screenPermission {
                RNotice(symbol: "rectangle.dashed.badge.record", color: .orange, title: "Ekran kaydı izni gerekiyor",
                        detail: "Sistem Ayarları › Gizlilik ve Güvenlik › Ekran ve Sistem Sesi Kaydı bölümünde “Watchtower Replay”i açın. İzin verildikten sonra kayıt birkaç saniye içinde kendiliğinden başlar.") {
                    Button("İzin ver…") { r.requestPermissions() }
                }
            }
            if r.config.micEnabled && s.micPermission == "denied" {
                RNotice(symbol: "mic.slash.fill", color: .orange, title: "Mikrofon izni verilmemiş",
                        detail: "Sistem Ayarları › Gizlilik ve Güvenlik › Mikrofon bölümünde “Watchtower Replay”i açın.") {
                    Button("Ayarları aç…") { r.requestPermissions() }
                }
            }
            if !s.hotkeyFailed.isEmpty {
                RNotice(symbol: "keyboard.badge.exclamationmark", color: .orange, title: "Kısayol kullanılamıyor",
                        detail: "Seçtiğiniz tuş kombinasyonunu macOS ya da başka bir uygulama kullanıyor. Başka bir kombinasyon seçin.")
            }
            if s.state == "lowDisk" {
                RNotice(symbol: "internaldrive.fill", color: .orange, title: "Disk dolduğu için kayıt durdu",
                        detail: "Boş alan \(String(r.config.minFreeGB)) GB'ın üstüne çıkınca kayıt kendiliğinden sürer.")
            }
        }
    }
}

// MARK: - Shortcuts

private struct ReplayHotkeyCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Kısayollar", symbol: "keyboard", tint: .red, subtitle: "Her uygulamada, tam ekran oyunlarda bile çalışır")
                RRow(title: "Kaydı al", detail: "Tampondaki son \(ReplayFormat.duration(r.config.bufferSeconds)) kaydedilir.") {
                    HotkeyField(value: r.config.saveHotkey) { v in r.update { $0.saveHotkey = v } }
                }
                Divider()
                RRow(title: "Replay Buffer'ı aç / kapat", detail: "İsteğe bağlı: tamponu kısayolla duraklatıp yeniden başlatır.") {
                    HotkeyField(value: r.config.toggleHotkey) { v in r.update { $0.toggleHotkey = v } }
                }
            }
        }
    }
}

/// Click, then press the shortcut. ⌫ clears it, ⎋ cancels.
struct HotkeyField: View {
    var value: ReplayHotkey?
    var onChange: (ReplayHotkey?) -> Void
    @ViewState private var recording = false
    @ViewState private var monitor: Any?
    @ViewState private var hint: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button {
                recording ? stop() : begin()
            } label: {
                Text(recording ? "Tuşlara basın…" : (value?.display ?? "Yok"))
                    .font(.callout.monospaced().weight(.semibold))
                    .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .red : nil)
            if recording {
                Text(hint ?? "⌫ temizler · ⎋ vazgeçer").font(.caption2).foregroundStyle(hint == nil ? Color.secondary : .orange)
            }
        }
        .onDisappear { stop() }
    }

    private func begin() {
        hint = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if e.keyCode == UInt16(kVK_Escape) && flags.isEmpty { stop(); return nil }
            if (e.keyCode == UInt16(kVK_Delete) || e.keyCode == UInt16(kVK_ForwardDelete)) && flags.isEmpty {
                onChange(nil)
                stop()
                return nil
            }
            let key = ReplayHotkey(keyCode: UInt32(e.keyCode), modifiers: ReplayHotkey.carbonModifiers(cocoa: flags.rawValue))
            if key.isUsable {
                onChange(key)
                stop()
            } else {
                hint = "Bir değiştirici tuş ekleyin (⌘ ⌥ ⌃ ⇧) ya da F tuşu kullanın"
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

// MARK: - Length & quality

private struct ReplayQualityCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let r = app.replay
        let c = r.config
        let bps = r.bytesPerSecond
        let total = bps * Double(c.bufferSeconds)
        let d = r.selectedDisplay
        let out = c.resolution.size(forSource: d?.width ?? 2560, d?.height ?? 1600)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Süre ve kalite", symbol: "slider.horizontal.3", tint: .red)
                RRow(title: "Tutulacak süre", detail: "Kısayola bastığınızda kaydedilecek, ekranın son kısmı.") {
                    // − [süre] +: one control (the separate stepper stood apart from the menu, out of line).
                    HStack(spacing: 6) {
                        Button { r.update { $0.bufferSeconds -= step(c.bufferSeconds, up: false) } } label: {
                            Image(systemName: "minus").frame(width: 14)
                        }
                        .help("Kısalt")
                        Picker("", selection: Binding(get: { c.bufferSeconds }, set: { v in r.update { $0.bufferSeconds = v } })) {
                            ForEach(durationChoices(current: c.bufferSeconds), id: \.self) { s in Text(ReplayFormat.duration(s)).tag(s) }
                        }
                        .labelsHidden().frame(maxWidth: .infinity)
                        Button { r.update { $0.bufferSeconds += step(c.bufferSeconds, up: true) } } label: {
                            Image(systemName: "plus").frame(width: 14)
                        }
                        .help("Uzat")
                    }
                    .frame(width: 320)
                }
                // Estimate
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tahmini disk kullanımı: en fazla ~\(Fmt.bytes(total)) (dakikada ~\(Fmt.bytes(bps * 60)))")
                            .font(.callout.weight(.medium))
                        Text("Tampon bu boyutu aşmaz; eski kısımlar silinerek yer açılır. Ekran az değiştikçe gerçek boyut çok daha küçük olur. Kaydedilen her klip de tampondaki süre kadar yer kaplar.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if r.status.freeBytes > 0 && total > r.status.freeBytes - Double(c.minFreeGB) * 1e9 {
                            Text("Diskte yalnızca \(Fmt.bytes(r.status.freeBytes)) boş yer var: süreyi ya da kaliteyi düşürün.")
                                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
                Divider()
                if r.status.displays.count > 1 {
                    RRow(title: "Ekran") {
                        Picker("", selection: Binding(get: { c.displayID }, set: { v in r.update { $0.displayID = v } })) {
                            Text("Ana ekran").tag(UInt32?.none)
                            ForEach(r.status.displays) { d in Text("\(d.name) (\(String(d.width))×\(String(d.height)))").tag(UInt32?.some(d.id)) }
                        }
                        .labelsHidden().frame(width: 320)
                    }
                }
                RRow(title: "Çözünürlük", detail: "Kayıt: \(String(out.width))×\(String(out.height))") {
                    Picker("", selection: Binding(get: { c.resolution }, set: { v in r.update { $0.resolution = v } })) {
                        ForEach(ReplayResolution.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 320)
                }
                RRow(title: "Kare hızı") {
                    SegPicker(Binding(get: { c.fps }, set: { v in r.update { $0.fps = v } }),
                              ReplayConfig.fpsChoices.map { ($0, "\(String($0)) FPS") })
                        .frame(width: 320)
                }
                RRow(title: "Kalite") {
                    SegPicker(Binding(get: { c.quality }, set: { v in r.update { $0.quality = v } }),
                              ReplayQuality.allCases.map { ($0, $0.title) })
                        .frame(width: 320)
                }
                RRow(title: "Codec") {
                    Picker("", selection: Binding(get: { c.codec }, set: { v in r.update { $0.codec = v } })) {
                        ForEach(ReplayCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 320)
                }
                RRow(title: "Dosya biçimi") {
                    SegPicker(Binding(get: { c.container }, set: { v in r.update { $0.container = v } }),
                              [(ReplayContainer.mp4, "MP4"), (ReplayContainer.mov, "MOV")])
                        .frame(width: 160)
                }
                RRow(title: "Fare imlecini göster") {
                    Toggle("", isOn: Binding(get: { c.showCursor }, set: { v in r.update { $0.showCursor = v } })).labelsHidden().toggleStyle(.switch)
                }
                Text("Çözünürlük, kare hızı, kalite ya da codec değişince tampon baştan başlar.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func durationChoices(current: Int) -> [Int] {
        var l = ReplayConfig.durationChoices
        if !l.contains(current) { l.append(current); l.sort() }
        return l
    }

    private func step(_ v: Int, up: Bool) -> Int {
        let ref = up ? v : v - 1
        if ref < 60 { return 5 }
        if ref < 600 { return 30 }
        if ref < 3600 { return 300 }
        return 900
    }
}

// MARK: - Apps

private struct ReplayAppsCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let r = app.replay
        let c = r.config
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Uygulamalar", symbol: "macwindow.on.rectangle", tint: .red,
                           subtitle: "Ekranda neyin kayda gireceğini seçin")
                SegPicker(Binding(get: { c.appMode }, set: { v in r.update { $0.appMode = v } }),
                          [(ReplayAppMode.all, "Tüm ekran"), (ReplayAppMode.include, "Yalnızca seçili uygulamalar")])
                    .frame(width: 380)
                if c.appMode == .all {
                    Text("Ekrandaki her şey kaydedilir. Listeye eklediğiniz uygulamalar **sansürlenir** (pencereleri nerede görünürse bulanıklaştırılır) ya da **gizlenir** (pencereleri kayıtta hiç yokmuş gibi davranılır). Bu uygulamaların sesi kayda hiç girmez.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(c.rules) { rule in
                        HStack(spacing: 10) {
                            AppIconView(path: rule.app.path, size: 24)
                            Text(rule.app.name).font(.callout)
                            Spacer()
                            SegPicker(Binding(get: { rule.action }, set: { v in
                                r.update { cfg in if let i = cfg.rules.firstIndex(where: { $0.id == rule.id }) { cfg.rules[i].action = v } }
                            }), ReplayAppAction.allCases.map { ($0, $0.title) })
                            .frame(width: 190)
                            Button { r.update { $0.rules.removeAll { $0.id == rule.id } } } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Listeden çıkar")
                        }
                    }
                    HStack {
                        AddAppMenu(title: "Uygulama ekle", exclude: Set(c.rules.map(\.id))) { a in
                            r.update { $0.rules.append(ReplayAppRule(app: a, action: .censor)) }
                        }
                        Spacer()
                        if c.rules.contains(where: { $0.action == .censor }) {
                            Text("Sansür biçimi").font(.callout).foregroundStyle(.secondary)
                            SegPicker(Binding(get: { c.censorStyle }, set: { v in r.update { $0.censorStyle = v } }),
                                      ReplayCensorStyle.allCases.map { ($0, $0.title) })
                                .frame(width: 250)
                        }
                    }
                } else {
                    Text("Yalnızca bu uygulamaların pencereleri ve sesi kaydedilir; diğer her şey kayıtta hiç yokmuş gibi davranılır (arka plan boş kalır).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(c.included) { a in
                        HStack(spacing: 10) {
                            AppIconView(path: a.path, size: 24)
                            Text(a.name).font(.callout)
                            Spacer()
                            Button { r.update { $0.included.removeAll { $0.id == a.id } } } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Listeden çıkar")
                        }
                    }
                    if c.included.isEmpty {
                        Text("Liste boş: bir uygulama ekleyene kadar kayıt boş görünür.").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                    AddAppMenu(title: "Uygulama ekle", exclude: Set(c.included.map(\.id))) { a in r.update { $0.included.append(a) } }
                }
            }
        }
    }
}

/// Running apps first, then "choose another" (an .app from disk).
private struct AddAppMenu: View {
    var title: String
    var exclude: Set<String>
    var add: (ReplayApp) -> Void

    var body: some View {
        Menu {
            let running = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
                .compactMap { a -> ReplayApp? in
                    guard let id = a.bundleIdentifier, !exclude.contains(id) else { return nil }
                    return ReplayApp(bundleID: id, name: a.localizedName ?? id, path: a.bundleURL?.path ?? "")
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            Section("Açık uygulamalar") {
                ForEach(running) { a in
                    Button { add(a) } label: {
                        Label { Text(a.name) } icon: { Image(nsImage: IconCache.shared.icon(forPath: a.path)) }
                    }
                }
            }
            Divider()
            Button("Başka bir uygulama seç…") { choose() }
        } label: {
            Label(title, systemImage: "plus.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = true
        p.message = "Listeye eklenecek uygulamaları seçin"
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            guard let b = Bundle(url: u), let id = b.bundleIdentifier, !exclude.contains(id) else { continue }
            let name = (b.infoDictionary?["CFBundleDisplayName"] as? String) ?? (b.infoDictionary?["CFBundleName"] as? String) ?? u.deletingPathExtension().lastPathComponent
            add(ReplayApp(bundleID: id, name: name, path: u.path))
        }
    }
}

// MARK: - Audio

private struct ReplayAudioCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let r = app.replay
        let c = r.config
        let s = r.status
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Ses", symbol: "speaker.wave.2.fill", tint: .red,
                           subtitle: "Sistem sesi ve mikrofon ayrı izler olarak kaydedilir; düzenleyicide ayrı ayrı ayarlanabilir")
                RRow(title: "Sistem sesi", detail: "Uygulamaların sesleri (sansürlü, gizli ya da listede olmayan uygulamalar hariç).") {
                    Toggle("", isOn: Binding(get: { c.systemAudio }, set: { v in r.update { $0.systemAudio = v } })).labelsHidden().toggleStyle(.switch)
                }
                if c.systemAudio {
                    RRow(title: "Sistem sesi düzeyi") {
                        DBSlider(value: c.systemGainDB) { v in r.update { $0.systemGainDB = v } }
                    }
                }
                Divider()
                RRow(title: "Mikrofon") {
                    Toggle("", isOn: Binding(get: { c.micEnabled }, set: { v in r.update { $0.micEnabled = v } })).labelsHidden().toggleStyle(.switch)
                }
                if c.micEnabled {
                    micPriority(r: r, c: c, s: s)
                    Divider()
                    noise(r: r, c: c, s: s)
                }
            }
        }
    }

    @ViewBuilder private func micPriority(r: ReplayClient, c: ReplayConfig, s: ReplayStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mikrofon önceliği").font(.callout.weight(.medium))
            Text("Listedeki bağlı mikrofonlardan en üstteki kullanılır. Bir mikrofon takıldığında ya da çıkarıldığında kendiliğinden en öncelikli bağlı mikrofona geçilir.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(c.micPriority.enumerated()), id: \.element.id) { i, m in
                let connected = s.mics.contains { $0.uid == m.uid }
                let active = s.mic?.uid == m.uid
                HStack(spacing: 10) {
                    Text("\(String(i + 1)).").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                    Circle().fill(connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(m.name).font(.callout)
                    if active { Pill(text: "Kullanılıyor", color: .red, symbol: "mic.fill") }
                    else if !connected { Text("bağlı değil").font(.caption).foregroundStyle(.tertiary) }
                    Spacer()
                    Button { move(r, i, -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0)
                    Button { move(r, i, 1) } label: { Image(systemName: "chevron.down") }.disabled(i == c.micPriority.count - 1)
                    Button { r.update { $0.micPriority.remove(at: i) } } label: { Image(systemName: "minus.circle.fill") }.foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 2)
            }
            let addable = s.mics.filter { m in !c.micPriority.contains { $0.uid == m.uid } }
            HStack {
                Menu {
                    if addable.isEmpty { Text("Eklenecek başka bağlı mikrofon yok") }
                    ForEach(addable) { m in Button(m.name) { r.update { $0.micPriority.append(m) } } }
                } label: { Label("Mikrofon ekle", systemImage: "plus.circle.fill") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if let m = s.mic, !c.micPriority.contains(where: { $0.uid == m.uid }) {
                    Text("Şu an: \(m.name) (sistem varsayılanı)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Listedekilerin hiçbiri bağlı değilse sistemin varsayılan mikrofonunu kullan",
                   isOn: Binding(get: { c.micFallbackToDefault }, set: { v in r.update { $0.micFallbackToDefault = v } }))
                .font(.callout)
            if s.mic != nil {
                HStack(spacing: 8) {
                    Image(systemName: "waveform").foregroundStyle(.secondary)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(LinearGradient(colors: [.green, .yellow, .red], startPoint: .leading, endPoint: .trailing))
                                .frame(width: g.size.width * min(1, CGFloat(sqrt(s.micLevel))))
                        }
                    }
                    .frame(height: 6)
                    Text("Seviye").font(.caption).foregroundStyle(.secondary)
                }
            }
            RRow(title: "Mikrofon düzeyi") {
                DBSlider(value: c.micGainDB) { v in r.update { $0.micGainDB = v } }
            }
        }
    }

    @ViewBuilder private func noise(r: ReplayClient, c: ReplayConfig, s: ReplayStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RRow(title: "Gürültü engelleme") {
                SegPicker(Binding(get: { c.noise }, set: { v in r.update { $0.noise = v } }),
                          ReplayNoise.allCases.map { ($0, $0.title) })
                    .frame(width: 320)
            }
            switch c.noise {
            case .off:
                Text("Mikrofon olduğu gibi kaydedilir.").font(.caption).foregroundStyle(.secondary)
            case .auto:
                Text("Hafif bir filtre fan, klima, uğultu ve oda sesi gibi sürekli gürültüyü bastırır, konuşmanızı doğal bırakır; aradaki sessizlikler otomatik bir gürültü kapısıyla temizlenir. İşlemciyi neredeyse hiç kullanmaz."
                     + (s.isolationAvailable ? " Daha güçlü temizlik için: kaydı düzenleyicide açın ve kaydederken “Mikrofonu yapay zekâ ile temizle”yi seçin." : ""))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .manual:
                RRow(title: "Gürültü azaltma gücü", detail: "%0: kapalı · %100: en güçlü (ses biraz metalikleşebilir)") {
                    HStack {
                        Slider(value: Binding(get: { c.isolationPercent }, set: { v in r.update { $0.isolationPercent = v } }), in: 0...100, step: 5).frame(width: 200)
                        Text("%\(String(Int(c.isolationPercent)))").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                    }
                }
                RRow(title: "Gürültü kapısı eşiği", detail: "Bu seviyenin altındaki sesler kısılır. Konuşmanız kesiliyorsa eşiği düşürün.") {
                    HStack {
                        Slider(value: Binding(get: { c.gateDB }, set: { v in r.update { $0.gateDB = v } }), in: -90 ... -20, step: 1).frame(width: 200)
                        Text("\(String(Int(c.gateDB))) dB").font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
                    }
                }
                RRow(title: "Uğultu filtresi (85 Hz altı)", detail: "Masa titreşimi, klima ve elektrik uğultusunu keser.") {
                    Toggle("", isOn: Binding(get: { c.highPass }, set: { v in r.update { $0.highPass = v } })).labelsHidden().toggleStyle(.switch)
                }
            }
        }
    }

    private func move(_ r: ReplayClient, _ i: Int, _ d: Int) {
        r.update { cfg in
            let j = i + d
            guard j >= 0, j < cfg.micPriority.count else { return }
            cfg.micPriority.swapAt(i, j)
        }
    }
}

private struct DBSlider: View {
    var value: Double
    var set: (Double) -> Void
    var body: some View {
        HStack {
            Slider(value: Binding(get: { value }, set: { set(($0 * 2).rounded() / 2) }), in: -20...20).frame(width: 200)
            Text(value == 0 ? "0 dB" : String(format: "%+.1f dB", value)).font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
        }
    }
}

// MARK: - Behaviour

private struct ReplayBehaviorCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let r = app.replay
        let c = r.config
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Davranış", symbol: "gearshape.fill", tint: .red)
                toggle("Kayıt alınınca bildirim göster", "Bildirime tıklayınca düzenleyici açılır. Tıklamazsanız kayıt olduğu gibi saklanır.", \.notify)
                toggle("Kayıt alınınca ses çal", nil, \.sound)
                toggle("Mikrofon değişince bildir", nil, \.notifyMicSwitch)
                toggle("Ekran kilitliyken kaydı duraklat", "Kilit ekranı ve parola girişi kayda girmez.", \.pauseWhenLocked)
                toggle("Menü çubuğunda simge göster", "Simgeden kayıt alabilir, son kayıtları açabilir ve tamponu duraklatabilirsiniz.", \.showMenuBarIcon)
                RRow(title: "En az boş disk alanı", detail: "Boş alan bunun altına inerse kayıt durur, yer açılınca sürer.") {
                    Stepper("\(String(c.minFreeGB)) GB", value: Binding(get: { c.minFreeGB }, set: { v in r.update { $0.minFreeGB = v } }), in: 1...500)
                }
                RRow(title: "Kayıtların klasörü", detail: (r.recordingsDir.path as NSString).abbreviatingWithTildeInPath) {
                    HStack {
                        if !c.recordingsPath.isEmpty { Button("Varsayılan") { r.update { $0.recordingsPath = "" } } }
                        Button("Değiştir…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            p.canCreateDirectories = true
                            p.directoryURL = r.recordingsDir
                            if p.runModal() == .OK, let u = p.url { r.update { $0.recordingsPath = u.path } }
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ title: String, _ detail: String?, _ key: WritableKeyPath<ReplayConfig, Bool>) -> some View {
        let r = app.replay
        return RRow(title: title, detail: detail) {
            Toggle("", isOn: Binding(get: { r.config[keyPath: key] }, set: { v in r.update { $0[keyPath: key] = v } })).labelsHidden().toggleStyle(.switch)
        }
    }
}

// MARK: - Recordings

private struct ReplayRecordingsCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var showAll = false
    @ViewState private var selected: Set<String> = []
    @ViewState private var confirmTrash = false

    var body: some View {
        let r = app.replay
        let list = r.recordings
        let saving = r.saving
        let chosen = list.filter { selected.contains($0.id) }
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Kayıtlar", symbol: "film.stack", tint: .red,
                           subtitle: list.isEmpty ? "Henüz kayıt yok" : "\(String(list.count)) kayıt · \(Fmt.bytes(Double(list.reduce(0) { $0 + $1.size })))") {
                    // The selection sits in the header row, so the recordings never move down when one is selected.
                    if !chosen.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.square.fill").foregroundStyle(Color.accentColor)
                            Text("\(String(chosen.count)) kayıt seçili · \(Fmt.bytes(Double(chosen.reduce(0) { $0 + $1.size })))")
                                .font(.callout.weight(.medium)).lineLimit(1)
                            if chosen.count < list.count {
                                Button("Tümünü seç") { selected = Set(list.map(\.id)) }.buttonStyle(.borderless)
                            }
                            Button("Seçimi kaldır") { selected = [] }.buttonStyle(.borderless)
                            Button(role: .destructive) { confirmTrash = true } label: {
                                Label("Çöp Kutusu'na taşı", systemImage: "trash")
                            }
                            .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        .fixedSize()
                        .transition(.opacity)
                        Divider().frame(height: 16).padding(.horizontal, 4)
                    }
                    Button {
                        try? FileManager.default.createDirectory(at: r.recordingsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(r.recordingsDir)
                    } label: { Label("Klasörü aç", systemImage: "folder") }
                        .buttonStyle(.borderless)
                }
                if list.isEmpty && saving.isEmpty {
                    Text("Kısayola bastığınızda alınan kayıtlar burada görünür. Bir kayda tıklayınca burada oynatılır (tam ekran için oynatıcının sağ altındaki düğme); düzenlemek için makas düğmesini kullanın.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 520), spacing: 16)], spacing: 18) {
                        ForEach(saving) { rec in SavingTile(rec: rec) }
                        ForEach(showAll ? list : Array(list.prefix(12))) { rec in
                            RecordingTile(rec: rec, selected: selected.contains(rec.id), selecting: !chosen.isEmpty) {
                                if selected.contains(rec.id) { selected.remove(rec.id) } else { selected.insert(rec.id) }
                            }
                        }
                    }
                    if list.count > 12 {
                        Button(showAll ? "Daha az göster" : "Tümünü göster (\(String(list.count)))") { showAll.toggle() }.buttonStyle(.link)
                    }
                }
            }
        }
        .onChange(of: list.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .confirmationDialog("\(String(chosen.count)) kayıt Çöp Kutusu'na taşınsın mı?", isPresented: $confirmTrash) {
            Button("Çöp Kutusu'na taşı", role: .destructive) {
                r.trash(chosen)
                selected = []
            }
        } message: {
            Text("Çöp Kutusu'ndan geri alabilirsiniz.")
        }
    }
}

private struct RecordingTile: View {
    private var app: AppModel { AppModel.shared }
    var rec: ReplayRecording
    var selected: Bool
    /// Some recording is selected: the boxes stay visible on every tile.
    var selecting: Bool
    var toggle: () -> Void
    @ViewState private var thumb: NSImage?
    @ViewState private var duration: Double = 0
    @ViewState private var hover = false
    @ViewState private var confirmTrash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Group {
                    if let thumb {
                        Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(Color.white.opacity(0.05)).overlay(Image(systemName: "film").foregroundStyle(.tertiary))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                if hover {
                    Image(systemName: "play.fill").font(.system(size: 28)).foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(Circle().fill(.black.opacity(0.55)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.2))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                if duration > 0 {
                    Text(ReplayFormat.clock(duration)).font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.65)))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if hover {
                    Button { app.replay.open(rec) } label: {
                        Label("Düzenle", systemImage: "scissors").font(.callout.weight(.semibold))
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundStyle(.white)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help("Düzenleyicide aç")
                }
            }
            .overlay(alignment: .topTrailing) {
                if hover || selecting || selected {
                    Button(action: toggle) {
                        Image(systemName: selected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(selected ? Color.accentColor : .white)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(selected ? 0.0 : 0.35)).padding(2))
                            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.white : .clear).padding(5))
                            .shadow(color: .black.opacity(0.4), radius: 3)
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                    .help(selected ? "Seçimden çıkar" : "Seç (toplu silmek için)")
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: selected ? 4 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(rec.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            HStack {
                Text(TR.ago(rec.date)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(Fmt.bytes(rec.size)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { app.replay.playing = rec } }
        .help("İzlemek için tıklayın")
        .contextMenu {
            Button("İzle") { app.replay.playing = rec }
            Button("Düzenle") { app.replay.open(rec) }
            Button(selected ? "Seçimden çıkar" : "Seç") { toggle() }
            Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([rec.url]) }
            Divider()
            Button("Çöp Kutusu'na taşı", role: .destructive) { confirmTrash = true }
        }
        .confirmationDialog("“\(rec.name)” Çöp Kutusu'na taşınsın mı?", isPresented: $confirmTrash) {
            Button("Çöp Kutusu'na taşı", role: .destructive) { app.replay.trash(rec) }
        }
        .task(id: rec.id + String(rec.size)) {
            thumb = await ReplayLibrary.thumbnail(for: rec.url)
            duration = await ReplayLibrary.duration(of: rec.url)
        }
    }
}

/// A clip still being written (an edited clip saved from the editor, or one the service is saving).
private struct SavingTile: View {
    private var app: AppModel { AppModel.shared }
    var rec: ReplayRecording
    var body: some View {
        let p = app.replay.saveProgress[rec.name + "." + rec.url.pathExtension]
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Rectangle().fill(Color.white.opacity(0.05))
                VStack(spacing: 10) {
                    if let p {
                        ProgressView(value: p).frame(width: 160)
                        Text("Kaydediliyor… %\(String(Int(p * 100)))").font(.callout.weight(.semibold).monospacedDigit())
                    } else {
                        ProgressView().controlSize(.regular)
                        Text("Kaydediliyor…").font(.callout.weight(.semibold))
                    }
                    Text("Bitince burada açılır").font(.caption).foregroundStyle(.secondary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(rec.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            HStack {
                Text("Hazırlanıyor").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if rec.size > 0 { Text(Fmt.bytes(rec.size)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .help("Bu kayıt arka planda kaydediliyor")
    }
}

// MARK: - Service

private struct ReplayServiceCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var showRemove = false
    @ViewState private var deleteRecordings = false

    var body: some View {
        let r = app.replay
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Servis", symbol: "shippingbox", tint: .secondary,
                           subtitle: "“Watchtower Replay” oturum açılınca başlar; Watchtower kapalıyken de çalışır")
                KV(key: "Durum", value: r.state.title)
                if r.status.build > 0 { KV(key: "Servis sürümü", value: "\(String(r.status.build)) (bu Watchtower'daki: \(String(Replay.serviceBuild)))") }
                KV(key: "Konum", value: (Replay.supportDir.path as NSString).abbreviatingWithTildeInPath, mono: true)
                HStack(spacing: 10) {
                    if r.updateAvailable || r.state == .outdated || r.state != .running {
                        Button("Yeniden kur / güncelle") { Task { await r.install() } }.disabled(r.busy)
                    }
                    if r.state != .disabled {
                        Button("Devre dışı bırak") { Task { await r.disableService() } }.disabled(r.busy)
                    }
                    Spacer()
                    Button("Kaldır…", role: .destructive) { showRemove = true }.disabled(r.busy)
                }
            }
        }
        .sheet(isPresented: $showRemove) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Replay Buffer kaldırılsın mı?").font(.title3.weight(.semibold))
                Text("Şunlar sistemden silinir: servis programı, oturum açılış kaydı, ayarlar, tampon, günlükler ve macOS'taki ekran kaydı / mikrofon izinleri.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: $deleteRecordings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Geçmiş kayıtları da sil")
                        Text("“\((r.recordingsDir.path as NSString).abbreviatingWithTildeInPath)” klasörü Çöp Kutusu'na taşınır (\(String(r.recordings.count)) kayıt).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Vazgeç") { showRemove = false }.keyboardShortcut(.cancelAction)
                    Button("Kaldır", role: .destructive) {
                        showRemove = false
                        let del = deleteRecordings
                        Task { await r.uninstall(deleteRecordings: del) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 480)
        }
    }
}
