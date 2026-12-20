import SwiftUI
import AppKit

/// Shown while an app's recording pauses the whole mixer.
struct MixerPausedNote: View {
    private var app: AppModel { AppModel.shared }
    var compact = false
    var body: some View {
        let names = ListFormatter.localizedString(byJoining: app.mixer.pausedBy)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mixer paused: \(names) is recording sound").font(.system(size: compact ? 11 : 13, weight: .semibold))
                Text("Every app plays at its normal level until 10 seconds after the recording ends, so a call or a screen share sends clean sound.")
                    .font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.1)))
    }
}

/// Which apps that record sound pause the mixer: any app (default), only the listed ones, or all but the listed ones.
struct MixerPauseRuleView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let m = app.mixer, r = m.pauseRule
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pause the mixer while an app records sound").font(.body.weight(.semibold))
                Text("A call or a screen share gets every app's original sound, and the mixer's copy would be sent on top of it (twice, or the call's own voices back to the other side). So while an app records sound, the whole mixer steps aside and every app plays normally; your settings come back 10 seconds after it stops.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SegPicker(Binding(get: { r.mode }, set: { m.setPauseMode($0) }),
                      [(.any, String(localized: "Any app")), (.only, String(localized: "Only these apps")), (.except, String(localized: "All but these apps"))])
                .frame(maxWidth: 460)
            if r.mode != .any {
                Text(r.mode == .only ? String(localized: "Only these apps pause the mixer when they record sound:")
                                     : String(localized: "These apps never pause the mixer (for example a screen recorder that runs all the time):"))
                    .font(.callout).foregroundStyle(.secondary)
                if r.activeList.isEmpty {
                    Text(r.mode == .only ? String(localized: "No app yet: nothing pauses the mixer until you add one.")
                                         : String(localized: "No app yet: every app pauses the mixer."))
                        .font(.callout).foregroundStyle(.orange)
                }
                ForEach(r.activeList) { a in
                    HStack(spacing: 8) {
                        AppIconView(path: a.key, size: 20)
                        Text(a.name)
                        Spacer()
                        Button { m.removePauseApp(a.key) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Remove")
                    }
                }
                addMenu(r)
            }
        }
    }

    private func addMenu(_ r: MixerPauseRule) -> some View {
        let listed = Set(r.activeList.map(\.key))
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleURL != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { a -> MixerPauseApp? in
                guard let url = a.bundleURL else { return nil }
                return MixerPauseApp(key: url.path, name: a.localizedName ?? url.deletingPathExtension().lastPathComponent)
            }
            .filter { !listed.contains($0.key) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return Menu {
            ForEach(running) { a in
                Button(a.name) { app.mixer.addPauseApp(a) }
            }
            if !running.isEmpty { Divider() }
            Button("Choose an App…") { choose() }
        } label: {
            Label("Add App", systemImage: "plus.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            let name = FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
            app.mixer.addPauseApp(MixerPauseApp(key: u.path, name: name))
        }
    }
}
