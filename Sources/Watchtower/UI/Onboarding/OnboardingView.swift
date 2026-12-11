import SwiftUI
import AppKit
import CoreBluetooth

/// First-run guide: explains what Watchtower can do and walks through every permission it needs.
struct OnboardingView: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var page = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if page == 0 { welcome } else { permissions }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.4)
            HStack {
                if page == 1 { Button("Geri") { withAnimation(.snappy) { page = 0 } } }
                Spacer()
                if page == 0 {
                    Button("Devam") { withAnimation(.snappy) { page = 1 } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Sonra") { finish() }
                    Button("Başla") { finish() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 720, height: 620)
        .background(BackdropView())
        .onReceive(timer) { _ in app.permissions.refresh() }
    }

    func finish() {
        app.prefs.onboardingDone = true
        dismiss()
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            ZStack {
                RadarSweep().frame(width: 170, height: 170)
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92)
            }
            Text("Watchtower'a hoş geldiniz").font(.largeTitle.weight(.bold))
            Text("Mac'inizin gözlem kulesi. İnternetinizi, işlemcinizi, diskinizi, cihazlarınızı ve güvenliğinizi tek yerden izler; neyin neden olduğunu sade bir dille anlatır ve yönetmenizi sağlar.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
            HStack(spacing: 14) {
                FeatureTile(symbol: "network", color: .blue, title: "Ağ", text: "Hangi uygulama nereye ne kadar veri gönderiyor; VPN arkasında bile")
                FeatureTile(symbol: "gauge.with.dots.needle.67percent", color: .orange, title: "Performans", text: "Mac'i yoran her şey, nedeniyle birlikte")
                FeatureTile(symbol: "internaldrive.fill", color: .purple, title: "Depolama", text: "Halka harita, önizleme ve güvenli temizlik")
                FeatureTile(symbol: "shield.lefthalf.filled", color: .red, title: "Güvenlik", text: "Şüpheli başlangıç öğeleri, uzantılar, izinler")
            }
            .padding(.horizontal, 24)
        }
        .padding(.top, 30)
    }

    private var permissions: some View {
        let p = app.permissions
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Watchtower'a gereken izinler").font(.title2.weight(.bold))
                Text("Her izin bir özelliği açar. İstediğinizi şimdi, istediğinizi daha sonra verebilirsiniz. Watchtower verilerinizi hiçbir yere göndermez.")
                    .font(.callout).foregroundStyle(.secondary)
                PermissionRow(symbol: "externaldrive.fill.badge.checkmark", color: .purple, title: "Tam Disk Erişimi",
                              text: "Diskin tamamını haritalamak, gizlilik izinlerini ve güvenlik ayarlarını okumak için. Ayarlarda Watchtower'ı listeye ekleyip açın.",
                              granted: p.fullDiskAccess == .granted, action: "Ayarları Aç") { PermissionCenter.openSettings("fda") }
                PermissionRow(symbol: "lock.shield.fill", color: .green, title: "Yardımcı Servis (yönetici)",
                              text: "İnternet engelleme/hız sınırı, VPN arkası trafik analizi ve sistem süreçlerini yönetmek için. macOS sizden parolanızı ister.",
                              granted: app.helper.isConnected, action: app.helper.status == .installing ? "Kuruluyor…" : "Kur") { Task { _ = await app.helper.install() } }
                PermissionRow(symbol: "bell.badge.fill", color: .red, title: "Bildirimler",
                              text: "Disk dolunca, yeni bir uygulama internete bağlanınca veya şüpheli bir şey olunca haber vermek için.",
                              granted: p.notifications == .granted, action: "İzin Ver") { p.requestNotifications() }
                PermissionRow(symbol: "location.fill", color: .blue, title: "Konum (yalnız Wi‑Fi adı için)",
                              text: "macOS, bağlı olduğunuz Wi‑Fi ağının adını yalnız bu izinle paylaşır. Konumunuz kullanılmaz ve kaydedilmez.",
                              granted: p.location == .granted, action: "İzin Ver") { p.requestLocation() }
                PermissionRow(symbol: "dot.radiowaves.left.and.right", color: .teal, title: "Bluetooth",
                              text: "Yakındaki cihaz radarı ve takip cihazı (AirTag vb.) uyarısı için. Radarı ilk açtığınızda sorulur.",
                              granted: CBManager.authorization == .allowedAlways, action: "Radarı Aç") { app.devices.setRadar(true); app.devicesTab = .radar }
                if app.ai.isAvailable == false {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles").foregroundStyle(.pink)
                        Text("İsteğe bağlı: DeepSeek API anahtarınızı Ayarlar › Yapay Zeka bölümünde gösterilen dosyaya yapıştırırsanız yapay zeka özellikleri kendiliğinden açılır.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
        }
    }
}

struct FeatureTile: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color)
            Text(title).font(.headline)
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.cardStroke))
    }
}

