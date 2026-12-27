import SwiftUI
import AppKit

// MARK: - Control Center look

/// A Control Center module: a rounded Liquid Glass tile.
struct CCModule<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

/// Control Center's slider: a thin rounded track with a white fill and no knob; it grows a little under the pointer.
/// With `boost` the track holds 0–300 %: 100 % sits at two thirds (a small tick), the part above it fills orange.
struct CCSlider: View {
    var value: Float
    var boost: Bool = false
    var dimmed: Bool = false
    var level: Float? = nil
    var height: CGFloat = 6
    var onChange: (Float) -> Void
    @ViewState private var hovering = false
    @ViewState private var dragging = false

    private static let unityPoint: CGFloat = 2.0 / 3.0

    private func fraction(_ v: Float) -> CGFloat {
        guard boost else { return CGFloat(max(0, min(1, v))) }
        if v <= 1 { return CGFloat(v) * Self.unityPoint }
        return Self.unityPoint + CGFloat(min(v, 3) - 1) / 2 * (1 - Self.unityPoint)
    }

    private func value(at f: CGFloat) -> Float {
        let f = max(0, min(1, f))
        guard boost else { return Float(f) }
        if f <= Self.unityPoint { return Float(f / Self.unityPoint) }
        return 1 + Float((f - Self.unityPoint) / (1 - Self.unityPoint)) * 2
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = (hovering || dragging) ? height + 3 : height
            let f = fraction(value)
            let unity = Self.unityPoint * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.16))
                if boost && f > Self.unityPoint {
                    Capsule().fill(Color.orange.gradient).frame(width: max(h, f * w))
                }
                Capsule().fill(Color.white.opacity(dimmed ? 0.35 : 0.95))
                    .frame(width: max(f > 0.001 ? h : 0, min(f, boost ? Self.unityPoint : 1) * w))
                // What the app plays right now, as a faint bar over the fill.
                if let level, level > 0.002, f > 0.001 {
                    Capsule().fill(Color.accentColor.opacity(0.45))
                        .frame(width: max(h, f * w * CGFloat(min(level, 1))))
                }
                if boost {
                    Capsule().fill(Color.black.opacity(0.35)).frame(width: 1.5, height: h + 4).offset(x: unity - 0.75)
                }
            }
            .frame(height: h)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        var v = value(at: g.location.x / max(w, 1))
                        // A soft stop at 100 % so it is easy to land on.
                        if boost && abs(v - 1) < 0.04 { v = 1 }
                        onChange(v)
                    }
                    .onEnded { _ in dragging = false }
            )
            .animation(.snappy(duration: 0.18), value: hovering || dragging)
        }
        .frame(height: height + 14)
        .onHover { hovering = $0 }
    }
}

/// The round button at the end of a Control Center slider row (AirPlay / output).
struct CCRoundButton: View {
    var symbol: String
    var active: Bool
    var size: CGFloat = 28
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(active ? Color.accentColor : Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

/// A device row inside an expanded module (icon in a circle, name, checkmark) — like Control Center's Sound list.
struct CCDeviceRow: View {
    var symbol: String
    var title: String
    var subtitle: String? = nil
    var selected: Bool
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(selected ? Color.accentColor : Color.white.opacity(0.12)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13)).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 4)
                if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Color.white.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A Wi‑Fi/Bluetooth style tile: icon in a circle, title and a subtitle.
struct CCTile: View {
    var symbol: String
    var title: String
    var subtitle: String
    var active: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(active ? Color.accentColor : Color.white.opacity(0.14)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
    }
}

func percentText(_ v: Float) -> String { String(localized: "\(Int((v * 100).rounded()))%") }

// MARK: - Menu bar panel

struct MixerMenuBarLabel: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        Image(systemName: "slider.vertical.3")
    }
}

