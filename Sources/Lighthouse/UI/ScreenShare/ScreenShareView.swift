import SwiftUI
import LighthouseReplayKit

/// "Screen Share": a window that call/stream apps can share instead of the screen (censored picture, its own sound
/// mix), and how the Sound Mixer treats apps that record sound.
struct ScreenShareView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: String(localized: "Screen Share"),
                             subtitle: String(localized: "Share a censored screen with clean sound in any call or stream app"),
                             symbol: AppSection.screenShare.symbol, tint: AppSection.screenShare.tint) {
                    if app.screenShare.isOn {
                        HStack(spacing: 6) { LiveDot(color: .orange); Text("Screen Share On").font(.callout.weight(.semibold)).foregroundStyle(.orange) }
                    }
                }
                ShareModeCard()
                ShareCensorCard()
                ShareMixerCard()
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
    }
}

private struct ShareModeCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let s = app.screenShare, r = app.replay
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Screen Share Mode"), symbol: "rectangle.on.rectangle", tint: .orange,
                           subtitle: String(localized: "Off until you turn it on; it ends when Lighthouse quits")) {
                    Toggle("", isOn: Binding(get: { s.wanted }, set: { s.setOn($0) }))
                        .toggleStyle(.switch).labelsHidden()
                        .disabled(!s.serviceReady && !WT.isDemo || s.busy)
                }
                Text("While it is on, a window called \"Lighthouse Screen Share\" (app: Lighthouse Replay) appears in the share lists of Discord, Zoom, Meet, Teams and other apps. Share that window instead of your screen: the other side sees your screen with the censor rules applied and hears every app's original sound, without the voices of the call app itself. You hear everything as before. The window is placed outside your displays: you never see it and the pointer can't reach it.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                if !s.serviceReady && !WT.isDemo {
                    notice("exclamationmark.triangle.fill", .orange,
                           r.isRunning ? String(localized: "The Replay Buffer service needs an update for Screen Share.")
                                       : String(localized: "Screen Share runs in the Replay Buffer service: install or turn it on first."))
                    Button("Open Replay Buffer") { app.section = .replay }
                }
                if let e = s.error ?? (s.isOn ? r.status.streamError : nil) {
                    notice("exclamationmark.triangle.fill", .orange, e)
                }
                if s.isOn {
                    VStack(alignment: .leading, spacing: 6) {
                        KV(key: String(localized: "Picture"), value: String(localized: "\(String(Int(r.status.streamFPS))) frames per second"))
                        KV(key: String(localized: "Sound"), value: s.soundReady ? String(localized: "Sent to the share, silent on your speakers")
                                                                             : String(localized: "Waiting until it is silent on your speakers…"))
                        KV(key: String(localized: "Left out of the sound"),
                           value: r.status.streamExcluded.isEmpty ? String(localized: "None yet (apps that record sound are added by themselves)")
                                                                  : r.status.streamExcluded.joined(separator: ", "))
                    }
                    notice("info.circle.fill", .blue,
                           String(localized: "Share the \"Lighthouse Screen Share\" window, not your whole screen: a whole-screen share would also get this mode's sound, and every sound would be sent twice."))
                } else if s.wanted && s.busy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func notice(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.08)))
    }
}

private struct ShareCensorCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let rules = app.replay.config.rules
        let censored = rules.filter { $0.action == .censor }.map(\.app.name)
        let hidden = rules.filter { $0.action == .hide }.map(\.app.name)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Censor and Hide"), symbol: "eye.slash.fill", tint: .purple,
                           subtitle: String(localized: "Uses the app rules of Replay Buffer"))
                KV(key: String(localized: "Censored"), value: censored.isEmpty ? String(localized: "None") : censored.joined(separator: ", "))
                KV(key: String(localized: "Hidden"), value: hidden.isEmpty ? String(localized: "None") : hidden.joined(separator: ", "))
                Text("Hidden and censored apps' sound is left out of the share too.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Edit the Rules in Replay Buffer") { app.section = .replay }
            }
        }
    }
}

private struct ShareMixerCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let m = app.mixer
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Apps That Record Sound"), symbol: "slider.vertical.3", tint: .pink,
                           subtitle: String(localized: "Sound Mixer, for calls and shares of your whole screen"))
                Toggle(isOn: Binding(get: { m.leavesRecordingAppsAlone }, set: { m.leavesRecordingAppsAlone = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Give the recording app back its own sound automatically")
                        Text("On: while an app records sound (a call, a screen share), the Sound Mixer leaves it alone, so the app can keep its own voices out of what it sends; your setting comes back 10 seconds after it stops. Off: the Sound Mixer keeps your setting; the other side may then hear the call's voices (an echo) when you share your whole screen.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }
}
