import SwiftUI
import WatchtowerKit

struct DevicesView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let d = app.devices
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Devices"), subtitle: String(localized: "Bluetooth, USB, audio, camera and displays — what's connected, who uses what"), symbol: "headphones", tint: .teal) {
                HStack(spacing: 8) {
                    if d.cameraInUse { Pill(text: String(localized: "Camera on"), color: .green, symbol: "video.fill") }
                    if !d.micClients.isEmpty { Pill(text: String(localized: "Microphone: \(d.micClients.map(\.name).prefix(2).joined(separator: ", "))"), color: .orange, symbol: "mic.fill") }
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
                            Text(d.controller.poweredOn ? String(localized: "Bluetooth on") : String(localized: "Bluetooth off")).font(.callout.weight(.semibold))
                            Text([d.controller.chipset, d.controller.transport, d.controller.firmware.isEmpty ? nil : String(localized: "firmware \(d.controller.firmware)")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if d.controller.discoverable { Pill(text: String(localized: "Discoverable"), color: .orange, symbol: "eye").help("While Bluetooth settings are open, your Mac is visible to nearby devices.") }
                        Text("\(connected.count) connected · \(paired.count) paired").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if connected.isEmpty && paired.isEmpty {
                    EmptyStateView(symbol: "headphones", title: String(localized: "No paired Bluetooth devices"), message: String(localized: "When you connect headphones, a mouse or a keyboard, they appear here with battery levels and connection quality."))
                }
                if !connected.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
                        ForEach(connected) { b in BTCard(device: b, forget: { forgetting = b }) }
                    }
                }
                if !paired.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "Paired but not connected"), symbol: "link", tint: .secondary)
                            ForEach(paired) { b in
                                HStack(spacing: 10) {
                                    Image(systemName: b.symbol).frame(width: 22).foregroundStyle(.secondary)
                                    Text(b.name)
                                    if let v = b.vendorName { Text(v).font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    Button("Connect") { if let e = app.devices.connect(b) { app.flash(e, ok: false) } }.controlSize(.small)
                                    Button("Forget…") { forgetting = b }.controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "")?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } })) {
            Button("Forget Device", role: .destructive) {
                if let b = forgetting { if let e = app.devices.forget(b) { app.flash(e, ok: false) } else { app.flash("\(b.name) unutuldu") } }
                forgetting = nil
            }
        } message: { Text("You'll have to pair the device again to use it.") }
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
                    if let r = b.rssi { SignalBars(rssi: r + 10).frame(width: 26, height: 22).help("Signal: \(r) dBm") }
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
                    if let f = b.firmware { Text("Firmware \(f)").font(.caption2).foregroundStyle(.tertiary) }
                    Spacer()
                    Button("Disconnect") { if let e = app.devices.disconnect(b) { app.flash(e, ok: false) } }.controlSize(.small)
                    Button("Forget…") { forget() }.controlSize(.small)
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
            Text("\(percent)%").font(.caption.monospacedDigit().weight(.semibold))
        }
    }
}

