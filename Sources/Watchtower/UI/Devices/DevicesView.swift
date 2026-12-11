import SwiftUI

struct DevicesView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let d = app.devices
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Cihazlar", subtitle: "Bluetooth, USB, ses, kamera ve ekranlar — neler bağlı, kim ne kullanıyor", symbol: "headphones", tint: .teal) {
                HStack(spacing: 8) {
                    if d.cameraInUse { Pill(text: "Kamera açık", color: .green, symbol: "video.fill") }
                    if !d.micClients.isEmpty { Pill(text: "Mikrofon: \(d.micClients.map(\.name).prefix(2).joined(separator: ", "))", color: .orange, symbol: "mic.fill") }
                }
            }
            TabStrip(items: DevicesTab.allCases, selection: $app.devicesTab, title: \.title,
                     badge: { $0 == .radar ? d.nearby.filter(\.isFollowing).count : nil })
            Group {
                switch app.devicesTab {
                case .bluetooth: BluetoothTab()
                case .radar: RadarTab()
                case .usb: USBTab()
                case .audio: AudioTab()
                case .displays: DisplaysTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }
}

// MARK: - Bluetooth

struct BluetoothTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var forgetting: BTDevice?
    var body: some View {
        let d = app.devices
        let connected = d.bluetooth.filter(\.connected)
        let paired = d.bluetooth.filter { !$0.connected }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card(padding: 12) {
                    HStack(spacing: 14) {
                        Image(systemName: "dot.radiowaves.left.and.right").font(.title2).foregroundStyle(d.controller.poweredOn ? Color.blue : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.controller.poweredOn ? "Bluetooth açık" : "Bluetooth kapalı").font(.callout.weight(.semibold))
                            Text([d.controller.chipset, d.controller.transport, d.controller.firmware.isEmpty ? nil : "yazılım \(d.controller.firmware)"].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if d.controller.discoverable { Pill(text: "Görünür", color: .orange, symbol: "eye").help("Bluetooth ayarları açıkken Mac'iniz çevredeki cihazlara görünür.") }
                        Text("\(connected.count) bağlı · \(paired.count) eşleşmiş").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if connected.isEmpty && paired.isEmpty {
                    EmptyStateView(symbol: "headphones", title: "Eşleşmiş Bluetooth cihazı yok", message: "Kulaklık, fare veya klavye bağladığınızda burada pil seviyeleri ve bağlantı kalitesiyle görünür.")
                }
                if !connected.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(connected) { b in BTCard(device: b, forget: { forgetting = b }) }
                    }
                }
                if !paired.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Eşleşmiş ama bağlı değil", symbol: "link", tint: .secondary)
                            ForEach(paired) { b in
                                HStack(spacing: 10) {
                                    Image(systemName: b.symbol).frame(width: 22).foregroundStyle(.secondary)
                                    Text(b.name)
                                    if let v = b.vendorName { Text(v).font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    Button("Bağlan") { if let e = app.devices.connect(b) { app.flash(e, ok: false) } }.controlSize(.small)
                                    Button("Unut…") { forgetting = b }.controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("\(forgetting?.name ?? "") unutulsun mu?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Cihazı Unut", role: .destructive) {
                if let b = forgetting { if let e = app.devices.forget(b) { app.flash(e, ok: false) } else { app.flash("\(b.name) unutuldu") } }
                forgetting = nil
            }
        } message: { Text("Yeniden kullanmak için cihazı tekrar eşleştirmeniz gerekir.") }
    }
}

struct BTCard: View {
    private var app: AppModel { AppModel.shared }
    var device: BTDevice
    var forget: () -> Void
    var body: some View {
        let b = device
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(Color.blue.opacity(0.18)).frame(width: 42, height: 42)
                        Image(systemName: b.symbol).font(.title3).foregroundStyle(.blue)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b.name).font(.callout.weight(.semibold)).lineLimit(1)
                        Text([b.vendorName, b.minorType].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let r = b.rssi { SignalBars(rssi: r + 10).frame(width: 26, height: 22).help("Sinyal: \(r) dBm") }
                }
                if !b.batteries.isEmpty {
                    HStack(spacing: 14) {
                        ForEach(b.batteries, id: \.label) { bat in
                            VStack(spacing: 4) {
                                BatteryGlyph(percent: bat.percent)
                                Text(bat.label).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !b.services.isEmpty {
                    Text(b.services.map(BTServiceNames.name).joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack {
                    if let f = b.firmware { Text("Yazılım \(f)").font(.caption2).foregroundStyle(.tertiary) }
                    Spacer()
                    Button("Bağlantıyı Kes") { if let e = app.devices.disconnect(b) { app.flash(e, ok: false) } }.controlSize(.small)
                    Button("Unut…") { forget() }.controlSize(.small)
                }
            }
        }
    }
}

struct BatteryGlyph: View {
    var percent: Int
    var body: some View {
        let c: Color = percent <= 15 ? .red : (percent <= 30 ? .orange : .green)
        HStack(spacing: 5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.6), lineWidth: 1).frame(width: 30, height: 14)
                RoundedRectangle(cornerRadius: 2).fill(c).frame(width: max(2, 26 * CGFloat(percent) / 100), height: 10).padding(.leading, 2)
            }
            Text("%\(percent)").font(.caption.monospacedDigit().weight(.semibold))
        }
    }
}

enum BTServiceNames {
    static func name(_ s: String) -> String {
        switch s.uppercased() {
        case "HFP": return "Telefon görüşmesi (HFP)"
        case "A2DP": return "Yüksek kaliteli ses (A2DP)"
        case "AVRCP": return "Medya kontrolü"
        case "HID": return "Giriş aygıtı (HID)"
        case "ACL": return "Veri bağlantısı"
        case "GATT", "LEA", "LE": return "Bluetooth LE"
        case "AACP": return "Apple aksesuar protokolü"
        default: return s
        }
    }
}

// MARK: - Radar

struct RadarTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let d = app.devices
        let list = d.nearby.sorted { $0.distance < $1.distance }
        let trackers = list.filter(\.isFollowing)
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 12) {
                Card(padding: 12) {
                    VStack(spacing: 10) {
                        HStack {
                            CardHeader(title: "Bluetooth radarı", symbol: "dot.radiowaves.left.and.right", tint: .teal, subtitle: "Uzaklık sinyal gücünden tahmin edilir; yön bilgisi yoktur")
                            Toggle("", isOn: Binding(get: { d.radarOn }, set: { d.setRadar($0) })).toggleStyle(.switch).labelsHidden()
                        }
                        RadarPlot(devices: list, active: d.radarOn).frame(width: 340, height: 340)
                        if !d.bluetoothAuthorized && d.radarOn {
                            Label("Watchtower'a Bluetooth izni verin (Sistem Ayarları › Gizlilik › Bluetooth).", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                if !trackers.isEmpty {
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Uzun süredir yakınınızda bir takip cihazı var").font(.callout.weight(.semibold))
                                Text("\(trackers.count) AirTag benzeri cihaz 10 dakikadan uzun süredir algılanıyor. Uykudaki Mac'iniz ya da AirPods'unuz da bu sinyali yayabilir; size ait değilse ve konumunuz değişse de görünmeye devam ederse, iPhone'daki Bul uygulamasıyla \"Bilinmeyen öğeleri tara\" seçeneğini kullanın.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(width: 364)
                }
            }
            .frame(width: 364)
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    CardHeader(title: "Algılanan cihazlar", symbol: "list.bullet", tint: .teal, subtitle: "\(list.count) cihaz")
                    if list.isEmpty {
                        Text(d.radarOn ? "Taranıyor… Çevredeki cihazlar birkaç saniye içinde görünür." : "Radarı açarak çevrenizdeki Bluetooth cihazlarını (telefonlar, kulaklıklar, saatler, takip cihazları) görün.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(list) { n in
                                HStack(spacing: 10) {
                                    Circle().fill(n.isTrackerLike ? (n.isFollowing ? Color.red : Color.orange) : (n.company == "Apple" ? Color.teal : Color.secondary)).frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(n.title).font(.callout).lineLimit(1)
                                        Text(n.details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(n.distanceText).font(.callout.monospacedDigit())
                                        Text("\(n.rssi) dBm · \(Fmt.duration(n.lastSeen.timeIntervalSince(n.firstSeen)))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                }
            }
        }
    }
}

private extension NearbyDevice {
    var title: String { name ?? appleType ?? company ?? "Bilinmeyen cihaz" }
    /// Maker, kind and connectability, without repeating what the title already says.
    var details: String {
        let t = title
        let parts = [company, appleType].compactMap { $0 }.filter { $0 != t }
        return (parts + [connectable ? "bağlanılabilir" : "yalnızca sinyal yayıyor"]).joined(separator: " · ")
    }
    var distanceText: String { distance < 1 ? "< 1 m" : (distance >= 80 ? "> 80 m" : String(format: "~%.0f m", distance)) }
}

struct RadarPlot: View {
    var devices: [NearbyDevice]
    var active: Bool
    var body: some View {
        ZStack {
            if active { RadarSweep(tint: .teal, rings: 4) } else {
                Circle().stroke(Color.teal.opacity(0.15), lineWidth: 1)
            }
            GeometryReader { geo in
                let r = min(geo.size.width, geo.size.height) / 2
                let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                ForEach(devices.prefix(80)) { n in
                    let frac = min(1, log10(max(1, n.distance) + 1) / log10(31))
                    let ang = Double(abs(n.id.hashValue % 3600)) / 3600 * 2 * .pi
                    let p = CGPoint(x: c.x + cos(ang) * r * frac, y: c.y + sin(ang) * r * frac)
                    Circle()
                        .fill(n.isTrackerLike ? (n.isFollowing ? Color.red : Color.orange) : (n.company == "Apple" ? Color.teal : Color.white.opacity(0.7)))
                        .frame(width: n.isFollowing ? 11 : 7, height: n.isFollowing ? 11 : 7)
                        .shadow(color: n.isFollowing ? .red : (n.isTrackerLike ? .orange : .teal), radius: 4)
                        .position(p)
                        .help(n.title + " · " + n.distanceText)
                }
                Image(systemName: "laptopcomputer").foregroundStyle(.white).position(c)
            }
            VStack {
                Spacer()
                HStack(spacing: 30) { Text("1 m"); Text("5 m"); Text("15 m"); Text("30 m") }.font(.system(size: 8)).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: - USB

struct USBTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let d = app.devices
        let external = app.storage.volumes.filter { !$0.isInternal || $0.isRemovable }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "USB aygıtları", symbol: "cable.connector", tint: .teal, subtitle: "Bağlantı ağacı, hız ve çektiği güç")
                        let items = d.usb.filter { !$0.isBus }
                        if items.isEmpty { Text("Bağlı USB aygıtı yok.").foregroundStyle(.secondary) }
                        ForEach(items) { u in
                            HStack(spacing: 10) {
                                Image(systemName: u.symbol).frame(width: 22).foregroundStyle(u.isHub ? Color.secondary : Color.teal)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(u.name).font(.callout)
                                    Text([u.vendor, u.vendorID.map { "VID \($0)" }, u.productID.map { "PID \($0)" }].compactMap { $0 }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let s = u.speed { Pill(text: s, color: .secondary) }
                                if let p = u.power { Text(p).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                            }
                            .padding(.leading, CGFloat(max(0, u.depth - 1)) * 22)
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Harici diskler", symbol: "externaldrive", tint: .purple)
                        if external.isEmpty { Text("Bağlı harici disk yok.").foregroundStyle(.secondary) }
                        ForEach(external) { v in
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.fill").foregroundStyle(.purple)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(v.name).font(.callout)
                                    Text("\(v.format) · \(Fmt.bytes(v.available)) boş / \(Fmt.bytes(v.total))").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Çıkar") { if let e = app.devices.eject(v) { app.flash(e, ok: false) } else { app.flash("\(v.name) çıkarıldı"); app.storage.refreshVolumes() } }.controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Audio / mic / camera

struct AudioTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let d = app.devices
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Kamera", symbol: "video.fill", tint: d.cameraInUse ? .green : .secondary)
                            if d.cameras.isEmpty { Text("Kamera bulunamadı.").foregroundStyle(.secondary) }
                            ForEach(d.cameras, id: \.name) { c in
                                HStack {
                                    Circle().fill(c.inUse ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                    Text(c.name)
                                    Spacer()
                                    Text(c.inUse ? "Kullanımda" : "Kapalı").foregroundStyle(c.inUse ? .green : .secondary)
                                }.font(.callout)
                            }
                            if d.cameraInUse {
                                Text("macOS hangi uygulamanın kamerayı kullandığını doğrudan söylemez; şu an kamera izni olan ve açık uygulamalar: \(cameraCandidates().joined(separator: ", ")).")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: "Mikrofonu kullananlar", symbol: "mic.fill", tint: d.micClients.isEmpty ? .secondary : .orange)
                            if d.micClients.isEmpty { Text("Şu an hiçbir uygulama mikrofonu dinlemiyor.").font(.callout).foregroundStyle(.secondary) }
                            ForEach(d.micClients) { c in
                                HStack(spacing: 8) {
                                    // The client is often a helper (Discord Helper): show the app that owns it.
                                    AppIconView(path: IdentityCache.shared.identity(pid: c.pid).groupPath
                                                ?? c.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }, size: 18)
                                    Text(c.name)
                                    Spacer()
                                    Pill(text: "dinliyor", color: .orange, symbol: "waveform")
                                }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Ses aygıtları", symbol: "hifispeaker.2.fill", tint: .teal)
                        ForEach(d.audioDevices) { a in
                            HStack(spacing: 10) {
                                Image(systemName: a.hasInput && !a.hasOutput ? "mic" : "speaker.wave.2").frame(width: 22).foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(a.name).font(.callout)
                                        if a.isDefaultOutput { Pill(text: "Varsayılan çıkış", color: .blue) }
                                        if a.isDefaultInput { Pill(text: "Varsayılan giriş", color: .orange) }
                                    }
                                    Text("\(a.manufacturer) · \(a.transport) · \(Int(a.sampleRate / 1000)) kHz").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if a.inUse { Pill(text: "Kullanımda", color: .green, symbol: "waveform") }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Ses çalan uygulamalar", symbol: "speaker.wave.3.fill", tint: .blue)
                        let out = d.audioClients.filter(\.output)
                        if out.isEmpty { Text("Şu an ses çalan uygulama yok.").font(.callout).foregroundStyle(.secondary) }
                        ForEach(out) { c in
                            HStack(spacing: 8) {
                                AppIconView(path: IdentityCache.shared.identity(pid: c.pid).groupPath, size: 18)
                                Text(c.name); Spacer(); Text("PID \(String(c.pid))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }.font(.callout)
                        }
                    }
                }
            }
        }
    }

    func cameraCandidates() -> [String] {
        let tcc = app.security.tcc.filter { $0.service.lowercased().contains("camera") && $0.allowed }.map(\.client)
        let running = NSWorkspace.shared.runningApplications
        let names = running.filter { r in tcc.contains { $0 == r.bundleIdentifier || $0 == r.executableURL?.path } }.compactMap(\.localizedName)
        return names.isEmpty ? ["bilinmiyor"] : names
    }
}

// MARK: - Displays

struct DisplaysTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(app.devices.displays) { s in
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Image(systemName: s.builtin ? "laptopcomputer" : "display").font(.title2).foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.name).font(.callout.weight(.semibold))
                                    HStack(spacing: 6) {
                                        if s.main { Pill(text: "Ana ekran", color: .blue) }
                                        if s.hdr { Pill(text: "HDR", color: .orange) }
                                        if s.builtin { Pill(text: "Dahili", color: .secondary) }
                                    }
                                }
                            }
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                                GridRow { Text("Çözünürlük").foregroundStyle(.secondary); Text("\(String(s.width)) × \(String(s.height)) piksel") }
                                GridRow { Text("Görünen boyut").foregroundStyle(.secondary); Text("\(String(s.pointsWidth)) × \(String(s.pointsHeight))") }
                                GridRow { Text("Yenileme hızı").foregroundStyle(.secondary); Text(s.refresh > 0 ? "\(String(s.refresh)) Hz" : "Değişken (ProMotion)") }
                            }
                            .font(.callout)
                            if s.refresh > 0 && s.maxRefresh > s.refresh + 1 {
                                Label("Bu ekran bu çözünürlükte \(String(s.maxRefresh)) Hz'e kadar çıkabiliyor. Daha akıcı görüntü için Sistem Ayarları › Ekranlar › Yenileme hızı'ndan seçebilirsiniz.",
                                      systemImage: "sparkles")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }
}