/// The mixer as a Control Center panel (menu bar): system sound, output and microphone tiles, then one row per app.
struct MixerPanel: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.openWindow) private var openWindow
    @ViewState private var expanded: String?

    var body: some View {
        let m = app.mixer
        VStack(spacing: 10) {
            if expanded == "out" {
                deviceList(title: String(localized: "Sound Output"), devices: m.outputs, selected: m.defaultOutputUID, follow: nil) { m.setDefaultOutput($0) }
            } else if expanded == "in" {
                deviceList(title: String(localized: "Microphone"), devices: m.inputs, selected: m.defaultInputUID, follow: nil) { m.setDefaultInput($0) }
            } else if let key = expanded, let a = m.apps.first(where: { $0.key == key }) {
                let s = m.setting(key)
                deviceList(title: a.name, devices: m.outputs, selected: s.outputUID ?? "", follow: m.outputName(nil)) { uid in
                    m.setOutput(key, uid.isEmpty ? nil : uid)
                }
            } else {
                main
            }
            Button {
                app.section = .sound
                openWindow(id: "main")
                NSApp.activate()
            } label: {
                Text("Open in Lighthouse").font(.system(size: 12, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 316)
        .animation(.smooth(duration: 0.25), value: expanded)
        .onAppear { m.viewAppeared() }
        .onDisappear { m.viewDisappeared(); expanded = nil }
    }

    @ViewBuilder private var main: some View {
        let m = app.mixer
        let out = m.outputs.first { $0.uid == m.defaultOutputUID }
        let mic = m.inputs.first { $0.uid == m.defaultInputUID }
        HStack(spacing: 10) {
            CCTile(symbol: out?.symbol ?? "speaker.wave.2", title: String(localized: "Output"), subtitle: out?.name ?? "—", active: true) { expanded = "out" }
            CCTile(symbol: "mic.fill", title: String(localized: "Microphone"), subtitle: mic?.name ?? "—", active: mic != nil) { expanded = "in" }
        }
        CCModule {
            VStack(alignment: .leading, spacing: 6) {
                Text("Audio").font(.system(size: 13, weight: .semibold))
                SystemLevels(compact: true) { expanded = $0 }
            }
        }
        appsModule
    }

    @ViewBuilder private var appsModule: some View {
        let m = app.mixer
        CCModule {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Apps").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if !m.settings.isEmpty {
                        Button("Reset") { m.resetAll() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if m.permission == .denied {
                    PermissionNote(compact: true)
                }
                if m.paused { MixerPausedNote(compact: true) }
                if m.apps.isEmpty {
                    Text("No app is playing sound right now. An app shows up here when it plays sound.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(m.apps) { a in
                                PanelAppRow(appItem: a) { expanded = a.key }
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 360)
                    .fixedSize(horizontal: false, vertical: m.apps.count <= 6)
                }
            }
        }
    }

    private func deviceList(title: String, devices: [MixerDevice], selected: String, follow: String?, choose: @escaping (String) -> Void) -> some View {
        CCModule {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button { expanded = nil } label: {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                            .frame(width: 24, height: 24).background(Circle().fill(Color.white.opacity(0.12)))
                    }.buttonStyle(.plain)
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                .padding(.bottom, 2)
                if let follow {
                    CCDeviceRow(symbol: "arrow.triangle.branch", title: String(localized: "Same as system"), subtitle: follow, selected: selected.isEmpty) { choose("") }
                    Divider().opacity(0.4)
                }
                ForEach(devices) { d in
                    CCDeviceRow(symbol: d.symbol, title: d.name, selected: d.uid == selected) { choose(d.uid) }
                }
                if devices.isEmpty {
                    Text("Device not found").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The system output (0–300 %) and, below it, the system microphone (0–100 %, the level of the input itself): always the
/// devices macOS has chosen right now.
struct SystemLevels: View {
    private var app: AppModel { AppModel.shared }
    var compact = false
    /// Opens the device list ("out" / "in") in the menu bar panel.
    var openDevices: ((String) -> Void)?

    var body: some View {
        let m = app.mixer
        let out = m.outputs.first { $0.uid == m.defaultOutputUID }
        let mic = m.inputs.first { $0.uid == m.defaultInputUID }
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            row(title: String(localized: "System Sound"), device: out?.name, symbol: out?.symbol ?? "speaker.wave.2.fill", off: "speaker.slash.fill",
                value: m.outputLevel, muted: m.masterMuted, level: m.levels[AudioMixer.systemKey],
                button: "airplayaudio", devices: "out", mute: { m.setMasterMuted(!m.masterMuted) }, set: m.setOutputLevel)
            if let err = m.routeErrors[AudioMixer.systemKey] { note(err) }
            if mic != nil {
                row(title: String(localized: "System Microphone"), device: mic?.name, symbol: "mic.fill", off: "mic.slash.fill",
                    value: m.micSettable ? m.micVolume : nil, muted: m.micMuted, level: nil, boost: false,
                    button: mic?.symbol ?? "mic", devices: "in", mute: m.toggleMicMute, set: m.setMicVolume)
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: compact ? 10 : 12)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private func row(title: String, device: String?, symbol: String, off: String, value: Float?, muted: Bool, level: Float?, boost: Bool = true, button: String, devices: String,
                     mute: @escaping () -> Void, set: @escaping (Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: compact ? 11 : 12, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                if !compact, let device { Text(device).font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1) }
                Spacer(minLength: 4)
                Text(muted ? String(localized: "Muted") : value.map(percentText) ?? "—")
                    .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(muted ? Color.red : (value ?? 0 > 1.001 ? Color.orange : Color.secondary))
            }
            .padding(.leading, compact ? 26 : 38)
            HStack(spacing: compact ? 8 : 12) {
                Button(action: mute) {
                    Image(systemName: muted || value.map { $0 < 0.001 } == true ? off : symbol)
                        .font(compact ? .system(size: 12) : .title3).foregroundStyle(compact ? Color.secondary : Color.primary).frame(width: compact ? 18 : 26)
                }
                .buttonStyle(.plain)
                .help(muted ? String(localized: "Unmute") : String(localized: "Mute"))
                CCSlider(value: muted ? 0 : value ?? 1, boost: boost, dimmed: muted || value == nil, level: level, height: compact ? 6 : 8, onChange: set)
                    .accessibilityLabel(title)
                    .disabled(value == nil)
                    .help(value == nil ? String(localized: "This microphone has no level that can be changed.") : "")
                if let openDevices { CCRoundButton(symbol: button, active: true) { openDevices(devices) } }
            }
        }
    }
}

/// One app in the panel: its icon (click = mute), name + percentage, the 0–300 % slider and the output button.
struct PanelAppRow: View {
    private var app: AppModel { AppModel.shared }
    var appItem: MixerApp
    var openOutput: () -> Void

    var body: some View {
        let m = app.mixer
        let s = m.setting(appItem.key)
        let routedAway = s.outputUID != nil && s.outputUID != m.defaultOutputUID
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(appItem.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                if appItem.playing && !s.muted {
                    Image(systemName: "waveform").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: true)
                }
                Spacer()
                if routedAway {
                    Text(m.outputName(s.outputUID)).font(.system(size: 10)).foregroundStyle(Color.accentColor).lineLimit(1)
                }
                Text(s.muted ? String(localized: "Muted") : percentText(s.volume))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(s.muted ? Color.red : (s.volume > 1.001 ? Color.orange : Color.secondary))
            }
            .padding(.leading, 30)
            HStack(spacing: 8) {
                Button { m.toggleMute(appItem.key) } label: {
                    ZStack(alignment: .bottomTrailing) {
                        AppIconView(path: appItem.path, size: 22).opacity(s.muted ? 0.45 : 1)
                        if s.muted {
                            Image(systemName: "speaker.slash.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                                .padding(2).background(Circle().fill(Color.red)).offset(x: 3, y: 3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(s.muted ? String(localized: "Unmute") : String(localized: "Mute"))
                CCSlider(value: s.muted ? 0 : s.volume, boost: true, dimmed: s.muted, level: m.levels[appItem.key]) { m.setVolume(appItem.key, $0) }
                CCRoundButton(symbol: routedAway ? "headphones" : "airplayaudio", active: routedAway, size: 26, action: openOutput)
                    .help("Send this app's sound to another output")
            }
            if let err = m.routeErrors[appItem.key] {
                Text(err).font(.system(size: 10)).foregroundStyle(.orange).padding(.leading, 30)
            }
        }
    }
}

/// Shown when macOS refused the "system audio recording" permission the mixer needs.
struct PermissionNote: View {
    private var app: AppModel { AppModel.shared }
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Audio recording permission needed", systemImage: "exclamationmark.triangle.fill").font(.system(size: compact ? 11 : 13, weight: .semibold))
                .foregroundStyle(.orange)
            Text("To set each app's volume separately, give Lighthouse macOS's \"System audio recording\" permission. The sound is never recorded anywhere, only played again.")
                .font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Open Privacy Settings") { app.mixer.openPrivacySettings() }.controlSize(.small)
        }
    }
}
