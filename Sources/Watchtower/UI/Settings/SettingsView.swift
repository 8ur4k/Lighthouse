import SwiftUI
import AppKit
import WatchtowerKit

struct SettingsView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Genel", systemImage: "gearshape") }
            HelperSettings().tabItem { Label("Yardımcı Servis", systemImage: "lock.shield") }
            AISettings().tabItem { Label("Yapay Zeka ve MCP", systemImage: "sparkles") }
            UpdateSettings().tabItem { Label("Güncellemeler", systemImage: "arrow.down.circle") }
            DataSettings().tabItem { Label("Veriler", systemImage: "externaldrive") }
        }
        .frame(width: 640, height: 500)
    }
}

struct GeneralSettings: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var prefs = app.prefs
        Form {
            Section("Başlangıç") {
                Toggle("Oturum açınca Watchtower'ı başlat", isOn: $prefs.launchAtLogin)
                Toggle("Menü çubuğunda göster", isOn: $prefs.showMenuBar)
                Toggle("Açılış animasyonunu göster (gözlem kulesi)", isOn: $prefs.launchAnimation)
                Text("Menü çubuğu açıkken pencereyi kapatsanız da Watchtower izlemeye devam eder.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Bildirimler") {
                Toggle("Akıllı bulguları bildir (ör. disk doluyor, VPN sızıntısı)", isOn: $prefs.notifyInsights)
                Toggle("Yeni bir uygulama internete bağlanınca bildir", isOn: $prefs.notifyNewApps)
                Button("Bildirim Ayarlarını Aç") { PermissionCenter.openSettings("notifications") }
            }
            Section("İzinler") {
                Button("İzinler ve Kurulum Sihirbazını Aç") { app.showOnboarding = true; NSApp.activate() }
            }
        }
        .formStyle(.grouped)
    }
}

