import SwiftUI
import AppKit
import AVKit
import WatchtowerReplayKit

/// Plays a recording inside the Watchtower window, over everything else in it. The full screen button at the bottom
/// right of the player's controls makes it really full screen; Esc or ✕ closes it, "Edit" opens the editor.
struct ReplayPlayerOverlay: View {
    private var app: AppModel { AppModel.shared }
    var rec: ReplayRecording
    @ViewState private var player: AVPlayer?
    @ViewState private var keyMonitor: Any?
    @ViewState private var hostWindow: NSWindow?

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.92)
                .contentShape(Rectangle())
                .onTapGesture { }
            VStack(spacing: 0) {
                PlayerTopBar(name: rec.name, edit: {
                    let r = rec
                    close()
                    app.replay.open(r)
                }, close: { close() })
                .frame(height: 60)
                if let player {
                    InlinePlayerView(player: player)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 20).padding(.bottom, 20)
                } else {
                    Spacer()
                }
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .onAppear {
            let p = AVPlayer(url: rec.url)
            player = p
            p.play()
            // Esc closes the player (not while the player itself is full screen: that window handles Esc).
            let host = NSApp.keyWindow
            hostWindow = host
            // The window's red/yellow/green buttons would sit next to our ✕: hidden while playing.
            setWindowButtons(hidden: true)
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 53, let host, e.window === host else { return e }
                close()
                return nil
            }
        }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            setWindowButtons(hidden: false)
        }
    }

    private func setWindowButtons(hidden: Bool) {
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            hostWindow?.standardWindowButton(b)?.isHidden = hidden
        }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.15)) { app.replay.playing = nil }
    }
}

private struct InlinePlayerView: NSViewRepresentable {
    var player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        v.videoGravity = .resizeAspect
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

private struct PlayerTopBar: View {
    var name: String
    var edit: () -> Void
    var close: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.16)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer()
            Text("Full screen: the button at the bottom right").font(.caption).foregroundStyle(.white.opacity(0.5))
            Button(action: edit) {
                Label("Edit", systemImage: "scissors").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Open this clip in the editor")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }
}
