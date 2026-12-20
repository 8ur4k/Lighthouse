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
                ScreenHeader(title: "Replay Buffer", subtitle: String(localized: "Keeps the last minutes of your screen ready all the time; save them instantly with a shortcut"),
                             symbol: AppSection.replay.symbol, tint: AppSection.replay.tint) {
                    ReplayStatePill()
                }
                if let err = r.actionError {
                    RNotice(symbol: "exclamationmark.triangle.fill", color: .orange, title: err, detail: nil) {
                        Button("Close") { r.actionError = nil }.buttonStyle(.borderless)
                    }
                }
                switch r.state {
                case .notInstalled, .installing:
                    ReplayInstallCard()
                case .disabled:
                    ReplayDisabledCard()
                case .connecting:
                    Card { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Connecting to the Replay Buffer service…").foregroundStyle(.secondary) } }
                case .failed(let message):
                    ReplayFailedCard(message: message)
                case .running, .outdated:
                    // Updates are offered by the strip at the top of the section (`SectionModuleStrip`).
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
            HStack(spacing: 6) { LiveDot(color: .red); Text("Recording").font(.callout.weight(.semibold)).foregroundStyle(.red) }
        } else if r.isRunning {
            Pill(text: r.status.stateTitle.isEmpty ? String(localized: "Waiting") : r.status.stateTitle, color: r.needsAttention ? .orange : .secondary)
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
                CardHeader(title: String(localized: "Install the Replay Buffer service"), symbol: "shippingbox.fill", tint: .red,
                           subtitle: String(localized: "A small menu bar app that runs independently of Lighthouse"))
                VStack(alignment: .leading, spacing: 10) {
                    RFeature(symbol: "keyboard", title: String(localized: "Instant capture with the shortcut of your choice"),
                             detail: String(localized: "⌥F10 by default. Pressing it saves the last minutes in the buffer and shows a notice; click the notice to open the editor."))
                    RFeature(symbol: "eye.slash.fill", title: String(localized: "Censor or hide apps, or record only the chosen ones"),
                             detail: String(localized: "Blur the windows of an app like WhatsApp or hide them as if they weren't there; or record only the apps you choose, like Discord. The sound of these apps stays out of the recording too."))
                    RFeature(symbol: "mic.fill", title: String(localized: "Microphone priority and noise suppression"),
                             detail: String(localized: "Rank your microphones; it switches to the highest connected one on its own. Noise is removed with Apple's voice isolation filter."))
                    RFeature(symbol: "scissors", title: String(localized: "Built-in video editor"),
                             detail: String(localized: "Trim the start and end, delete parts from the middle, lower, raise or mute system sound and the microphone part by part."))
                    RFeature(symbol: "power", title: String(localized: "Starts on its own when you log in"),
                             detail: String(localized: "It also runs while Lighthouse is closed. You can disable it or remove it with all its traces at any time."))
                }
                Text("After installation macOS asks for screen recording permission for “Lighthouse Replay”. While recording, macOS's purple recording icon shows in the menu bar.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        Task { await r.install() }
                    } label: {
                        if r.state == .installing { ProgressView().controlSize(.small).padding(.horizontal, 20) } else { Label("Install and Start", systemImage: "arrow.down.circle.fill") }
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
                CardHeader(title: String(localized: "Replay Buffer service disabled"), symbol: "pause.circle.fill", tint: .secondary,
                           subtitle: String(localized: "The service is installed but not running; it doesn't start at login either. Settings and clips are kept."))
                HStack {
                    Button { Task { await r.enableService() } } label: { Label("Enable", systemImage: "play.circle.fill") }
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
                detail: String(localized: "The service may not be running. Reinstalling doesn't delete your settings or clips.")) {
            Button("Reinstall") { Task { await r.install() } }.disabled(r.busy)
        }
    }
}

private struct ReplayUpdateBanner: View {
    private var app: AppModel { AppModel.shared }
    var required: Bool
    var body: some View {
        let r = app.replay
        RNotice(symbol: "arrow.down.circle.fill", color: required ? .orange : .green,
                title: required ? String(localized: "The Replay Buffer service needs an update") : String(localized: "An update is available for the Replay Buffer service"),
                detail: String(localized: "The update keeps your settings and clips; it takes a few seconds.")) {
            Button("Update") { Task { await r.install() } }.buttonStyle(.borderedProminent).disabled(r.busy)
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
                    Text("While it's off, nothing is kept in the buffer: it is deleted the moment you turn it off and recording starts from scratch when you turn it on.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if r.config.enabled {
                    let fill = s.target > 0 ? min(1, s.buffered / s.target) : 0
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Buffer: \(ReplayFormat.duration(Int(s.buffered))) / \(ReplayFormat.duration(r.config.bufferSeconds))").font(.callout.monospacedDigit())
                            Spacer()
                            Text("On disk \(Fmt.bytes(s.bytes))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        ProgressView(value: fill).tint(.red)
                    }
                    HStack(spacing: 18) {
                        Label("\(String(Int(s.fps.rounded()))) FPS", systemImage: "speedometer").foregroundStyle(.secondary)
                        if let m = s.mic {
                            Label(m.name, systemImage: "mic.fill").foregroundStyle(.secondary).lineLimit(1)
                        } else if r.config.micEnabled {
                            Label("No microphone connected", systemImage: "mic.slash").foregroundStyle(.orange)
                        }
                        if r.config.appMode == .include {
                            Label("Only \(String(r.config.included.count)) apps", systemImage: "app.badge.checkmark").foregroundStyle(.secondary)
                        } else if !r.config.rules.isEmpty {
                            Label("\(String(r.config.rules.count)) apps censored/hidden", systemImage: "eye.slash").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .font(.caption)
                }
                HStack(spacing: 10) {
                    Button {
                        r.saveNow()
                    } label: {
                        Label(s.saving ? String(localized: "Saving…") : String(localized: "Save the last \(ReplayFormat.duration(r.config.bufferSeconds)) now"), systemImage: "square.and.arrow.down.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(!r.isRecording || s.saving)
                    if let h = r.config.saveHotkey {
                        Text("or press \(h.display)").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        try? FileManager.default.createDirectory(at: r.recordingsDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(r.recordingsDir)
                    } label: { Label("Clips folder", systemImage: "folder") }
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
                RNotice(symbol: "rectangle.dashed.badge.record", color: .orange, title: String(localized: "Screen recording permission needed"),
                        detail: String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Screen & System Audio Recording. Recording starts on its own a few seconds after permission is given.")) {
                    Button("Allow…") { r.requestPermissions() }
                }
            }
            if r.config.micEnabled && s.micPermission == "denied" {
                RNotice(symbol: "mic.slash.fill", color: .orange, title: String(localized: "Microphone permission not given"),
                        detail: String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Microphone.")) {
                    Button("Open Settings…") { r.requestPermissions() }
                }
            }
            if r.config.directAudio && r.config.systemAudio && s.audioCapturePermission == "denied" {
                RNotice(symbol: "speaker.slash.fill", color: .orange, title: String(localized: "System audio recording permission not given"),
                        detail: String(localized: "Replay records the sound through screen recording for now, so the Sound Mixer pauses while Replay runs. Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only.")) {
                    Button("Open Settings…") { r.requestPermissions() }
                }
            }
            if !s.hotkeyFailed.isEmpty {
                RNotice(symbol: "keyboard.badge.exclamationmark", color: .orange, title: String(localized: "Shortcut unavailable"),
                        detail: String(localized: "macOS or another app uses the key combination you chose. Choose another one."))
            }
            if s.state == "lowDisk" {
                RNotice(symbol: "internaldrive.fill", color: .orange, title: String(localized: "Recording stopped because the disk is full"),
                        detail: String(localized: "Recording resumes on its own once free space is above \(String(r.config.minFreeGB)) GB."))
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
                CardHeader(title: String(localized: "Shortcuts"), symbol: "keyboard", tint: .red, subtitle: String(localized: "Works in every app, even full-screen games"))
                RRow(title: String(localized: "Save clip"), detail: String(localized: "The last \(ReplayFormat.duration(r.config.bufferSeconds)) in the buffer is saved.")) {
                    HotkeyField(value: r.config.saveHotkey) { v in r.update { $0.saveHotkey = v } }
                }
                Divider()
                RRow(title: String(localized: "Turn Replay Buffer on / off"), detail: String(localized: "Optional: pauses and restarts the buffer with a shortcut.")) {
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
                Text(recording ? String(localized: "Press keys…") : (value?.display ?? String(localized: "None")))
                    .font(.callout.monospaced().weight(.semibold))
                    .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .red : nil)
            if recording {
                Text(hint ?? String(localized: "⌫ clears · ⎋ cancels")).font(.caption2).foregroundStyle(hint == nil ? Color.secondary : .orange)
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
                hint = String(localized: "Add a modifier key (⌘ ⌥ ⌃ ⇧) or use an F key")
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
                CardHeader(title: String(localized: "Length and quality"), symbol: "slider.horizontal.3", tint: .red)
                RRow(title: String(localized: "Length to keep"), detail: String(localized: "The last part of the screen that's saved when you press the shortcut.")) {
                    // − [length] +: one control (the separate stepper stood apart from the menu, out of line).
                    HStack(spacing: 6) {
                        Button { r.update { $0.bufferSeconds -= step(c.bufferSeconds, up: false) } } label: {
                            Image(systemName: "minus").frame(width: 14)
                        }
                        .help("Shorten")
                        Picker("", selection: Binding(get: { c.bufferSeconds }, set: { v in r.update { $0.bufferSeconds = v } })) {
                            ForEach(durationChoices(current: c.bufferSeconds), id: \.self) { s in Text(ReplayFormat.duration(s)).tag(s) }
                        }
                        .labelsHidden().frame(maxWidth: .infinity)
                        Button { r.update { $0.bufferSeconds += step(c.bufferSeconds, up: true) } } label: {
                            Image(systemName: "plus").frame(width: 14)
                        }
                        .help("Lengthen")
                    }
                    .frame(width: 320)
                }
                // Estimate
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "internaldrive").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Estimated disk use: at most ~\(Fmt.bytes(total)) (~\(Fmt.bytes(bps * 60)) per minute)")
                            .font(.callout.weight(.medium))
                        Text("The buffer never exceeds this size; old parts are deleted to make room. When the screen changes little, the real size is much smaller. Each saved clip also takes as much space as the buffer's length.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if r.status.freeBytes > 0 && total > r.status.freeBytes - Double(c.minFreeGB) * 1e9 {
                            Text("Only \(Fmt.bytes(r.status.freeBytes)) of free disk space: lower the length or the quality.")
                                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.04)))
                Divider()
                if r.status.displays.count > 1 {
                    RRow(title: String(localized: "Display")) {
                        Picker("", selection: Binding(get: { c.displayID }, set: { v in r.update { $0.displayID = v } })) {
                            Text("Main display").tag(UInt32?.none)
                            ForEach(r.status.displays) { d in Text("\(d.name) (\(String(d.width))×\(String(d.height)))").tag(UInt32?.some(d.id)) }
                        }
                        .labelsHidden().frame(width: 320)
                    }
                }
                RRow(title: String(localized: "Resolution"), detail: String(localized: "Recording: \(String(out.width))×\(String(out.height))")) {
                    Picker("", selection: Binding(get: { c.resolution }, set: { v in r.update { $0.resolution = v } })) {
                        ForEach(ReplayResolution.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().frame(width: 320)
                }
                RRow(title: String(localized: "Frame rate")) {
                    SegPicker(Binding(get: { c.fps }, set: { v in r.update { $0.fps = v } }),
                              ReplayConfig.fpsChoices.map { ($0, "\(String($0)) FPS") })
                        .frame(width: 320)
                }
                RRow(title: String(localized: "Quality")) {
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
                RRow(title: String(localized: "File format")) {
                    SegPicker(Binding(get: { c.container }, set: { v in r.update { $0.container = v } }),
                              [(ReplayContainer.mp4, "MP4"), (ReplayContainer.mov, "MOV")])
                        .frame(width: 160)
                }
                RRow(title: String(localized: "Show the mouse pointer")) {
                    Toggle("", isOn: Binding(get: { c.showCursor }, set: { v in r.update { $0.showCursor = v } })).labelsHidden().toggleStyle(.switch)
                }
                Text("The buffer starts over when the resolution, frame rate, quality or codec changes.").font(.caption).foregroundStyle(.secondary)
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
                CardHeader(title: String(localized: "Apps"), symbol: "macwindow.on.rectangle", tint: .red,
                           subtitle: String(localized: "Choose what on the screen is recorded"))
                SegPicker(Binding(get: { c.appMode }, set: { v in r.update { $0.appMode = v } }),
                          [(ReplayAppMode.all, String(localized: "Whole screen")), (ReplayAppMode.include, String(localized: "Only chosen apps"))])
                    .frame(width: 380)
                if c.appMode == .all {
                    Text("Everything on screen is recorded. Apps you add to the list are **censored** (their windows are blurred wherever they appear) or **hidden** (their windows are treated as if they weren't there). The sound of these apps never enters the recording.")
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
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove from list")
                        }
                    }
                    HStack {
                        AddAppMenu(title: String(localized: "Add app"), exclude: Set(c.rules.map(\.id))) { a in
                            r.update { $0.rules.append(ReplayAppRule(app: a, action: .censor)) }
                        }
                        Spacer()
                        if c.rules.contains(where: { $0.action == .censor }) {
                            Text("Censor style").font(.callout).foregroundStyle(.secondary)
                            SegPicker(Binding(get: { c.censorStyle }, set: { v in r.update { $0.censorStyle = v } }),
                                      ReplayCensorStyle.allCases.map { ($0, $0.title) })
                                .frame(width: 250)
                        }
                    }
                } else {
                    Text("Only these apps' windows and sound are recorded; everything else is treated as if it weren't there (the background stays empty).")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(c.included) { a in
                        HStack(spacing: 10) {
                            AppIconView(path: a.path, size: 24)
                            Text(a.name).font(.callout)
                            Spacer()
                            Button { r.update { $0.included.removeAll { $0.id == a.id } } } label: { Image(systemName: "minus.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove from list")
                        }
                    }
                    if c.included.isEmpty {
                        Text("The list is empty: the recording looks empty until you add an app.").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                    AddAppMenu(title: String(localized: "Add app"), exclude: Set(c.included.map(\.id))) { a in r.update { $0.included.append(a) } }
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
            Section("Open apps") {
                ForEach(running) { a in
                    Button { add(a) } label: {
                        Label { Text(a.name) } icon: { Image(nsImage: IconCache.shared.icon(forPath: a.path)) }
                    }
                }
            }
            Divider()
            Button("Choose another app…") { choose() }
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
        p.message = String(localized: "Choose the apps to add to the list")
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
                CardHeader(title: String(localized: "Audio"), symbol: "speaker.wave.2.fill", tint: .red,
                           subtitle: String(localized: "System sound and the microphone are recorded as separate tracks; they can be adjusted separately in the editor"))
                RRow(title: String(localized: "System sound"), detail: String(localized: "The apps' sounds (except censored, hidden or unlisted apps).")) {
                    Toggle("", isOn: Binding(get: { c.systemAudio }, set: { v in r.update { $0.systemAudio = v } })).labelsHidden().toggleStyle(.switch)
                }
                if c.systemAudio {
                    RRow(title: String(localized: "System sound level")) {
                        DBSlider(value: c.systemGainDB) { v in r.update { $0.systemGainDB = v } }
                    }
                }
                if c.systemAudio || c.micEnabled {
                    RRow(title: String(localized: "Take sound directly"),
                         detail: String(localized: "Records the sound without macOS screen recording, so the Sound Mixer keeps working while Replay runs and pauses only for other apps' screen shares. Asks for the system audio recording permission once. Clips get the apps' original sound, without the mixer's changes.")) {
                        Toggle("", isOn: Binding(get: { c.directAudio }, set: { v in r.update { $0.directAudio = v } })).labelsHidden().toggleStyle(.switch)
                    }
                }
                Divider()
                RRow(title: String(localized: "Microphone")) {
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
            Text("Microphone priority").font(.callout.weight(.medium))
            Text("The topmost connected microphone in the list is used. When a microphone is plugged in or removed, it switches to the highest-priority connected one on its own.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(c.micPriority.enumerated()), id: \.element.id) { i, m in
                let connected = s.mics.contains { $0.uid == m.uid }
                let active = s.mic?.uid == m.uid
                HStack(spacing: 10) {
                    Text("\(String(i + 1)).").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                    Circle().fill(connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                    Text(m.name).font(.callout)
                    if active { Pill(text: String(localized: "In use"), color: .red, symbol: "mic.fill") }
                    else if !connected { Text("not connected").font(.caption).foregroundStyle(.tertiary) }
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
                    if addable.isEmpty { Text("No other connected microphone to add") }
                    ForEach(addable) { m in Button(m.name) { r.update { $0.micPriority.append(m) } } }
                } label: { Label("Add microphone", systemImage: "plus.circle.fill") }
                    .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                if let m = s.mic, !c.micPriority.contains(where: { $0.uid == m.uid }) {
                    Text("Now: \(m.name) (system default)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("If none of the listed ones are connected, use the system's default microphone",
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
                    Text("Level").font(.caption).foregroundStyle(.secondary)
                }
            }
            RRow(title: String(localized: "Microphone level")) {
                DBSlider(value: c.micGainDB) { v in r.update { $0.micGainDB = v } }
            }
        }
    }

    @ViewBuilder private func noise(r: ReplayClient, c: ReplayConfig, s: ReplayStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RRow(title: String(localized: "Noise suppression")) {
                SegPicker(Binding(get: { c.noise }, set: { v in r.update { $0.noise = v } }),
                          ReplayNoise.allCases.map { ($0, $0.title) })
                    .frame(width: 320)
            }
            switch c.noise {
            case .off:
                Text("The microphone is recorded as it is.").font(.caption).foregroundStyle(.secondary)
            case .auto:
                Text("A light filter suppresses constant noise such as fans, air conditioning, hum and room sound while leaving your voice natural; silences in between are cleaned with an automatic noise gate. It uses almost no CPU."
                     + (s.isolationAvailable ? String(localized: " For a stronger cleanup: open the clip in the editor and choose “Clean the microphone with AI” when saving.") : ""))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .manual:
                RRow(title: String(localized: "Noise reduction strength"), detail: String(localized: "0%: off · 100%: strongest (the voice may sound a bit metallic)")) {
                    HStack {
                        Slider(value: Binding(get: { c.isolationPercent }, set: { v in r.update { $0.isolationPercent = v } }), in: 0...100, step: 5).frame(width: 200)
                        Text("\(Int(c.isolationPercent))%").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                    }
                }
                RRow(title: String(localized: "Noise gate threshold"), detail: String(localized: "Sounds below this level are muted. If your voice gets cut, lower the threshold.")) {
                    HStack {
                        Slider(value: Binding(get: { c.gateDB }, set: { v in r.update { $0.gateDB = v } }), in: -90 ... -20, step: 1).frame(width: 200)
                        Text("\(String(Int(c.gateDB))) dB").font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
                    }
                }
                RRow(title: String(localized: "Rumble filter (below 85 Hz)"), detail: String(localized: "Cuts desk vibration, air conditioning and electrical hum.")) {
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
                CardHeader(title: String(localized: "Behavior"), symbol: "gearshape.fill", tint: .red)
                toggle(String(localized: "Show a notice when a clip is saved"), String(localized: "Clicking the notice opens the editor. If you don't click it, the clip is kept as it is."), \.notify)
                toggle(String(localized: "Play a sound when a clip is saved"), nil, \.sound)
                toggle(String(localized: "Notify when the microphone changes"), nil, \.notifyMicSwitch)
                toggle(String(localized: "Pause recording while the screen is locked"), String(localized: "The lock screen and password entry stay out of the recording."), \.pauseWhenLocked)
                toggle(String(localized: "Show icon in the menu bar"), String(localized: "From the icon you can save a clip, open recent clips and pause the buffer."), \.showMenuBarIcon)
                RRow(title: String(localized: "Minimum free disk space"), detail: String(localized: "If free space drops below this, recording stops and resumes when there's room.")) {
                    Stepper("\(String(c.minFreeGB)) GB", value: Binding(get: { c.minFreeGB }, set: { v in r.update { $0.minFreeGB = v } }), in: 1...500)
                }
                RRow(title: String(localized: "Clips folder"), detail: (r.recordingsDir.path as NSString).abbreviatingWithTildeInPath) {
                    HStack {
                        if !c.recordingsPath.isEmpty { Button("Default") { r.update { $0.recordingsPath = "" } } }
                        Button("Change…") {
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
                CardHeader(title: String(localized: "Clips"), symbol: "film.stack", tint: .red,
                           subtitle: list.isEmpty ? String(localized: "No clips yet") : String(localized: "\(String(list.count)) clips · \(Fmt.bytes(Double(list.reduce(0) { $0 + $1.size })))")) {
                    // The selection sits in the header row, so the recordings never move down when one is selected.
                    if !chosen.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.square.fill").foregroundStyle(Color.accentColor)
                            Text("\(String(chosen.count)) clips selected · \(Fmt.bytes(Double(chosen.reduce(0) { $0 + $1.size })))")
                                .font(.callout.weight(.medium)).lineLimit(1)
                            if chosen.count < list.count {
                                Button("Select all") { selected = Set(list.map(\.id)) }.buttonStyle(.borderless)
                            }
                            Button("Deselect") { selected = [] }.buttonStyle(.borderless)
                            Button(role: .destructive) { confirmTrash = true } label: {
                                Label("Move to Trash", systemImage: "trash")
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
                    } label: { Label("Open folder", systemImage: "folder") }
                        .buttonStyle(.borderless)
                }
                if list.isEmpty && saving.isEmpty {
                    Text("Clips saved with the shortcut show up here. Click a clip to play it here (full screen: the button at the player's bottom right); use the scissors button to edit.")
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
                        Button(showAll ? String(localized: "Show less") : String(localized: "Show all (\(String(list.count)))")) { showAll.toggle() }.buttonStyle(.link)
                    }
                }
            }
        }
        .onChange(of: list.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .confirmationDialog("Move \(String(chosen.count)) clips to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) {
                r.trash(chosen)
                selected = []
            }
        } message: {
            Text("You can get them back from the Trash.")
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
                        Label("Edit", systemImage: "scissors").font(.callout.weight(.semibold))
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundStyle(.white)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help("Open in editor")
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
                    .help(selected ? String(localized: "Deselect") : String(localized: "Select (for bulk delete)"))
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
        .help("Click to watch")
        .contextMenu {
            Button("Watch") { app.replay.playing = rec }
            Button("Edit") { app.replay.open(rec) }
            Button(selected ? String(localized: "Deselect") : String(localized: "Select")) { toggle() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([rec.url]) }
            Divider()
            Button("Move to Trash", role: .destructive) { confirmTrash = true }
        }
        .confirmationDialog("Move “\(rec.name)” to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash", role: .destructive) { app.replay.trash(rec) }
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
                        Text("Saving… \(String(Int(p * 100)))%").font(.callout.weight(.semibold).monospacedDigit())
                    } else {
                        ProgressView().controlSize(.regular)
                        Text("Saving…").font(.callout.weight(.semibold))
                    }
                    Text("Opens here when it's done").font(.caption).foregroundStyle(.secondary)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(rec.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            HStack {
                Text("Preparing").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if rec.size > 0 { Text(Fmt.bytes(rec.size)).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .help("This clip is being saved in the background")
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
                CardHeader(title: String(localized: "Service"), symbol: "shippingbox", tint: .secondary,
                           subtitle: String(localized: "“Lighthouse Replay” starts when you log in; it also runs while Lighthouse is closed"))
                KV(key: String(localized: "Status"), value: r.state.title)
                if r.status.build > 0 { KV(key: String(localized: "Service version"), value: String(localized: "\(String(r.status.build)) (in this Lighthouse: \(String(Replay.serviceBuild)))")) }
                KV(key: String(localized: "Location"), value: (Replay.supportDir.path as NSString).abbreviatingWithTildeInPath, mono: true)
                HStack(spacing: 10) {
                    if r.updateAvailable || r.state == .outdated || r.state != .running {
                        Button("Reinstall / update") { Task { await r.install() } }.disabled(r.busy)
                    }
                    if r.state != .disabled {
                        Button("Disable") { Task { await r.disableService() } }.disabled(r.busy)
                    }
                    Spacer()
                    Button("Remove…", role: .destructive) { showRemove = true }.disabled(r.busy)
                }
            }
        }
        .sheet(isPresented: $showRemove) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Remove Replay Buffer?").font(.title3.weight(.semibold))
                Text("These are deleted from the system: the service program, its login item, settings, buffer, logs and the screen recording / microphone permissions in macOS.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: $deleteRecordings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also delete past clips")
                        Text("The folder “\((r.recordingsDir.path as NSString).abbreviatingWithTildeInPath)” is moved to the Trash (\(String(r.recordings.count)) clips).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { showRemove = false }.keyboardShortcut(.cancelAction)
                    Button("Remove", role: .destructive) {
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
