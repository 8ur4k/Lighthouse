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
    var autoplay = true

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
    var autoplay = true
    var edit: (() -> Void)?
    var close: () -> Void
    @ViewState private var player: AVPlayer?
    @ViewState private var volumeWatch: [NSKeyValueObservation] = []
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
            // Same volume as the last file; a change here is kept for the next ones.
            p.volume = MediaPrefs.volume
            p.isMuted = MediaPrefs.muted
            volumeWatch = [p.observe(\.volume) { pl, _ in let v = pl.volume; DispatchQueue.main.async { MediaPrefs.volume = v } },
                           p.observe(\.isMuted) { pl, _ in let m = pl.isMuted; DispatchQueue.main.async { MediaPrefs.muted = m } }]
            player = p
            if autoplay { p.play() }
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
            volumeWatch = []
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
        MediaPlayerOverlay(url: file.url, name: file.name, startAt: file.startAt, autoplay: file.autoplay, close: { app.playingFile = nil })
    }
}

/// What the user last chose in a player, kept across files and launches: the next file starts at the same volume, and
/// paused if they paused the last one (playing again turns autoplay back on). A demo or test copy never writes them.
enum MediaPrefs {
    private static let volumeKey = "media.volume", mutedKey = "media.muted", pausedKey = "media.startPaused"
    private static var readOnly: Bool { WT.isDemo || CommandLine.arguments.contains("--media-preview") }
    private static var d: UserDefaults { .standard }
    static var volume: Float {
        get { d.object(forKey: volumeKey) == nil ? 1 : min(1, max(0, d.float(forKey: volumeKey))) }
        set { if !readOnly { d.set(newValue, forKey: volumeKey) } }
    }
    static var muted: Bool {
        get { d.bool(forKey: mutedKey) }
        set { if !readOnly { d.set(newValue, forKey: mutedKey) } }
    }
    static var startPaused: Bool {
        get { d.bool(forKey: pausedKey) }
        set { if !readOnly { d.set(newValue, forKey: pausedKey) } }
    }
}

/// One file's player and its observed state for our own controls.
@MainActor @Observable
final class MediaController {
    let player: AVPlayer
    var time: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var volume: Float
    var muted: Bool
    var hasVideo = true
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var atEnd = false

