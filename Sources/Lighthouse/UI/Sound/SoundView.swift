import SwiftUI
import AppKit

/// The mixer inside Lighthouse: the same controls as the menu bar panel, with more room and detail.
struct SoundView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let m = app.mixer
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: String(localized: "Sound Mixer"), subtitle: String(localized: "Every app's sound on its own: lower it, mute it, boost it up to 300%, send it to another output."),
                             symbol: AppSection.sound.symbol, tint: AppSection.sound.tint) {
                    Toggle("In the menu bar", isOn: Binding(get: { m.showsMenuBarItem }, set: { m.showsMenuBarItem = $0 }))
                        .toggleStyle(.switch).controlSize(.small)
                }
                if m.permission == .denied {
                    Card { PermissionNote() }
                }
                HStack(alignment: .top, spacing: 16) {
                    systemCard
                    devicesCard
                }
                micPriorityCard
                appsCard
                infoCard
            }
            .padding(24)
        }
        .onAppear { m.viewAppeared() }
        .onDisappear { m.viewDisappeared() }
    }

    private var systemCard: some View {
        let m = app.mixer
        let out = m.outputs.first { $0.uid == m.defaultOutputUID }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "System Sound"), symbol: "speaker.wave.3.fill", tint: .pink)
                HStack(spacing: 12) {
                    Button { m.setMasterMuted(!m.masterMuted) } label: {
                        Image(systemName: m.masterMuted ? "speaker.slash.fill" : (out?.symbol ?? "speaker.wave.2.fill"))
                            .font(.title3).frame(width: 28)
                    }.buttonStyle(.plain).help(m.masterMuted ? String(localized: "Unmute") : String(localized: "Mute"))
                    CCSlider(value: m.masterMuted ? 0 : m.masterVolume, dimmed: !m.masterSettable, height: 8) { m.setMasterVolume($0) }
                    Text(m.masterMuted ? String(localized: "Muted") : percentText(m.masterVolume)).font(.callout.monospacedDigit()).frame(width: 56, alignment: .trailing)
                }
                if !m.masterSettable {
                    Text("This output's volume can't be changed here (e.g. HDMI); set its volume on the device itself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var devicesCard: some View {
        let m = app.mixer
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Devices"), symbol: "hifispeaker.2.fill", tint: .blue)
                HStack {
                    Text("Output").foregroundStyle(.secondary).fixedSize().frame(minWidth: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { m.defaultOutputUID }, set: { m.setDefaultOutput($0) })) {
                        ForEach(m.outputs) { d in Label(d.name, systemImage: d.symbol).tag(d.uid) }
                    }.labelsHidden()
                }
                HStack {
                    Text("Microphone").foregroundStyle(.secondary).fixedSize().frame(minWidth: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { m.defaultInputUID }, set: { m.setDefaultInput($0) })) {
                        ForEach(m.inputs) { d in Label(d.name, systemImage: d.symbol).tag(d.uid) }
                    }.labelsHidden()
                }
            }
        }
    }

    private var micPriorityCard: some View {
        let m = app.mixer
        let p = m.micPriority
        let preferred = m.preferredInput()
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Microphone Priority"), symbol: "mic.badge.plus", tint: .red,
                           subtitle: String(localized: "When a microphone is plugged in or removed, the system microphone is chosen in this order")) {
                    Toggle("Automatic", isOn: Binding(get: { p.enabled }, set: { m.setMicPriorityEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.small)
                }
                if p.list.isEmpty {
                    Text("The list is empty. First add the microphone you want most, then the second. When a microphone not on the list (e.g. AirPods) connects, the connected microphone from the list stays selected even if the system tries to switch.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(p.list.enumerated()), id: \.element.id) { i, e in
                    let connected = m.isConnected(e)
                    let isPreferred = preferred.map { $0.uid == e.uid || $0.name == e.name } ?? false
                    let inUse = m.inputs.first { $0.uid == m.defaultInputUID }.map { $0.uid == e.uid || $0.name == e.name } ?? false
                    HStack(spacing: 10) {
                        Text("\(String(i + 1)).").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                        Image(systemName: e.symbol).frame(width: 20).foregroundStyle(connected ? Color.primary : Color.secondary)
                        Circle().fill(connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        Text(e.name).font(.callout).foregroundStyle(connected ? Color.primary : Color.secondary).lineLimit(1)
                        if inUse { Pill(text: String(localized: "System microphone"), color: .red, symbol: "mic.fill") }
                        else if !connected { Text("not connected").font(.caption).foregroundStyle(.tertiary) }
                        else if isPreferred && p.enabled { Text("will be chosen at the next plug/unplug").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button { m.moveMicPriority(i, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0).help("Move up")
                        Button { m.moveMicPriority(i, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(i == p.list.count - 1).help("Move down")
                        Button { m.removeMicPriority(at: i) } label: { Image(systemName: "minus.circle.fill") }.foregroundStyle(.secondary).help("Remove from list")
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                let addable = m.inputs.filter { d in !p.list.contains { $0.uid == d.uid } }
                HStack {
                    Menu {
                        if addable.isEmpty { Text("No other connected microphone to add") }
                        ForEach(addable) { d in Button { m.addMicPriority(d) } label: { Label(d.name, systemImage: d.symbol) } }
                    } label: { Label("Add microphone", systemImage: "plus.circle.fill") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                    if let last = m.lastMicSwitch {
                        Text("Last automatic switch: \(last.name), \(last.at.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !p.list.isEmpty {
                    Text(p.enabled
                         ? String(localized: "If none of the listed ones are connected, the system microphone is left alone. If you pick another microphone by hand, it stays until the next plug/unplug. Works only while Lighthouse is open.")
                         : String(localized: "Off: the system microphone isn't changed automatically."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var appsCard: some View {
        let m = app.mixer
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Apps"), symbol: "app.badge.fill", tint: .orange) {
                    if !m.settings.isEmpty {
                        Button("Reset All") { m.resetAll() }.controlSize(.small)
                    }
                }
                if m.apps.isEmpty {
                    EmptyStateView(symbol: "speaker.zzz", title: String(localized: "No app playing sound"),
                                   message: String(localized: "An app shows up here when it starts playing sound; apps that played in the last 30 minutes and ones you adjusted stay in the list."))
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                } else {
                    ForEach(m.apps) { a in
                        SoundAppRow(appItem: a)
                        if a.id != m.apps.last?.id { Divider().opacity(0.5) }
                    }
                }
                Divider()
                Toggle(isOn: Binding(get: { m.leavesRecordingAppsAlone }, set: { m.leavesRecordingAppsAlone = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Don't touch apps that record sound")
                        Text("On: while an app records sound (a call, a screen share), it plays with its own sound, so it can keep its own voices out of what it sends; your setting comes back 10 seconds after it stops. Off: your setting always applies; when you share your screen, the other side may hear the call's voices.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }

    private var infoCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "How does it work?"), symbol: "info.circle.fill", tint: .gray)
                Text("The sound of an app whose volume you change is taken from macOS and played again by Lighthouse at the level and on the output you chose. Apps left at 100% on the system output are not touched at all. Above 100% a soft limiter keeps the sound from crackling.")
                Text("Settings are remembered per app: it plays at the same level even after you quit and reopen it. If Lighthouse quits, all sounds go back to normal automatically.")
                Text("Choosing a microphone per app isn't possible right now: macOS doesn't let others change which microphone an app uses. That would need Lighthouse to install a virtual audio driver.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }
}

struct SoundAppRow: View {
    private var app: AppModel { AppModel.shared }
    var appItem: MixerApp

    var body: some View {
        let m = app.mixer
        let s = m.setting(appItem.key)
        HStack(spacing: 14) {
            Button { m.toggleMute(appItem.key) } label: {
                ZStack(alignment: .bottomTrailing) {
                    AppIconView(path: appItem.path, size: 34).opacity(s.muted ? 0.45 : 1)
                    if s.muted {
                        Image(systemName: "speaker.slash.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(3).background(Circle().fill(Color.red)).offset(x: 4, y: 4)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(s.muted ? String(localized: "Unmute") : String(localized: "Mute"))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(appItem.name).font(.body.weight(.semibold)).lineLimit(1)
                    if appItem.playing && !s.muted {
                        Image(systemName: "waveform").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: true)
                    }
                }
                Text(status(s)).font(.caption).foregroundStyle(m.routeErrors[appItem.key] != nil ? Color.orange : Color.secondary).lineLimit(1)
            }
            .frame(width: 190, alignment: .leading)

            CCSlider(value: s.muted ? 0 : s.volume, boost: true, dimmed: s.muted, level: m.levels[appItem.key], height: 8) { m.setVolume(appItem.key, $0) }

            Text(s.muted ? String(localized: "Muted") : percentText(s.volume))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(s.muted ? Color.red : (s.volume > 1.001 ? Color.orange : Color.primary))
                .frame(width: 56, alignment: .trailing)

            Menu {
                Button { m.setOutput(appItem.key, nil) } label: {
                    Label("Same as system (\(m.outputName(nil)))", systemImage: s.outputUID == nil ? "checkmark" : "arrow.triangle.branch")
                }
                Divider()
                ForEach(m.outputs) { d in
                    Button { m.setOutput(appItem.key, d.uid) } label: {
                        Label(d.name, systemImage: s.outputUID == d.uid ? "checkmark" : d.symbol)
                    }
                }
            } label: {
                Label(s.outputUID == nil ? String(localized: "System output") : m.outputName(s.outputUID), systemImage: "airplayaudio")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 170, alignment: .leading)

            Menu {
                ForEach([0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0] as [Float], id: \.self) { v in
                    Button(percentText(v)) { m.setVolume(appItem.key, v) }
                }
                Divider()
                Button("Back to Default") { m.reset(appItem.key) }.disabled(s.isDefault)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }

    private func status(_ s: MixerAppSetting) -> String {
        let m = app.mixer
        if let e = m.routeErrors[appItem.key] { return e }
        if m.pausedForRecording.contains(appItem.key) {
            return String(localized: "Recording sound: plays by itself until it stops")
        }
        var parts: [String] = []
        parts.append(appItem.playing ? String(localized: "Playing sound") : String(localized: "Silent, waiting"))
        if s.outputUID != nil { parts.append("→ \(m.outputName(s.outputUID))") }
        if s.volume > 1.001 && !s.muted { parts.append(String(localized: "boosted")) }
        return parts.joined(separator: " · ")
    }
}
