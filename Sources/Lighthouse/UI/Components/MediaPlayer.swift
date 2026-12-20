import SwiftUI
import AppKit
import AVKit
import UniformTypeIdentifiers

/// A file played over the whole Lighthouse window (not real full screen), e.g. from the Storage details panel.
struct PlayingFile: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var name: String
    var startAt: CMTime = .zero

    static func == (a: PlayingFile, b: PlayingFile) -> Bool { a.id == b.id }

    /// Video or sound AVFoundation can play (Quick Look's compact preview of these did not react to clicks).
    static func isPlayable(path: String) -> Bool {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, let t = UTType(filenameExtension: ext) else { return false }
        return t.conforms(to: .audiovisualContent)
    }
}

/// Plays a file inside the Lighthouse window, over everything else in it. The player's own full screen button makes
/// it really full screen; Esc or ✕ closes it. `edit` adds an "Edit" button (Replay clips).
struct MediaPlayerOverlay: View {
    var url: URL
    var name: String
    var startAt: CMTime = .zero
    var edit: (() -> Void)?
    var close: () -> Void
    @ViewState private var player: AVPlayer?
    @ViewState private var keyMonitor: Any?
    @ViewState private var hostWindow: NSWindow?

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.92)
                .contentShape(Rectangle())
                .onTapGesture { }
            VStack(spacing: 0) {
                MediaPlayerTopBar(name: name, edit: edit, close: { closeNow() })
                    .frame(height: 60)
                if let player {
                    MediaPlayerNSView(player: player, style: .floating, fullScreenButton: true)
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
            let p = AVPlayer(url: url)
            if startAt.isValid && startAt > .zero { p.seek(to: startAt, toleranceBefore: .zero, toleranceAfter: .zero) }
            player = p
            p.play()
            let host = NSApp.keyWindow
            hostWindow = host
            // The window's red/yellow/green buttons would sit next to our ✕: hidden while playing.
            setWindowButtons(hidden: true)
            // Esc closes the player (not while the player itself is full screen: that window handles Esc).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard e.keyCode == 53, let host, e.window === host else { return e }
                closeNow()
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

    private func closeNow() {
        withAnimation(.easeOut(duration: 0.15)) { close() }
    }
}

/// The window-wide player for `AppModel.playingFile`.
struct PlayingFileOverlay: View {
    private var app: AppModel { AppModel.shared }
    var file: PlayingFile
    var body: some View {
        MediaPlayerOverlay(url: file.url, name: file.name, startAt: file.startAt, close: { app.playingFile = nil })
    }
}

/// Small player for the details panel: play/pause, seek and volume in the controls, and a button that opens it over
/// the whole window from where it was.
struct InlineMediaPreview: View {
    private var app: AppModel { AppModel.shared }
    var url: URL
    @ViewState private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let player {
                MediaPlayerNSView(player: player, style: .inline, fullScreenButton: false)
            } else {
                Color.black
            }
            Button {
                player?.pause()
                app.playingFile = PlayingFile(url: url, name: url.lastPathComponent, startAt: player?.currentTime() ?? .zero)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(8)
            .help("Play over the whole window")
        }
        .onAppear { if player == nil { player = AVPlayer(url: url) } }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
        }
        // Opening it over the window pauses this one; nothing plays twice.
        .onChange(of: app.playingFile?.id) { _, id in if id != nil { player?.pause() } }
    }
}

struct MediaPlayerNSView: NSViewRepresentable {
    var player: AVPlayer
    var style: AVPlayerViewControlsStyle
    var fullScreenButton: Bool
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.player = player
        v.controlsStyle = style
        v.showsFullScreenToggleButton = fullScreenButton
        v.videoGravity = .resizeAspect
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        if fullScreenButton { DispatchQueue.main.async { v.window?.makeFirstResponder(v) } }
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

private struct MediaPlayerTopBar: View {
    var name: String
    var edit: (() -> Void)?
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
            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text("Full screen: the button at the bottom right").font(.caption).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            if let edit {
                Button(action: edit) {
                    Label("Edit", systemImage: "scissors").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(Capsule().fill(Color.accentColor))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Open this clip in the editor")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }
}