    init(url: URL) {
        player = AVPlayer(url: url)
        volume = MediaPrefs.volume
        muted = MediaPrefs.muted
        player.volume = volume
        player.isMuted = muted
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.atEnd = true
                self.isPlaying = false
            }
        }
        let asset = player.currentItem?.asset
        Task { [weak self] in
            guard let asset else { return }
            let d = (try? await asset.load(.duration))?.seconds ?? 0
            let video = (try? await asset.loadTracks(withMediaType: .video))?.isEmpty == false
            await MainActor.run {
                self?.duration = d.isFinite ? d : 0
                self?.hasVideo = video
            }
        }
    }

    private func tick(_ t: CMTime) {
        let s = t.seconds.isFinite ? t.seconds : 0
        if abs(s - time) > 0.05 { time = s }
        let playing = player.timeControlStatus != .paused
        if playing != isPlaying { isPlaying = playing }
    }

    /// Starts playing unless the user paused the last file.
    func start() { if !MediaPrefs.startPaused { play() } }

    func play() {
        if atEnd || (duration > 0 && time >= duration - 0.1) { seek(0) }
        atEnd = false
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    /// The play/pause button: also what the next file does.
    func toggleByUser() {
        if isPlaying { pause(); MediaPrefs.startPaused = true } else { play(); MediaPrefs.startPaused = false }
    }

    func seek(_ seconds: Double) {
        atEnd = false
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setVolume(_ v: Float) {
        volume = min(1, max(0, v))
        player.volume = volume
        muted = volume == 0
        player.isMuted = muted
        MediaPrefs.volume = volume
        MediaPrefs.muted = muted
    }

    func toggleMute() {
        if muted && volume == 0 { setVolume(0.5); return }
        muted.toggle()
        player.isMuted = muted
        MediaPrefs.muted = muted
    }

    func stop() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    static func clock(_ s: Double) -> String {
        let t = Int(max(0, s.isFinite ? s : 0))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Small player for the details panel: the picture on top, our own controls in a strip under it (nothing laid over
/// the picture but the "whole window" button). Starts by itself unless the user paused the last file; click the
/// picture to play/pause, double-click to open it over the whole window.
struct InlineMediaPreview: View {
    private var app: AppModel { AppModel.shared }
    var url: URL
    @ViewState private var media: MediaController?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                if let media, media.hasVideo {
                    MediaPlayerNSView(player: media.player, style: .none, fullScreenButton: false)
                        .allowsHitTesting(false)
                } else {
                    ZStack {
                        Color.black
                        Image(systemName: "waveform").font(.system(size: 40, weight: .light)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { openOverWindow() }
                    .onTapGesture { media?.toggleByUser() }
                if media?.hasVideo ?? true {
                    MediaRoundButton(symbol: "arrow.up.left.and.arrow.down.right", help: String(localized: "Play over the whole window")) { openOverWindow() }
                        .padding(8)
                }
            }
            .background(Color.black)
            if let media { MediaControlStrip(media: media) }
        }
        .background(Color.black)
        .onAppear {
            guard media == nil else { return }
            let m = MediaController(url: url)
            media = m
            m.start()
        }
        .onDisappear {
            media?.stop()
            media = nil
        }
        // Opening it over the window pauses this one; nothing plays twice.
        .onChange(of: app.playingFile?.id) { _, id in if id != nil { media?.pause() } }
    }

    private func openOverWindow() {
        guard let media else { return }
        let playing = media.isPlaying
        media.pause()
        app.playingFile = PlayingFile(url: url, name: url.lastPathComponent, startAt: media.player.currentTime(), autoplay: playing)
    }
}

/// Seek bar on its own row, then play/pause, time, volume. Sized for a ~220 pt wide panel.
struct MediaControlStrip: View {
    var media: MediaController
    @ViewState private var dragging: Double?

    var body: some View {
        VStack(spacing: 5) {
            ThinSlider(value: dragging ?? (media.duration > 0 ? media.time / media.duration : 0),
                       onChange: { dragging = $0; if media.duration > 0 { media.seek($0 * media.duration) } },
                       onEnd: { dragging = nil })
            HStack(spacing: 8) {
                Button { media.toggleByUser() } label: {
                    Image(systemName: media.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(media.isPlaying ? String(localized: "Pause (next files start paused too)") : String(localized: "Play (next files start playing too)"))
                Text("\(MediaController.clock(media.time)) / \(MediaController.clock(media.duration))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                Button { media.toggleMute() } label: {
                    Image(systemName: volumeSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 18, height: 20, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Sound on/off (kept for the next files)")
                ThinSlider(value: media.muted ? 0 : Double(media.volume), onChange: { media.setVolume(Float($0)) }, onEnd: {})
                    .frame(width: 56)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 8)
        .background(Color(white: 0.11))
    }

    private var volumeSymbol: String {
        if media.muted || media.volume == 0 { return "speaker.slash.fill" }
        return media.volume < 0.34 ? "speaker.wave.1.fill" : media.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// A thin track with a small knob; click or drag anywhere on it.
struct ThinSlider: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void
    @ViewState private var hover = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, v = min(1, max(0, value.isFinite ? value : 0))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22)).frame(height: 3)
                Capsule().fill(Color.white).frame(width: max(0, w * v), height: 3)
                Circle().fill(Color.white).frame(width: hover ? 10 : 8, height: hover ? 10 : 8)
                    .offset(x: min(max(0, w * v - (hover ? 5 : 4)), max(0, w - (hover ? 10 : 8))))
            }
            .frame(width: w, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(min(1, max(0, $0.location.x / max(1, w)))) }
                .onEnded { _ in onEnd() })
            .onHover { hover = $0 }
        }
        .frame(height: 12)
    }
}

struct MediaRoundButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.55)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// An animated GIF in the details panel: plays by itself unless the user paused the last file (same choice as
/// videos), click or the button pauses / plays it.
struct InlineGIFPreview: View {
    var url: URL
    @ViewState private var image: NSImage?
    @ViewState private var playing = !MediaPrefs.startPaused

    static func isGIF(path: String) -> Bool {
        (path as NSString).pathExtension.range(of: "gif", options: .caseInsensitive, locale: nil) != nil
            && (path as NSString).pathExtension.count == 3
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let image { AnimatedImageView(image: image, animates: playing) }
                Color.clear.contentShape(Rectangle()).onTapGesture { toggle() }
            }
            HStack(spacing: 8) {
                Button { toggle() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(playing ? String(localized: "Pause (next files start paused too)") : String(localized: "Play (next files start playing too)"))
                Text("GIF").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(white: 0.11))
        }
        .background(Color.black)
        .task(id: url) {
            let u = url
            image = await Task.detached(priority: .userInitiated) { NSImage(contentsOf: u) }.value
        }
    }

    private func toggle() {
        playing.toggle()
        MediaPrefs.startPaused = !playing
    }
}

struct AnimatedImageView: NSViewRepresentable {
    var image: NSImage
    var animates: Bool
    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.imageFrameStyle = .none
        v.isEditable = false
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.image = image
        v.animates = animates
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) {
        if v.image !== image { v.image = image }
        if v.animates != animates { v.animates = animates }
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

/// `Lighthouse --media-preview <file> <png>`: the details-panel player (video, sound or GIF) in a window of the panel's
/// size for 2.5 s, then the window captured with screencapture (needs the screen recording permission). Writes no prefs.
enum MediaPreviewCheck {
    nonisolated(unsafe) static var pending: (String, String)?

    @MainActor static func run(file: String, png: String) {
        let url = URL(fileURLWithPath: file)
        let root = Group {
            if InlineGIFPreview.isGIF(path: file) { InlineGIFPreview(url: url) } else { InlineMediaPreview(url: url) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .frame(width: 232, height: 236)
        .padding(12)
        .background(Color(white: 0.16))
        .preferredColorScheme(.dark)
        let w = NSWindow(contentRect: NSRect(x: 200, y: 300, width: 256, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: root)
        w.level = .floating
        w.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            t.arguments = ["-x", "-o", "-l", String(w.windowNumber), png]
            try? t.run()
            t.waitUntilExit()
            print("captured", png)
            exit(0)
        }
    }
}