enum BTServiceNames {
    static func name(_ s: String) -> String {
        switch s.uppercased() {
        case "HFP": return String(localized: "Phone calls (HFP)")
        case "A2DP": return String(localized: "High-quality audio (A2DP)")
        case "AVRCP": return String(localized: "Media control")
        case "HID": return String(localized: "Input device (HID)")
        case "ACL": return String(localized: "Data connection")
        case "GATT", "LEA", "LE": return "Bluetooth LE"
        case "AACP": return String(localized: "Apple accessory protocol")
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
                            CardHeader(title: String(localized: "Bluetooth radar"), symbol: "dot.radiowaves.left.and.right", tint: .teal, subtitle: String(localized: "Distance is estimated from signal strength; there is no direction"))
                            Toggle("", isOn: Binding(get: { d.radarOn }, set: { d.setRadar($0) })).toggleStyle(.switch).labelsHidden()
                        }
                        RadarPlot(devices: list, active: d.radarOn).frame(width: 340, height: 340)
                        if !d.bluetoothAuthorized && d.radarOn {
                            Label("Give Watchtower Bluetooth permission (System Settings › Privacy › Bluetooth).", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                if !trackers.isEmpty {
                    Card(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("A tracker has been near you for a long time").font(.callout.weight(.semibold))
                                Text("\(trackers.count) AirTag-like devices have been detected for more than 10 minutes. Your sleeping Mac or AirPods can send this signal too; if it isn't yours and keeps showing up as you move, use \"Scan for unknown items\" in the Find My app on your iPhone.")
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
                    CardHeader(title: String(localized: "Detected devices"), symbol: "list.bullet", tint: .teal, subtitle: String(localized: "\(list.count) devices"))
                    if list.isEmpty {
                        Text(d.radarOn ? String(localized: "Scanning… Nearby devices appear in a few seconds.") : String(localized: "Turn on the radar to see Bluetooth devices around you (phones, headphones, watches, trackers)."))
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
    var title: String { name ?? appleType ?? company ?? String(localized: "Unknown device") }
    /// Maker, kind and connectability, without repeating what the title already says.
    var details: String {
        let t = title
        let parts = [company, appleType].compactMap { $0 }.filter { $0 != t }
        return (parts + [connectable ? String(localized: "connectable") : String(localized: "only broadcasting")]).joined(separator: " · ")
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
                        CardHeader(title: String(localized: "USB devices"), symbol: "cable.connector", tint: .teal, subtitle: String(localized: "Connection tree, speed and power drawn"))
                        let items = d.usb.filter { !$0.isBus }
                        if items.isEmpty { Text("No USB devices connected.").foregroundStyle(.secondary) }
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
                        CardHeader(title: String(localized: "External disks"), symbol: "externaldrive", tint: .purple)
                        if external.isEmpty { Text("No external disks connected.").foregroundStyle(.secondary) }
                        ForEach(external) { v in
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.fill").foregroundStyle(.purple)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(v.name).font(.callout)
                                    Text("\(v.format) · \(Fmt.bytes(v.available)) free / \(Fmt.bytes(v.total))").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Eject") { if let e = app.devices.eject(v) { app.flash(e, ok: false) } else { app.flash(String(localized: "\(v.name) ejected")); app.storage.refreshVolumes() } }.controlSize(.small)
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
                            CardHeader(title: String(localized: "Camera"), symbol: "video.fill", tint: d.cameraInUse ? .green : .secondary)
                            if d.cameras.isEmpty { Text("No camera found.").foregroundStyle(.secondary) }
                            ForEach(d.cameras, id: \.name) { c in
                                HStack {
                                    Circle().fill(c.inUse ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                    Text(c.name)
                                    Spacer()
                                    Text(c.inUse ? String(localized: "In use") : String(localized: "Off")).foregroundStyle(c.inUse ? .green : .secondary)
                                }.font(.callout)
                            }
                            if d.cameraInUse {
                                Text("macOS doesn't say directly which app uses the camera; open apps with camera permission right now: \(cameraCandidates().joined(separator: ", ")).")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "Using the microphone"), symbol: "mic.fill", tint: d.micClients.isEmpty ? .secondary : .orange)
                            if d.micClients.isEmpty { Text("No app is listening to the microphone right now.").font(.callout).foregroundStyle(.secondary) }
                            ForEach(d.micClients) { c in
                                HStack(spacing: 8) {
                                    // The client is often a helper (Discord Helper): show the app that owns it.
                                    AppIconView(path: IdentityCache.shared.identity(pid: c.pid).groupPath
                                                ?? c.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }, size: 18)
                                    Text(c.name)
                                    Spacer()
                                    Pill(text: String(localized: "listening"), color: .orange, symbol: "waveform")
                                }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Audio devices"), symbol: "hifispeaker.2.fill", tint: .teal)
                        ForEach(d.audioDevices) { a in
                            HStack(spacing: 10) {
                                Image(systemName: a.hasInput && !a.hasOutput ? "mic" : "speaker.wave.2").frame(width: 22).foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(a.name).font(.callout)
                                        if a.isDefaultOutput { Pill(text: String(localized: "Default output"), color: .blue) }
                                        if a.isDefaultInput { Pill(text: String(localized: "Default input"), color: .orange) }
                                    }
                                    Text("\(a.manufacturer) · \(a.transport) · \(Int(a.sampleRate / 1000)) kHz").font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if a.inUse { Pill(text: String(localized: "In use"), color: .green, symbol: "waveform") }
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Apps playing audio"), symbol: "speaker.wave.3.fill", tint: .blue)
                        let out = d.audioClients.filter(\.output)
                        if out.isEmpty { Text("No app is playing audio right now.").font(.callout).foregroundStyle(.secondary) }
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
        if WT.isDemo { return ["FaceTime"] }
        let tcc = app.security.tcc.filter { $0.service.lowercased().contains("camera") && $0.allowed }.map(\.client)
        let running = NSWorkspace.shared.runningApplications
        let names = running.filter { r in tcc.contains { $0 == r.bundleIdentifier || $0 == r.executableURL?.path } }.compactMap(\.localizedName)
        return names.isEmpty ? [String(localized: "unknown")] : names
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
                                        if s.main { Pill(text: String(localized: "Main display"), color: .blue) }
                                        if s.hdr { Pill(text: "HDR", color: .orange) }
                                        if s.builtin { Pill(text: String(localized: "Built-in"), color: .secondary) }
                                    }
                                }
                            }
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                                GridRow { Text("Resolution").foregroundStyle(.secondary); Text("\(String(s.width)) × \(String(s.height)) pixels") }
                                GridRow { Text("Looks like").foregroundStyle(.secondary); Text("\(String(s.pointsWidth)) × \(String(s.pointsHeight))") }
                                GridRow { Text("Refresh rate").foregroundStyle(.secondary); Text(s.refresh > 0 ? "\(String(s.refresh)) Hz" : String(localized: "Variable (ProMotion)")) }
                            }
                            .font(.callout)
                            if s.refresh > 0 && s.maxRefresh > s.refresh + 1 {
                                Label("This display can go up to \(String(s.maxRefresh)) Hz at this resolution. For smoother motion, choose it in System Settings › Displays › Refresh rate.",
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