struct PermissionRow: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    var granted: Bool
    var action: String
    var perform: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.gradient).frame(width: 36, height: 36)
                Image(systemName: symbol).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("Verildi", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout.weight(.semibold))
            } else {
                Button(action, action: perform)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(granted ? Color.green.opacity(0.35) : Color.cardStroke))
    }
}

// MARK: - Menu bar

struct MenuBarLabel: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let warn = app.insights.contains { $0.severity >= .warning }
        Image(systemName: warn ? "binoculars.circle.fill" : "binoculars.fill")
    }
}

struct MenuBarView: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let s = app.system.snapshot
        let n = app.network.snapshot
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                let h = app.health
                RingGauge(value: h.ready ? Double(h.overall) / 100 : 0, tint: h.ready ? HealthScore.color(h.overall) : .teal, lineWidth: 5,
                          label: h.ready ? String(h.overall) : "…").frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Watchtower").font(.headline)
                    Text(h.ready ? h.summary : "İlk ölçümler yapılıyor…").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if app.network.vpn.active { Pill(text: "VPN", color: .green, symbol: "lock.fill") }
            }
            HStack(spacing: 10) {
                MiniStat(title: "İndirme", value: Fmt.rate(n.appsInRate), color: .wtDown)
                MiniStat(title: "Yükleme", value: Fmt.rate(n.appsOutRate), color: .wtUp)
                MiniStat(title: "İşlemci", value: TR.percent(s.cpuTotal), color: .orange)
                MiniStat(title: "Bellek", value: Fmt.memory(s.memory.used), color: .green)
            }
            if let top = app.insights.first(where: { $0.severity >= .warning }) {
                HStack(alignment: .top, spacing: 8) {
                    SeverityIcon(severity: top.severity)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(top.title).font(.caption.weight(.semibold))
                        Text(top.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if app.dpi.isRunning && app.dpi.configLoaded {
                let dpi = app.dpi
                HStack(spacing: 8) {
                    Image(systemName: "globe.europe.africa.fill").foregroundStyle(dpi.isActive ? Color.mint : Color.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("DPI Bypass").font(.caption.weight(.semibold))
                        Text(dpi.isActive ? "Açık · \(dpi.config.scope == .all ? "tüm cihaz" : "seçili uygulamalar")"
                                          : (dpi.status.safeMode ? "Güvenli modda durdu" : "Kapalı"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { dpi.config.enabled && !dpi.status.safeMode }, set: { dpi.setEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("İnterneti en çok kullananlar").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                ForEach(app.network.apps.filter { !$0.isVPNCarrier && $0.totalRate > 0 }.sorted { $0.totalRate > $1.totalRate }.prefix(3)) { a in
                    HStack { AppIconView(path: a.path, size: 16); Text(a.name).font(.caption).lineLimit(1); Spacer(); Text(Fmt.rate(a.totalRate)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Text("İşlemciyi en çok kullananlar").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
                ForEach(app.processes.groups.sorted { $0.cpu > $1.cpu }.prefix(3)) { g in
                    HStack { AppIconView(path: g.path, size: 16); Text(g.name).font(.caption).lineLimit(1); Spacer(); Text(TR.percent(g.cpu)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
            }
            if let rel = app.updater.available {
                Button { app.updater.install() } label: { Label("Güncelle: \(rel.version) (\(String(rel.build)))", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent).tint(.green)
            }
            Divider()
            HStack {
                Button("Watchtower'ı Aç") { openWindow(id: "main"); NSApp.activate() }.buttonStyle(.borderedProminent)
                Spacer()
                Button("Çık") { app.quitNow() }
            }
        }
        .padding(14)
        .frame(width: 330)
    }
}

struct MiniStat: View {
    var title: String
    var value: String
    var color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
