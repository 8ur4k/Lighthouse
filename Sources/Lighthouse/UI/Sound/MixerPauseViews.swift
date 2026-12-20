import SwiftUI

/// Shown while a screen share or recording with sound pauses the whole mixer.
struct MixerPausedNote: View {
    var compact = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mixer paused: the screen's sound is being shared").font(.system(size: compact ? 11 : 13, weight: .semibold))
                Text("Every app plays at its normal level until a few seconds after the share ends, so it sends clean sound.")
                    .font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.1)))
    }
}

/// The on/off switch for pausing the mixer during screen shares with sound.
struct MixerPauseToggle: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let m = app.mixer
        Toggle(isOn: Binding(get: { m.pauseWhileShared }, set: { m.pauseWhileShared = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Pause the mixer while the screen's sound is shared")
                Text("A screen share or recording with sound gets every app's original sound, and the mixer's copy would be sent on top of it. While one runs, the mixer steps aside and every app plays normally. A call that only uses the microphone does not pause it.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }
}