struct HelperSettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    var body: some View {
        let h = app.helper
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: h.isConnected ? "checkmark.shield.fill" : "shield.slash").font(.title).foregroundStyle(h.isConnected ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.status.title).font(.headline)
                        Text("Yardımcı servis, yönetici yetkisi gerektiren işleri yapan küçük bir sistem bileşenidir.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Neleri mümkün kılar?") {
                Label("Uygulama bazında internet engelleme ve hız sınırı (macOS güvenlik duvarı)", systemImage: "network.badge.shield.half.filled")
                Label("VPN arkasında bile hangi uygulamanın hangi siteye bağlandığı (DNS ve paket izleme)", systemImage: "eye")
                Label("Sistem süreçlerinin işlemci/bellek ölçümü ve yönetimi", systemImage: "cpu")
                Label("Canlı dosya etkinliği ve sistem başlangıç servislerini devre dışı bırakma", systemImage: "doc.text.magnifyingglass")
            }
            .font(.callout)
            Section {
                HStack {
                    if h.isInstalled {
                        Button("Yeniden Kur / Güncelle") { Task { _ = await h.install() } }
                        Button("Kaldır…", role: .destructive) { confirmRemove = true }
                    } else {
                        Button("Yardımcı Servisi Kur") { Task { _ = await h.install() } }.buttonStyle(.borderedProminent)
                    }
                    Spacer()
                    if h.status == .installing { ProgressView().controlSize(.small) }
                }
                if h.helperImprovementAvailable {
                    Label("İsteğe bağlı bir iyileştirme var (yardımcı servis \(String(h.helperBuild ?? 1)) → \(String(WT.helperBuild))). Gerekmedikçe sormuyoruz: bir sonraki zorunlu güncellemeyle kendiliğinden gelir.",
                          systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                }
                if let err = h.installError {
                    Label("Son kurulum tamamlanamadı: \(err)", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Text("Yardımcı servis kök yetkisiyle çalıştığı için onu değiştirmek her zaman yönetici parolası ister. Bu, Mac'teki başka bir programın Watchtower üzerinden sessizce yönetici yetkisi almasını engeller; parolanız Watchtower'a iletilmez. Yalnızca yardımcı servisin kendisi değiştiğinde sorulur, uygulama güncellemelerinin çoğu sormaz.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Yardımcı servis kaldırılsın mı?", isPresented: $confirmRemove) {
            Button("Kaldır", role: .destructive) { Task { _ = await h.uninstall() } }
        } message: { Text("Tüm internet kuralları ve alan adı engelleri devre dışı kalır.") }
    }
}

struct AISettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmClaude = false
    @ViewState private var claudeResult: String?
    var body: some View {
        @Bindable var prefs = app.prefs
        let bridge = Bundle.main.bundlePath + "/Contents/Helpers/watchtower-mcp"
        Form {
            Section("DeepSeek") {
                HStack(spacing: 10) {
                    Image(systemName: app.ai.isAvailable ? "checkmark.circle.fill" : "key.slash").foregroundStyle(app.ai.isAvailable ? .green : .secondary).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.ai.isAvailable ? "API anahtarı bulundu — yapay zeka özellikleri açık" : "API anahtarı yok — yapay zeka özellikleri gizli").font(.callout.weight(.semibold))
                        Text("Anahtarınızı şu dosyaya yapıştırın; Watchtower birkaç saniye içinde fark eder:").font(.caption).foregroundStyle(.secondary)
                        Text(AIPrivacy.path(WT.deepSeekKeyFile.path)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Dosyayı Aç") { app.ai.ensureKeyFile(); NSWorkspace.shared.open(WT.deepSeekKeyFile) }
                    Button("Finder'da Göster") { app.ai.ensureKeyFile(); NSWorkspace.shared.activateFileViewerSelecting([WT.deepSeekKeyFile]) }
                }
                Toggle("Dosya boyutlarını ve tarihlerini de gönder (daha isabetli puanlama)", isOn: $prefs.aiSendSizes)
                Text("Gönderilenler: dosya/klasör adları (ana klasör \"~\" olarak), boyutlar, tarihler ve ölçümler. Dosya içerikleri hiçbir zaman gönderilmez.").font(.caption).foregroundStyle(.secondary)
            }
            Section("MCP (Claude ve diğer yapay zeka asistanları)") {
                Toggle("MCP bağlantısına izin ver", isOn: Binding(get: { prefs.mcpEnabled }, set: { on in prefs.mcpEnabled = on; if on { app.startAgentServer() } else { app.stopAgentServer() } }))
                HStack {
                    Circle().fill(app.agentServer != nil ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(app.agentServer != nil ? "Hazır · \(app.agentServer?.clientCount ?? 0) bağlı asistan" : "Kapalı").font(.callout)
                }
                Text("Bağlanan asistan Watchtower'ın verilerini okuyabilir; ama bir şey kapatmak, engellemek veya silmek isterse Watchtower ekranında onay kartı çıkar — siz onaylamadan hiçbir işlem yapılmaz.")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Claude Code için komut:").font(.caption.weight(.semibold))
                    CopyField(text: "claude mcp add --scope user watchtower -- \"\(bridge)\"")
                    Text("Claude masaüstü uygulaması için:").font(.caption.weight(.semibold))
                    HStack {
                        Button("Claude Masaüstüne Ekle…") { confirmClaude = true }
                        if let r = claudeResult { Text(r).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Watchtower, Claude masaüstü uygulamasının MCP ayarlarına eklensin mi?", isPresented: $confirmClaude) {
            Button("Ekle") { claudeResult = ClaudeDesktopConfig.add(bridgePath: bridge) }
        } message: { Text("~/Library/Application Support/Claude/claude_desktop_config.json dosyasına \"watchtower\" girdisi eklenir (önce yedeği alınır). Etkinleşmesi için Claude'u yeniden başlatın.") }
    }
}

enum ClaudeDesktopConfig {
    static func add(bridgePath: String) -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude")
        let file = dir.appendingPathComponent("claude_desktop_config.json")
        var root: [String: Any] = [:]
        if let d = try? Data(contentsOf: file) {
            guard let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return "Mevcut ayar dosyası okunamadı; değiştirilmedi." }
            root = obj
            try? d.write(to: dir.appendingPathComponent("claude_desktop_config.backup-\(Int(Date().timeIntervalSince1970)).json"))
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers["watchtower"] = ["command": bridgePath, "args": [String]()]
        root["mcpServers"] = servers
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
            return "Eklendi. Claude'u yeniden başlatın."
        } catch {
            return "Yazılamadı: \(error.localizedDescription)"
        }
    }
}

struct CopyField: View {
    var text: String
    @ViewState private var copied = false
    var body: some View {
        HStack {
            Text(text).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
            Spacer()
            Button(copied ? "Kopyalandı" : "Kopyala") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))
    }
}

struct UpdateSettings: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var prefs = app.prefs
        let u = app.updater
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Watchtower \(UpdateManager.currentVersion) (\(UpdateManager.currentBuild))").font(.headline)
                        Text(stateText(u.state)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if u.available != nil {
                        Button("Güncelle ve Yeniden Başlat") { u.install() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Şimdi Denetle") { u.check() }
                    }
                }
                Toggle("Güncellemeleri otomatik denetle", isOn: $prefs.autoCheckUpdates)
            }
            if !u.history.isEmpty {
                Section("Sürüm notları") {
                    ForEach(u.history.prefix(12)) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(r.version) (\(String(r.build)))\(r.date.map { " · \(SettingsDates.pretty($0))" } ?? "")").font(.callout.weight(.semibold))
                            ForEach(r.notes, id: \.self) { n in Text("• " + n).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    func stateText(_ s: UpdateManager.State) -> String {
        switch s {
        case .idle: return app.updater.lastCheck.map { "Son denetim \(TR.ago($0))" } ?? "Henüz denetlenmedi"
        case .checking: return "Denetleniyor…"
        case .upToDate: return "Güncel"
        case .available: return "Yeni sürüm hazır: \(app.updater.available?.version ?? "")"
        case .downloading(let p): return "İndiriliyor %\(Int(p * 100))"
        case .verifying: return "Doğrulanıyor…"
        case .installing: return "Kuruluyor…"
        case .failed(let e): return "Hata: \(e)"
        }
    }
}

struct DataSettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var newExclude = ""
    var body: some View {
        @Bindable var prefs = app.prefs
        Form {
            Section("Veri klasörü") {
                Text("Kurallar, etkinlik geçmişi, ağ kullanım veritabanı ve DeepSeek anahtar dosyası burada tutulur. Bu veriler Mac'inizde kalır; yalnızca yapay zekaya bir şey sorduğunuzda adlar, boyutlar ve tarihler gönderilir, dosya içerikleri asla.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(AIPrivacy.path(WT.userDataDir.path)).font(.caption.monospaced())
                    Spacer()
                    Button("Finder'da Göster") { NSWorkspace.shared.open(WT.userDataDir) }
                }
            }
            Section("Depolama taramasında hariç tutulanlar") {
                ForEach(prefs.excludedScanPaths, id: \.self) { p in
                    HStack {
                        Text(AIPrivacy.path(p)).font(.callout.monospaced())
                        Spacer()
                        Button { prefs.excludedScanPaths.removeAll { $0 == p }; app.storage.excluded = Set(prefs.excludedScanPaths) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Klasör yolu", text: $newExclude).textFieldStyle(.roundedBorder)
                    Button("Seç…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        if p.runModal() == .OK, let u = p.url { newExclude = u.path }
                    }
                    Button("Ekle") {
                        let v = (newExclude as NSString).expandingTildeInPath
                        guard !v.isEmpty, !prefs.excludedScanPaths.contains(v) else { return }
                        prefs.excludedScanPaths.append(v); app.storage.excluded = Set(prefs.excludedScanPaths); newExclude = ""
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

enum SettingsDates {
    /// "2026-12-10" from the update feed → "10 Ara 2026".
    static func pretty(_ iso: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: String(iso.prefix(10))) else { return iso }
        return TR.day(d)
    }
}
