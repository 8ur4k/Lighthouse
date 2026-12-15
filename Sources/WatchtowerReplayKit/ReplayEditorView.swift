import SwiftUI
import AppKit
import AVKit

/// `@State` is a macro in the macOS 27 SDK whose plugin ships only with Xcode; the property wrapper type works.
typealias ViewState = SwiftUI.State

// MARK: - Windows

/// Editor windows (one per file). Used by both the Watchtower app and the Replay service.
/// Opens the editor in its own process (the Replay helper started with `--edit <file>`), so a problem in the editor
/// never takes down the caller (the service with its buffer, or Watchtower), and its memory is gone when it closes.
@MainActor
public enum ReplayEditorLauncher {
    public static func open(helper: URL?, _ url: URL) {
        if let helper, FileManager.default.isExecutableFile(atPath: helper.path) {
            // Through LaunchServices as a new instance of the bundle: it is brought to the front (a plain child
            // process started by a background agent stayed behind the other windows).
            let bundle = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if bundle.pathExtension == "app" {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.arguments = ["--edit", url.path]
                cfg.createsNewApplicationInstance = true
                cfg.activates = true
                cfg.addsToRecentItems = false
                NSWorkspace.shared.openApplication(at: bundle, configuration: cfg) { app, error in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if let app {
                                NSApp.yieldActivation(to: app)
                                app.activate()
                            } else {
                                _ = error
                                startProcess(helper, url)
                            }
                        }
                    }
                }
                return
            }
            if startProcess(helper, url) { return }
        }
        ReplayEditorWindows.open(url)
    }
    public static func open(_ url: URL, helper: URL?) { open(helper: helper, url) }

    @discardableResult
    private static func startProcess(_ helper: URL, _ url: URL) -> Bool {
        let p = Process()
        p.executableURL = helper
        p.arguments = ["--edit", url.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) != nil
    }
}

@MainActor
public enum ReplayEditorWindows {
    private static var windows: [String: NSWindow] = [:]
    private static var delegates: [String: Closer] = [:]

    private final class Closer: NSObject, NSWindowDelegate {
        let key: String
        let onClose: () -> Void
        init(key: String, onClose: @escaping () -> Void) {
            self.key = key
            self.onClose = onClose
        }
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated {
                onClose()
                ReplayEditorWindows.windows[key] = nil
                ReplayEditorWindows.delegates[key] = nil
                ReplayEditorWindows.holders[key] = nil
                // The editor process quits with its last window, unless an edited clip is still being written.
                DispatchQueue.main.async { MainActor.assumeIsolated { ReplayBackgroundSaves.quitIfIdle() } }
            }
        }
    }

    /// Closes the window of `url` (after "Save": the clip is written in the background).
    public static func close(_ url: URL) {
        windows[url.standardizedFileURL.path]?.close()
    }

    public static var hasOpenWindows: Bool { !windows.isEmpty }
    private static var holders: [String: EditorHolder] = [:]

    /// `--edit-snapshot <folder>` (look check without screen recording permission): opens `url`, then splits, deletes
    /// the middle part, splits the sound off and closes the gap, writing the window to PNGs after each step; quits.
    public static func snapshotDemo(_ url: URL, folder: URL) {
        open(url)
        let key = url.standardizedFileURL.path
        guard let w = windows[key], let holder = holders[key] else { exit(1) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func shot(_ name: String) {
            guard let v = w.contentView else { return }
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            print("✓ \(name).png")
        }
        Task { @MainActor in
            let m = holder.model
            for _ in 0..<100 where !m.loaded { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(2))
            shot("1-acilis")
            let d = m.duration
            m.seek(d * 0.3); m.splitAtPlayhead()
            m.seek(d * 0.6); m.splitAtPlayhead()
            m.selectSegment(lane: ReplayEdit.video, at: d * 0.45, additive: false)
            m.deleteSelection()
            m.selectSegment(lane: ReplayEdit.video, at: d * 0.15, additive: false)
            m.setLook(.blur)
            m.selectSegment(lane: ReplayEdit.video, at: d * 0.8, additive: false)
            m.setGain(1.5)
            m.clearSelection()
            try? await Task.sleep(for: .milliseconds(600))
            shot("2-deleted-gap")
            m.toggleAudioSplit()
            try? await Task.sleep(for: .milliseconds(600))
            shot("3-sounds-split")
            if let g = m.openGaps.first { m.closeGap(index: g) }
            try? await Task.sleep(for: .milliseconds(600))
            shot("4-bosluk-kapandi")
            m.selectSegment(lane: ReplayEdit.video, at: d * 0.15, additive: false)
            for (name, view) in [("5-effect-panel", AnyView(EffectsPanel(model: m))), ("6-sound-panel", AnyView(VolumePanel(model: m))),
                                ("7-sag-tik", AnyView(PartMenu(model: m, lane: ReplayEdit.video, gap: nil, open: { _ in }, close: {}))),
                                ("8-sag-tik-bosluk", AnyView(PartMenu(model: m, lane: ReplayEdit.video, gap: m.edit.lanes[ReplayEdit.video].firstIndex(where: \.removed), open: { _ in }, close: {})))] {
                let host = NSHostingView(rootView: view.background(EdTheme.panel).preferredColorScheme(.dark))
                host.appearance = NSAppearance(named: .darkAqua)
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
                    print("✓ \(name).png")
                }
            }
            print("result \(String(format: "%.1f", m.resultDuration)) / source \(String(format: "%.1f", d)), timeline \(String(format: "%.1f", m.edit.timeline.length))")
            exit(0)
        }
    }

    public static func open(_ url: URL) {
        let key = url.standardizedFileURL.path
        if let w = windows[key] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let holder = EditorHolder(url: url)
        holders[key] = holder
        let host = NSHostingController(rootView: ReplayEditorRoot(holder: holder))
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = url.deletingPathExtension().lastPathComponent
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 1240, height: 800))
        w.contentMinSize = NSSize(width: 980, height: 640)
        w.center()
        let closer = Closer(key: key) { holder.model.teardown() }
        w.delegate = closer
        windows[key] = w
        delegates[key] = closer
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        NSApp.activate()
    }
}

/// Keeps the model of a window.
@MainActor
@Observable
final class EditorHolder {
    var model: ReplayEditorModel
    init(url: URL) {
        model = ReplayEditorModel(url: url)
    }
}

struct ReplayEditorRoot: View {
    var holder: EditorHolder
    var body: some View {
        ReplayEditorView(model: holder.model)
            .id(ObjectIdentifier(holder.model))
            .preferredColorScheme(.dark)
    }
}

// MARK: - Look

enum EdTheme {
    static let bg = Color(red: 0.085, green: 0.085, blue: 0.105)
    static let panel = Color(red: 0.125, green: 0.125, blue: 0.152)
    static let raised = Color(red: 0.175, green: 0.175, blue: 0.21)
    static let line = Color.white.opacity(0.07)
    static let accent = Color(red: 0.52, green: 0.42, blue: 1.0)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.40)

    static func lane(_ l: Int) -> Color {
        switch l {
        case ReplayEdit.video: return Color(red: 0.47, green: 0.56, blue: 1.0)
        case ReplayEdit.system: return Color(red: 0.22, green: 0.80, blue: 0.75)
        default: return Color(red: 1.0, green: 0.63, blue: 0.27)
        }
    }

    static func symbol(_ l: Int) -> String {
        switch l {
        case ReplayEdit.video: return "film"
        case ReplayEdit.system: return "speaker.wave.2.fill"
        default: return "mic.fill"
        }
    }

    static func percent(_ g: Double) -> String { g <= 0.001 ? String(localized: "Muted") : String(localized: "\(Int((g * 100).rounded()))%") }
    static func seconds(_ s: Double) -> String { s < 0.05 ? String(localized: "None") : String(format: "%.1f sn", s) }
}

/// Round icon button of the transport and the top bar.
struct EdIconButton: View {
    var symbol: String
    var size: CGFloat = 34
    var help: String
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(hover ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Toolbar button with an icon and a word (timeline toolbar, panel actions).
struct EdToolButton: View {
    var title: String
    var symbol: String
    var tint: Color = .white
    var prominent = false
    var help: String = ""
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.white : tint.opacity(enabled ? 1 : 0.35))
            .padding(.horizontal, 11).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(prominent ? EdTheme.accent.opacity(hover ? 1 : 0.88) : Color.white.opacity(hover && enabled ? 0.12 : 0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct EdCard<Content: View>: View {
    var title: String
    var symbol: String?
    var tint: Color = .secondary
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).foregroundStyle(tint) }
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(EdTheme.panel))
    }
}

// MARK: - Editor

public struct ReplayEditorView: View {
    var model: ReplayEditorModel
    /// The save settings sheet: nil hidden; `.remembered` changes what "Save" uses, `.once` saves this clip once
    /// with other settings (not remembered).
    @ViewState private var sheet: SaveSheetMode?

    public init(model: ReplayEditorModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, sheet: $sheet)
            if let err = model.loadError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 40)).foregroundStyle(.orange)
                    Text(err)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.loaded {
                // The window is there at once; the clip opens inside it.
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text(model.preparing ? String(localized: "Preparing the clip…") : String(localized: "Opening the clip…")).font(.system(size: 15, weight: .semibold))
                    if model.preparing {
                        Text("The clip is being written in the background; it opens here when ready.").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black).padding(14))
            } else {
                PreviewPane(model: model)
                    .padding(.horizontal, 14).padding(.bottom, 12)
                TimelinePanel(model: model)
            }
        }
        .frame(minWidth: 1000, minHeight: 680)
        .background(EdTheme.bg)
        .ignoresSafeArea(.container, edges: .top)
        .background(KeyCommands(model: model, sheetOpen: sheet != nil))
        .task { if !model.loaded { await model.load() } }
        .sheet(item: $sheet) { mode in SaveSettingsSheet(model: model, mode: mode) }
    }
}

/// Keyboard shortcuts of the whole window (hidden buttons).
struct KeyCommands: View {
    var model: ReplayEditorModel
    var sheetOpen: Bool
    var body: some View {
        ZStack {
            Button("") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("") { model.splitAtPlayhead() }.keyboardShortcut("s", modifiers: [])
            Button("") { model.splitAtPlayhead() }.keyboardShortcut("b", modifiers: [.command])
            Button("") { model.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
            Button("") { model.deleteSelection() }.keyboardShortcut(.deleteForward, modifiers: [])
            Button("") { model.toggleMuteSelection() }.keyboardShortcut("m", modifiers: [])
            Button("") { model.step(frames: -1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { model.step(frames: 1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { model.skip(-1) }.keyboardShortcut(.leftArrow, modifiers: [.shift])
            Button("") { model.skip(1) }.keyboardShortcut(.rightArrow, modifiers: [.shift])
            Button("") { model.clearSelection() }.keyboardShortcut(.escape, modifiers: [])
            Button("") { model.selectAll() }.keyboardShortcut("a", modifiers: [.command])
            Button("") { model.undo() }.keyboardShortcut("z", modifiers: [.command])
            Button("") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            Button("") { saveAndClose(model, model.exportSettings) }.keyboardShortcut("s", modifiers: [.command])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .disabled(!model.loaded || sheetOpen)
    }
}

// MARK: Top bar

struct TopBar: View {
    var model: ReplayEditorModel
    @Binding var sheet: SaveSheetMode?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill").font(.system(size: 18)).foregroundStyle(EdTheme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if model.loaded {
                    Text(model.isEdited
                         ? String(localized: "Source \(ReplayFormat.clock(model.duration)) → result \(ReplayFormat.clock(model.resultDuration))")
                         : String(localized: "\(ReplayFormat.clock(model.duration)) · no changes yet"))
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 20)
            EdIconButton(symbol: "arrow.uturn.backward", size: 30, help: String(localized: "Undo (⌘Z)")) { model.undo() }.disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.4)
            EdIconButton(symbol: "arrow.uturn.forward", size: 30, help: String(localized: "Redo (⇧⌘Z)")) { model.redo() }.disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.4)
            if model.isEdited {
                EdToolButton(title: String(localized: "Reset"), symbol: "arrow.counterclockwise", help: String(localized: "Remove all edits")) { model.resetAll() }
            }
            EdIconButton(symbol: "gearshape", size: 30, help: String(localized: "Save settings (remembered)")) { sheet = .remembered }
                .disabled(!model.loaded).opacity(model.loaded ? 1 : 0.4)
            SaveButton(model: model, sheet: $sheet)
            ExitButton()
        }
        .padding(.leading, 86).padding(.trailing, 16)
        .frame(height: 56)
        .background(EdTheme.bg)
        .gesture(WindowDragGesture())
    }
}

/// Red button at the top right: closes the editor window at once (nothing is asked; unsaved edits are dropped).
struct ExitButton: View {
    @ViewState private var hover = false
    var body: some View {
        Button {
            let w = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.contentViewController is NSHostingController<ReplayEditorRoot> }
            w?.close()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                Text("Quit").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(EdTheme.danger.opacity(hover ? 1 : 0.85)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Close the editor")
    }
}

// MARK: Preview

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.videoGravity = .resizeAspect
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

struct PreviewPane: View {
    var model: ReplayEditorModel
    var body: some View {
        VStack(spacing: 12) {
            PlayerSurface(player: model.player)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(alignment: .top) { CutBadge(model: model) }
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }
            TransportBar(model: model)
        }
    }
}

/// Tells while the playhead is inside a part that is cut out of the result.
struct CutBadge: View {
    var model: ReplayEditorModel
    var body: some View {
        if model.edit.isBlank(at: model.currentTime) {
            if !model.isPlaying {
                Label("Gap: shows as black and silent in the clip", systemImage: "rectangle.dashed")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
                    .padding(12)
            }
        } else if model.edit.isRemoved(at: model.currentTime) {
            Label("This part was removed from the video", systemImage: "scissors")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(EdTheme.danger.opacity(0.9)))
                .padding(12)
        }
    }
}

struct TransportBar: View {
    var model: ReplayEditorModel
    @ViewState private var playHover = false

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(ReplayFormat.clock(model.currentTime, tenths: true)).foregroundStyle(.primary)
                Text("/ \(ReplayFormat.clock(model.duration))").foregroundStyle(.secondary)
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .frame(width: 190, alignment: .leading)
            Spacer()
            HStack(spacing: 16) {
                EdIconButton(symbol: "backward.end.fill", help: String(localized: "Go to start")) { model.seek(model.edit.trimStart) }
                EdIconButton(symbol: "gobackward.5", help: String(localized: "Back 5 seconds (⇧←: 1 s, ←: 1 frame)")) { model.skip(-5) }
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.black)
                        .offset(x: model.isPlaying ? 0 : 2)
                        .frame(width: 54, height: 54)
                        .background(Circle().fill(Color.white))
                        .scaleEffect(playHover ? 1.06 : 1)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { playHover = $0 }
                .help("Play / pause (Space)")
                EdIconButton(symbol: "goforward.5", help: String(localized: "Forward 5 seconds (⇧→: 1 s, →: 1 frame)")) { model.skip(5) }
                EdIconButton(symbol: "forward.end.fill", help: String(localized: "Go to end")) { model.seek(model.edit.trimEnd) }
            }
            Spacer()
            HStack(spacing: 8) {
                EdIconButton(symbol: "camera", help: String(localized: "Save this frame as PNG")) {
                    Task {
                        if let u = await model.saveFrame() { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                    }
                }
            }
            .frame(width: 190, alignment: .trailing)
        }
        .padding(.horizontal, 4)
    }
}

// MARK: Small panels (right click / chips on the parts)

/// What a small panel edits: the selected parts.
enum EdPanelKind: Equatable {
    case effects, volume
    /// The right-click menu of a part (`gap`: the index of a deleted part's gap).
    case menu(lane: Int, gap: Int?)
}

struct EdPanel: Equatable {
    var kind: EdPanelKind
    var at: CGPoint
}

struct PanelTitle: View {
    var title: String
    var symbol: String
    var tint: Color
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
        }
    }
}

/// Picture effect of the selected parts: four choices, a fade at each end, and "Remove".
struct EffectsPanel: View {
    var model: ReplayEditorModel
    var body: some View {
        let segs = model.selectedSegments(video: true).filter { !$0.removed }
        let look = segs.first?.look ?? .none
        let fadeIn = segs.first?.fadeIn ?? 0, fadeOut = segs.first?.fadeOut ?? 0
        let maxFade = min(5, segs.map(\.length).min() ?? 5)
        VStack(alignment: .leading, spacing: 12) {
            PanelTitle(title: String(localized: "Effect"), symbol: "wand.and.stars", tint: EdTheme.lane(ReplayEdit.video))
            HStack(spacing: 8) {
                ForEach(ReplayLook.allCases) { l in
                    Button { model.setLook(l) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: l.symbol).font(.system(size: 17))
                            Text(l.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                        }
                        .frame(width: 74, height: 56)
                        .background(RoundedRectangle(cornerRadius: 10).fill(look == l ? EdTheme.accent.opacity(0.3) : Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(look == l ? EdTheme.accent : .clear, lineWidth: 1.5))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            FadeSlider(title: String(localized: "Fade in from black"), value: fadeIn, maxValue: maxFade) { model.setFade(audio: false, fadeIn: $0, record: false) } began: { model.checkpoint() }
            FadeSlider(title: String(localized: "Fade out to black"), value: fadeOut, maxValue: maxFade) { model.setFade(audio: false, fadeOut: $0, record: false) } began: { model.checkpoint() }
            if look != .none || fadeIn > 0 || fadeOut > 0 {
                EdToolButton(title: String(localized: "Remove effect"), symbol: "xmark.circle", tint: EdTheme.danger) {
                    model.setLook(.none)
                    model.setFade(audio: false, fadeIn: 0, fadeOut: 0)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// Sound level of the selected parts (with the video's sound when it is not split off).
struct VolumePanel: View {
    var model: ReplayEditorModel
    var body: some View {
        let segs = model.selectedSegments(video: false)
        let gain = segs.first?.gain ?? 1
        let fadeIn = segs.first?.fadeIn ?? 0, fadeOut = segs.first?.fadeOut ?? 0
        let maxFade = min(5, segs.map(\.length).min() ?? 5)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                PanelTitle(title: String(localized: "Volume"), symbol: "speaker.wave.2.fill", tint: EdTheme.lane(ReplayEdit.system))
                Text(EdTheme.percent(gain)).font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(gain == 0 ? EdTheme.danger : gain > 1 ? .orange : .primary)
                    .fixedSize()
            }
            Slider(value: Binding(get: { gain * 100 }, set: { model.setGain($0 / 100, record: false) }), in: 0...400, step: 5) { editing in
                if editing { model.checkpoint() }
            }
            .tint(EdTheme.accent)
            HStack(spacing: 6) {
                ForEach([0.0, 0.5, 1, 1.5, 2], id: \.self) { v in
                    Button { model.setGain(v) } label: {
                        Text(v == 0 ? String(localized: "Muted") : EdTheme.percent(v))
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7).fill(abs(gain - v) < 0.001 ? EdTheme.accent : Color.white.opacity(0.07)))
                            .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
            FadeSlider(title: String(localized: "Fade in"), value: fadeIn, maxValue: maxFade) { model.setFade(audio: true, fadeIn: $0, record: false) } began: { model.checkpoint() }
            FadeSlider(title: String(localized: "Fade out"), value: fadeOut, maxValue: maxFade) { model.setFade(audio: true, fadeOut: $0, record: false) } began: { model.checkpoint() }
        }
        .padding(16)
        .frame(width: 330)
    }
}

struct FadeSlider: View {
    var title: String
    var value: Double
    var maxValue: Double
    var set: (Double) -> Void
    var began: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Slider(value: Binding(get: { min(value, max(0.1, maxValue)) }, set: set), in: 0...max(0.1, maxValue), step: 0.1) { editing in
                if editing { began() }
            }
            .tint(EdTheme.accent)
            Text(EdTheme.seconds(value)).font(.system(size: 11, weight: .medium).monospacedDigit()).frame(width: 44, alignment: .trailing)
        }
    }
}

/// "?" in the time line bar: the shortcuts, out of the way until asked for.
struct HelpButton: View {
    @ViewState private var open = false
    var body: some View {
        EdIconButton(symbol: "questionmark", size: 28, help: String(localized: "Shortcuts")) { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    tip(String(localized: "Right click"), String(localized: "the part's effect and volume"))
                    tip(String(localized: "Click / drag"), String(localized: "select a part or a range (Shift: add)"))
                    tip(String(localized: "Top ruler"), String(localized: "move the playhead"))
                    tip("S · ⌫ · M", String(localized: "cut · delete · mute"))
                    tip(String(localized: "Space"), String(localized: "play / pause"))
                    tip(String(localized: "Shift + scroll"), String(localized: "forward / back"))
                    tip(String(localized: "Ctrl + scroll"), String(localized: "zoom in / out"))
                    tip("⌘Z · ⌘S", String(localized: "undo · export"))
                }
                .padding(16)
            }
    }
    private func tip(_ key: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Text(key).font(.system(size: 11.5, weight: .semibold)).frame(width: 104, alignment: .trailing)
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
    }
}

/// Catches right clicks (and Ctrl+click) over the time line: the click point in view coordinates (top left origin).
struct RightClickCatcher: NSViewRepresentable {
    var handler: (CGPoint, NSView) -> Void

    final class CatcherView: NSView {
        var handler: ((CGPoint, NSView) -> Void)?
        private var monitor: Any?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] e in
                guard let self, let w = self.window, e.window === w else { return e }
                if e.type == .leftMouseDown && !e.modifierFlags.contains(.control) { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return e }
                let h = self.handler
                DispatchQueue.main.async { h?(p, self) }
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.handler = handler
        return v
    }
    func updateNSView(_ v: CatcherView, context: Context) { v.handler = handler }
}

/// The right-click menu: our own look (coloured icons, delete in red) instead of the system menu.
struct PartMenu: View {
    var model: ReplayEditorModel
    var lane: Int
    var gap: Int?
    /// Opens another panel in the same place.
    var open: (EdPanelKind) -> Void
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let gap {
                row(String(localized: "Add back to the video"), String(localized: "The deleted part comes back"), "arrow.uturn.backward", EdTheme.accent) {
                    close(); model.setRemoved(false)
                }
                if model.openGaps.contains(gap) {
                    row(String(localized: "Close the gap"), String(localized: "The parts on the right slide left"), "arrow.left.to.line", EdTheme.lane(ReplayEdit.system)) {
                        close(); model.closeGap(index: gap)
                    }
                }
            } else {
                if lane == ReplayEdit.video {
                    row(String(localized: "Effects"), String(localized: "Blur, darken, pixelate…"), "wand.and.stars", EdTheme.lane(ReplayEdit.video)) { open(.effects) }
                }
                if model.hasAudioSelection {
                    row(String(localized: "Volume"), String(localized: "Lower, raise or mute"), "speaker.wave.2.fill", EdTheme.lane(ReplayEdit.system)) { open(.volume) }
                }
                Divider().overlay(EdTheme.line).padding(.vertical, 4).padding(.horizontal, 8)
                row(String(localized: "Delete"), lane == ReplayEdit.video ? String(localized: "A gap stays in its place") : String(localized: "This part is muted"), "trash.fill", EdTheme.danger, danger: true) {
                    close(); model.deleteSelection()
                }
            }
        }
        .padding(6)
        .frame(width: 250)
    }

    private func row(_ title: String, _ detail: String, _ symbol: String, _ tint: Color, danger: Bool = false,
                     _ action: @escaping () -> Void) -> some View {
        MenuRow(title: title, detail: detail, symbol: symbol, tint: tint, danger: danger, action: action)
    }
}

struct MenuRow: View {
    var title: String
    var detail: String
    var symbol: String
    var tint: Color
    var danger = false
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(tint.gradient))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(danger ? EdTheme.danger : .primary)
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if !danger { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9).fill(hover ? (danger ? EdTheme.danger.opacity(0.16) : Color.white.opacity(0.08)) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A small label on a part (its effect or its sound level); a click opens its panel.
struct PartChip: View {
    var text: String?
    var symbol: String
    var tint: Color = .white
    var help: String
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
                if let text { Text(text).font(.system(size: 10, weight: .bold)).lineLimit(1) }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6).frame(height: 18)
            .background(Capsule().fill(Color.black.opacity(hover ? 0.85 : 0.62)))
            .overlay(Capsule().stroke(Color.white.opacity(hover ? 0.5 : 0.15), lineWidth: 1))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

// MARK: - Timeline

struct TimelineLayout {
    static let ruler = 26.0
    static let gap = 6.0
    static let headerWidth = 168.0
    /// Height of the sound strip at the bottom of the video row (sound not split off).
    static let soundStrip = 22.0
    let lanes: [Int]
    /// The video row carries its sound (one row).
    var combinedSound = false

    func height(_ lane: Int) -> Double { lane == ReplayEdit.video ? (combinedSound ? 88 : 70) : 56 }

    func y(_ lane: Int) -> Double {
        var y = Self.ruler + Self.gap
        for l in lanes {
            if l == lane { return y }
            y += height(l) + Self.gap
        }
        return y
    }

    var total: Double { lanes.reduce(Self.ruler + Self.gap) { $0 + height($1) + Self.gap } }

    func lane(atY y: Double) -> Int? {
        lanes.first { y >= self.y($0) - Self.gap / 2 && y < self.y($0) + height($0) + Self.gap / 2 }
    }
}

/// Catches the scroll wheel over the time line: Shift + scroll moves it sideways, Ctrl (or ⌘) + scroll zooms around
/// the pointer. Other scrolling passes through.
struct ScrollCatcher: NSViewRepresentable {
    /// (pointer x in the view, event) → true when handled.
    var handler: (Double, NSEvent) -> Bool

    final class CatcherView: NSView {
        var handler: ((Double, NSEvent) -> Bool)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, let w = self.window, e.window === w else { return e }
                let flags = e.modifierFlags.intersection([.shift, .control, .command])
                guard !flags.isEmpty else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return e }
                return self.handler?(Double(p.x), e) == true ? nil : e
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.handler = handler
        return v
    }
    func updateNSView(_ v: CatcherView, context: Context) { v.handler = handler }
}

struct TimelinePanel: View {
    var model: ReplayEditorModel
    @ViewState private var zoom = 1.0
    @ViewState private var scroll = ScrollPosition()
    @ViewState private var offset = 0.0
    @ViewState private var visible = 800.0

    var body: some View {
        let layout = TimelineLayout(lanes: model.lanesShown, combinedSound: !model.audioSplit && model.hasAudio)
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(EdTheme.line)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: TimelineLayout.ruler + TimelineLayout.gap)
                    ForEach(layout.lanes, id: \.self) { lane in
                        LaneHeader(model: model, lane: lane).frame(height: layout.height(lane))
                        Color.clear.frame(height: TimelineLayout.gap)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: TimelineLayout.headerWidth)
                .padding(.leading, 10)
                GeometryReader { geo in
                    let width = contentWidth(geo.size.width)
                    ScrollView(.horizontal, showsIndicators: zoom > 1.01) {
                        TimelineTracks(model: model, width: width, layout: layout)
                            .frame(width: width, height: layout.total)
                            .padding(.horizontal, 10)
                    }
                    .scrollPosition($scroll)
                    .onScrollGeometryChange(for: Double.self, of: { $0.contentOffset.x }) { _, x in offset = x }
                    .onAppear { visible = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in visible = w }
                    .background(FollowPlayhead(model: model, width: width, offset: offset, visible: visible, scroll: $scroll))
                    .overlay(ScrollCatcher { x, e in wheel(x: x, event: e) })
                }
            }
            .frame(height: layout.total + 16)
        }
        .background(EdTheme.panel)
    }

    private func contentWidth(_ viewWidth: Double) -> Double { max(100, (viewWidth - 20) * zoom) }

    /// Shift + scroll: sideways. Ctrl/⌘ + scroll: zoom, keeping the moment under the pointer where it is.
    private func wheel(x: Double, event e: NSEvent) -> Bool {
        let dy = Double(e.scrollingDeltaY), dx = Double(e.scrollingDeltaX)
        let width = contentWidth(visible)
        if e.modifierFlags.contains(.control) || e.modifierFlags.contains(.command) {
            let d = abs(dy) >= abs(dx) ? dy : dx
            guard d != 0 else { return true }
            let factor = exp(d * (e.hasPreciseScrollingDeltas ? 0.01 : 0.08))
            let newZoom = min(maxZoom, max(1, zoom * factor))
            guard abs(newZoom - zoom) > 0.0001 else { return true }
            let frac = min(1, max(0, (offset + x - 10) / width))
            let newWidth = contentWidth(visible) / zoom * newZoom
            zoom = newZoom
            let target = max(0, frac * newWidth + 10 - x)
            DispatchQueue.main.async { scroll.scrollTo(x: target) }
            return true
        }
        if e.modifierFlags.contains(.shift) {
            // A mouse wheel with Shift already arrives sideways (deltaX); a trackpad moves up/down.
            let d = abs(dy) >= abs(dx) ? dy : dx
            let step = e.hasPreciseScrollingDeltas ? d : d * 12
            let maxOffset = max(0, width + 20 - visible)
            scroll.scrollTo(x: min(maxOffset, max(0, offset - step)))
            return true
        }
        return false
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            EdToolButton(title: String(localized: "Cut"), symbol: "scissors", help: String(localized: "Cut in two at the playhead (S)")) { model.splitAtPlayhead() }
            EdToolButton(title: String(localized: "Delete"), symbol: "trash", tint: EdTheme.danger, help: String(localized: "Delete the selected part (⌫)")) { model.deleteSelection() }
                .disabled(model.selection.isEmpty)
            if model.hasAudio {
                EdToolButton(title: model.audioSplit ? String(localized: "Join sounds") : String(localized: "Split sounds"),
                             symbol: model.audioSplit ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                             tint: model.audioSplit ? EdTheme.accent : .white,
                             help: model.audioSplit ? String(localized: "Show system sound and the microphone inside the video again")
                                                    : String(localized: "Edit system sound and the microphone on separate rows")) { model.toggleAudioSplit() }
            }
            Text("Right click: effect and sound").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 6)
            Spacer(minLength: 8)
            Text("Result \(ReplayFormat.clock(model.resultDuration))").font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary).padding(.trailing, 6)
            EdIconButton(symbol: "minus.magnifyingglass", size: 28, help: String(localized: "Zoom out (Ctrl+scroll)")) { zoom = max(1, zoom / 1.5) }
            EdIconButton(symbol: "plus.magnifyingglass", size: 28, help: String(localized: "Zoom in (Ctrl+scroll)")) { zoom = min(maxZoom, zoom * 1.5) }
            EdIconButton(symbol: "arrow.left.and.right", size: 28, help: String(localized: "Show the whole video")) { zoom = 1 }
            HelpButton()
        }
        .padding(.horizontal, 14).frame(height: 48)
    }

    private var maxZoom: Double { max(2, min(60, model.edit.timeline.length / 3)) }
}

/// Keeps the playhead in view while playing (its own view: only it follows the time 30× a second).
struct FollowPlayhead: View {
    var model: ReplayEditorModel
    var width: Double
    var offset: Double
    var visible: Double
    @Binding var scroll: ScrollPosition
    var body: some View {
        let map = model.edit.timeline
        Color.clear
            .onChange(of: model.currentTime) { _, t in
                guard model.isPlaying, map.length > 0, width > visible + 1 else { return }
                let px = map.position(t) / map.length * width + 10
                if px > offset + visible - 40 || px < offset { scroll.scrollTo(x: max(0, px - 60)) }
            }
    }
}

struct LaneHeader: View {
    var model: ReplayEditorModel
    var lane: Int
    var body: some View {
        let muted = model.edit.laneMuted[lane]
        HStack(spacing: 8) {
            Image(systemName: EdTheme.symbol(lane)).font(.system(size: 13)).foregroundStyle(EdTheme.lane(lane)).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(lane == ReplayEdit.video && !model.audioSplit && model.hasAudio ? "Video" : ReplayEditorModel.laneName(lane))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if lane == ReplayEdit.video && !model.audioSplit && model.hasAudio {
                    Text("picture + sound").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if lane != ReplayEdit.video {
                Button { model.toggleLaneMute(lane) } label: {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2")
                        .font(.system(size: 11))
                        .foregroundStyle(muted ? EdTheme.danger : .secondary)
                        .frame(width: 24, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(muted ? EdTheme.danger.opacity(0.2) : Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help(muted ? String(localized: "Unmute the layer") : String(localized: "Mute the whole layer"))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(EdTheme.raised))
        .contentShape(Rectangle())
        .onTapGesture {
            // A click on the header selects the whole layer (shift: adds it).
            if NSEvent.modifierFlags.contains(.shift) {
                model.selectRange(lane: lane, from: 0, to: model.duration, additive: true)
            } else {
                model.selectAll(lane: lane)
            }
        }
        .help("Click: select this whole layer")
    }
}

struct TimelineTracks: View {
    var model: ReplayEditorModel
    var width: Double
    var layout: TimelineLayout

    enum Drag: Equatable {
        case scrub
        case boundary(lane: Int, index: Int)
        case trimStart, trimEnd
        case pending(lane: Int, origin: Double, additive: Bool)
        case range(lane: Int, origin: Double, additive: Bool)
        case idle
    }
    @ViewState private var drag: Drag?
    /// The time line as it was when a drag began: trimming can close or open room, and the pointer must keep meaning
    /// the same moment while the drag lasts.
    @ViewState private var dragMap: ReplayTimelineMap?
    /// The open small panel (effects / sound level) and where it points.
    @ViewState private var panel: EdPanel?

    private var liveMap: ReplayTimelineMap { model.edit.timeline }
    private var map: ReplayTimelineMap { dragMap ?? liveMap }

    private func x(_ t: Double, _ m: ReplayTimelineMap) -> Double { m.length > 0 ? m.position(t) / m.length * width : 0 }
    private func t(_ x: Double) -> Double {
        let m = map
        guard m.length > 0 else { return 0 }
        return min(max(0, m.time(min(max(0, x), width) / width * m.length)), model.duration)
    }

    var body: some View {
        // Read here (not inside the Canvas) so a change redraws it; the time is not read: the playhead is its own view.
        let edit = model.edit
        let tl = edit.timeline
        let thumbs = model.thumbnails
        let waves = [[], model.waveSystem, model.waveMic] as [[Float]]
        let sel = model.selection
        let duration = model.duration
        let w = width
        let layout = layout
        let aspect = model.videoSize.height > 0 ? model.videoSize.width / model.videoSize.height : 16 / 9
        let gaps = model.openGaps
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                Self.draw(ctx: ctx, size: size, duration: duration, map: tl, width: w, layout: layout, edit: edit, thumbs: thumbs,
                          aspect: aspect, waves: waves, selection: sel)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    if p.y > TimelineLayout.ruler, let lane = layout.lane(atY: p.y), hit(lane: lane, x: p.x) != nil {
                        NSCursor.resizeLeftRight.set()
                    } else {
                        NSCursor.arrow.set()
                    }
                case .ended:
                    NSCursor.arrow.set()
                }
            }
            // A button in the middle of each gap: closes it (the parts on the right move left).
            ForEach(gaps, id: \.self) { i in
                let s = edit.lanes[ReplayEdit.video][i]
                let x0 = x(s.start, tl), x1 = x(s.end, tl)
                if x1 - x0 >= 26 {
                    GapButton { model.closeGap(index: i) }
                        .position(x: (x0 + x1) / 2, y: layout.y(ReplayEdit.video) + layout.height(ReplayEdit.video) / 2)
                }
            }
            chips(edit: edit, map: tl)
            Playhead(model: model, width: w, height: layout.total)
                .allowsHitTesting(false)
            // Anchor of the small panel.
            Color.clear.frame(width: 1, height: 1)
                .popover(isPresented: Binding(get: { panel != nil }, set: { if !$0 { panel = nil } }), arrowEdge: .top) {
                    switch panel?.kind {
                    case .effects: EffectsPanel(model: model)
                    case .volume: VolumePanel(model: model)
                    case .menu(let lane, let gap):
                        PartMenu(model: model, lane: lane, gap: gap,
                                 open: { kind in if let at = panel?.at { panel = EdPanel(kind: kind, at: at) } },
                                 close: { panel = nil })
                    case nil: EmptyView()
                    }
                }
                .position(x: panel?.at.x ?? 0, y: panel?.at.y ?? 0)
                .allowsHitTesting(false)
        }
        .overlay(RightClickCatcher { p, view in rightClick(at: p, in: view) })
    }

    // MARK: Chips and right click

    /// Effect / sound labels on the parts: they show what was done, and a click opens it to change or remove.
    @ViewBuilder private func chips(edit: ReplayEdit, map: ReplayTimelineMap) -> some View {
        let combined = layout.combinedSound
        ForEach(layout.lanes, id: \.self) { lane in
            let segs = edit.lanes[lane]
            ForEach(segs.indices, id: \.self) { i in
                let s = segs[i]
                let x0 = x(s.start, map), x1 = x(s.end, map)
                let wide = x1 - x0
                let y0 = layout.y(lane) + 5
                if wide > 34 && !(lane == ReplayEdit.video && s.removed) && !(lane != ReplayEdit.video && edit.isRemoved(at: (s.start + s.end) / 2)) {
                    HStack(spacing: 4) {
                        if lane == ReplayEdit.video && (s.look != .none || s.fadeIn > 0.01 || s.fadeOut > 0.01) {
                            let label = s.look != .none ? s.look.title : String(localized: "Fade")
                            PartChip(text: wide > 120 ? label : nil, symbol: s.look != .none ? s.look.symbol : "circle.lefthalf.filled",
                                     help: String(localized: "Effect: \(label) — click to change or remove it")) {
                                open(.effects, lane: lane, at: s, x: x0 + 10, y: y0 + 20)
                            }
                        }
                        if let g = soundLevel(edit: edit, lane: lane, seg: s, combined: combined) {
                            PartChip(text: wide > 90 ? (g <= 0.001 ? String(localized: "Muted") : EdTheme.percent(g)) : nil,
                                     symbol: g <= 0.001 ? "speaker.slash.fill" : g > 1 ? "speaker.wave.3.fill" : "speaker.wave.1.fill",
                                     tint: g <= 0.001 ? EdTheme.danger : g > 1 ? .orange : .white,
                                     help: String(localized: "Volume — click to change it")) {
                                open(.volume, lane: lane, at: s, x: x0 + 10, y: y0 + 20)
                            }
                        }
                    }
                    .frame(maxWidth: max(0, wide - 12), alignment: .leading)
                    .clipped()
                    .offset(x: x0 + 6, y: y0)
                }
            }
        }
    }

    /// The sound level a part shows a label for (nil: unchanged, 100 %).
    private func soundLevel(edit: ReplayEdit, lane: Int, seg s: ReplaySegment, combined: Bool) -> Double? {
        if lane != ReplayEdit.video {
            let g = edit.laneMuted[lane] ? 0 : s.gain
            return abs(g - 1) > 0.001 ? g : nil
        }
        guard combined, !s.removed else { return nil }
        // Video row with its sound: the level of the sound under this part, when all of it is the same.
        let under = model.lanesPresent.filter { $0 != ReplayEdit.video }.flatMap { l in
            edit.lanes[l].filter { $0.end > s.start + 0.0005 && $0.start < s.end - 0.0005 }.map { edit.laneMuted[l] ? 0 : $0.gain }
        }
        guard let first = under.first, under.allSatisfy({ abs($0 - first) < 0.001 }), abs(first - 1) > 0.001 else { return nil }
        return first
    }

    private func open(_ kind: EdPanelKind, lane: Int, at s: ReplaySegment, x px: Double, y py: Double) {
        let mid = (s.start + s.end) / 2
        if !model.selection.contains(where: { $0.lane == lane && $0.start <= mid && $0.end >= mid }) {
            model.selectSegment(lane: lane, at: mid, additive: false)
        }
        panel = EdPanel(kind: kind, at: CGPoint(x: px, y: py))
    }

    /// Right click on a part: select it (unless it is already in the selection) and show our menu there.
    private func rightClick(at p: CGPoint, in view: NSView) {
        guard p.y > TimelineLayout.ruler, let lane = layout.lane(atY: p.y) else { return }
        let tt = t(p.x)
        let segs = model.edit.lanes[lane]
        guard let i = model.edit.index(lane: lane, at: tt) else { return }
        let gap = lane == ReplayEdit.video && segs[i].removed ? i : nil
        if gap != nil || !model.selection.contains(where: { $0.lane == lane && $0.start <= tt && $0.end >= tt }) {
            model.selectSegment(lane: lane, at: tt, additive: false)
        }
        panel = EdPanel(kind: .menu(lane: lane, gap: gap), at: CGPoint(x: p.x, y: p.y))
    }

    /// A split point or a trim handle under `x` on `lane`.
    private func hit(lane: Int, x px: Double) -> Drag? {
        let m = liveMap
        if lane == ReplayEdit.video {
            if abs(px - x(model.edit.trimStart, m)) <= 7 { return .trimStart }
            if abs(px - x(model.edit.trimEnd, m)) <= 7 { return .trimEnd }
        }
        let segs = model.edit.lanes[lane]
        for i in 1..<max(1, segs.count) where abs(px - x(segs[i].start, m)) <= 5 {
            // Not next to a closed gap (it has no room to be dragged in).
            if lane == ReplayEdit.video && (segs[i].collapsed || segs[i - 1].collapsed) { continue }
            return .boundary(lane: lane, index: i)
        }
        return nil
    }

    private func changed(_ g: DragGesture.Value) {
        if drag == nil {
            dragMap = liveMap
            let y = g.startLocation.y
            if y < TimelineLayout.ruler {
                // Only the ruler moves the playhead.
                drag = .scrub
                if model.isPlaying { model.togglePlay() }
            } else if let lane = layout.lane(atY: y) {
                if let h = hit(lane: lane, x: g.startLocation.x) {
                    model.checkpoint()
                    drag = h
                } else {
                    drag = .pending(lane: lane, origin: t(g.startLocation.x), additive: NSEvent.modifierFlags.contains(.shift))
                }
            } else {
                drag = .idle
            }
        }
        switch drag {
        case .scrub:
            model.seek(t(g.location.x))
        case .boundary(let lane, let index):
            model.moveBoundary(lane: lane, index: index, to: t(g.location.x))
        case .trimStart:
            model.setTrimStart(t(g.location.x))
        case .trimEnd:
            model.setTrimEnd(t(g.location.x))
        case .pending(let lane, let origin, let additive):
            if abs(g.translation.width) > 4 {
                drag = .range(lane: lane, origin: origin, additive: additive)
                model.selectRange(lane: lane, from: origin, to: t(g.location.x), additive: additive)
            }
        case .range(let lane, let origin, let additive):
            model.selectRange(lane: lane, from: origin, to: t(g.location.x), additive: additive)
        case .idle, nil:
            break
        }
    }

    private func ended(_ g: DragGesture.Value) {
        if case .pending(let lane, let origin, let additive) = drag {
            // A click (shift: adds) selects the piece; the playhead stays where it is (the ruler moves it).
            model.selectSegment(lane: lane, at: origin, additive: additive)
        }
        drag = nil
        dragMap = nil
    }

    // MARK: Drawing

    static func draw(ctx: GraphicsContext, size: CGSize, duration: Double, map: ReplayTimelineMap, width: Double, layout: TimelineLayout,
                     edit: ReplayEdit, thumbs: [CGImage], aspect: Double, waves: [[Float]], selection: [ReplaySelection]) {
        guard duration > 0, map.length > 0 else { return }
        let length = map.length
        func x(_ t: Double) -> Double { map.position(t) / length * width }
        /// Source time at a time line x.
        func src(_ px: Double) -> Double { map.time(px / width * length) }
        let pps = width / length

        // Ruler (time line positions: with gaps closed, the time of the result)
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first(where: { $0 * pps >= 80 }) ?? 3600
        let minor = step / 5
        var i = 0
        while Double(i) * minor <= length + 0.0001 {
            // Counted, not summed (adding 0.4 again and again drifted: 4 s read "0:03").
            let tick = Double(i) * minor
            let px = tick * pps
            let major = i % 5 == 0
            ctx.fill(Path(CGRect(x: px, y: TimelineLayout.ruler - (major ? 9 : 4), width: 1, height: major ? 9 : 4)),
                     with: .color(.white.opacity(major ? 0.35 : 0.15)))
            if major {
                ctx.draw(Text(ReplayFormat.clock(tick + 0.0005, tenths: step < 1)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: px + 4, y: 3), anchor: .topLeading)
            }
            i += 1
        }

        for lane in layout.lanes {
            let y = layout.y(lane), h = layout.height(lane)
            let color = EdTheme.lane(lane)
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: width, height: h), cornerRadius: 9), with: .color(.white.opacity(0.025)))
            for s in edit.lanes[lane] {
                let x0 = x(s.start), x1 = x(s.end)
                guard x1 - x0 > 0.5 else { continue }   // a closed gap takes no room
                let r = CGRect(x: x0 + 1, y: y + 1, width: max(2, x1 - x0 - 2), height: h - 2)
                let shape = Path(roundedRect: r, cornerRadius: 8)
                if lane == ReplayEdit.video && s.removed {
                    // Deleted: an empty gap, nothing of the picture left in it.
                    ctx.stroke(shape, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    continue
                }
                if lane == ReplayEdit.video {
                    drawVideo(ctx: ctx, seg: s, rect: r, shape: shape, thumbs: thumbs, aspect: aspect, duration: duration, width: width,
                              src: src, sound: layout.combinedSound ? (edit, waves) : nil)
                } else {
                    drawAudio(ctx: ctx, seg: s, lane: lane, rect: r, shape: shape, edit: edit, wave: waves[lane], duration: duration, src: src)
                }
                // Fades: a dark wedge at each end.
                var inner = ctx
                inner.clip(to: shape)
                let fi = s.fadeIn * pps, fo = s.fadeOut * pps
                if s.fadeIn > 0.01 {
                    var p = Path()
                    p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + fi, y: r.minY))
                    p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
                    inner.fill(p, with: .color(.black.opacity(0.45)))
                    var l = Path(); l.move(to: CGPoint(x: r.minX, y: r.maxY)); l.addLine(to: CGPoint(x: r.minX + fi, y: r.minY))
                    inner.stroke(l, with: .color(.white.opacity(0.8)), lineWidth: 1.2)
                }
                if s.fadeOut > 0.01 {
                    var p = Path()
                    p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX - fo, y: r.minY))
                    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
                    inner.fill(p, with: .color(.black.opacity(0.45)))
                    var l = Path(); l.move(to: CGPoint(x: r.maxX, y: r.maxY)); l.addLine(to: CGPoint(x: r.maxX - fo, y: r.minY))
                    inner.stroke(l, with: .color(.white.opacity(0.8)), lineWidth: 1.2)
                }
                ctx.stroke(shape, with: .color(color.opacity(0.75)), lineWidth: 1)
            }
        }

        // Gaps of deleted picture parts: the sound rows under them are empty too (cut with the picture).
        for s in edit.lanes[ReplayEdit.video] where s.removed {
            let x0 = x(s.start), x1 = x(s.end)
            guard x1 - x0 > 0.5 else { continue }
            for lane in layout.lanes where lane != ReplayEdit.video {
                let r = CGRect(x: x0, y: layout.y(lane), width: x1 - x0, height: layout.height(lane))
                ctx.fill(Path(r), with: .color(EdTheme.panel))
                ctx.fill(Path(r), with: .color(.white.opacity(0.025)))
                ctx.stroke(Path(roundedRect: r.insetBy(dx: 1, dy: 1), cornerRadius: 8), with: .color(.white.opacity(0.14)),
                           style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
        }

        // Trim handles at both ends of what is kept.
        let vy = layout.y(ReplayEdit.video), vh = layout.height(ReplayEdit.video)
        for (t, left) in [(edit.trimStart, true), (edit.trimEnd, false)] {
            let hx = left ? x(t) : x(t) - 9
            let r = CGRect(x: hx, y: vy, width: 9, height: vh)
            ctx.fill(Path(roundedRect: r, cornerRadius: 4), with: .color(.white))
            ctx.fill(Path(roundedRect: CGRect(x: r.midX - 1, y: r.midY - 9, width: 2, height: 18), cornerRadius: 1), with: .color(.black.opacity(0.55)))
        }

        // Selection
        for s in selection where layout.lanes.contains(s.lane) {
            let r = CGRect(x: x(s.start), y: layout.y(s.lane), width: max(2, x(s.end) - x(s.start)), height: layout.height(s.lane))
            let p = Path(roundedRect: r, cornerRadius: 8)
            ctx.fill(p, with: .color(EdTheme.accent.opacity(0.22)))
            ctx.stroke(p, with: .color(.white), lineWidth: 2.5)
        }
    }

    static func drawVideo(ctx: GraphicsContext, seg s: ReplaySegment, rect r: CGRect, shape: Path, thumbs: [CGImage], aspect: Double,
                          duration: Double, width: Double, src: (Double) -> Double, sound: (ReplayEdit, [[Float]])?) {
        var inner = ctx
        inner.clip(to: shape)
        inner.fill(shape, with: .color(EdTheme.lane(ReplayEdit.video).opacity(0.18)))
        let strip = sound != nil ? TimelineLayout.soundStrip : 0
        let pic = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - strip)
        if !thumbs.isEmpty {
            let tileW = max(24, pic.height * aspect)
            // Tiles on a fixed grid of the time line; each shows the moment under its middle.
            var tx = floor(pic.minX / tileW) * tileW
            while tx < pic.maxX {
                let t = min(max(src(tx + tileW / 2), s.start), s.end)
                let idx = min(thumbs.count - 1, max(0, Int(t / duration * Double(thumbs.count))))
                inner.draw(Image(decorative: thumbs[idx], scale: 1), in: CGRect(x: tx, y: pic.minY, width: tileW, height: pic.height))
                tx += tileW
            }
        }
        switch s.look {
        case .none: break
        case .black: inner.fill(Path(pic), with: .color(.black.opacity(0.78)))
        case .blur: inner.fill(Path(pic), with: .color(.white.opacity(0.22)))
        case .pixelate: inner.fill(Path(pic), with: .color(EdTheme.accent.opacity(0.3)))
        }
        if let (edit, waves) = sound {
            // The video's own sound: both layers together, drawn as they will sound.
            let band = CGRect(x: r.minX, y: r.maxY - strip, width: r.width, height: strip)
            inner.fill(Path(band), with: .color(.black.opacity(0.55)))
            var path = Path()
            let mid = band.midY
            var px = max(band.minX, 0)
            while px < band.maxX {
                let tt = src(px)
                var v = 0.0
                for lane in [ReplayEdit.system, ReplayEdit.mic] where !waves[lane].isEmpty {
                    let w = waves[lane]
                    let b = min(w.count - 1, max(0, Int(tt / duration * Double(w.count))))
                    v = max(v, Double(w[b]) * Double(edit.audioGain(lane: lane, at: tt)))
                }
                let hh = min(1, v) * (band.height / 2 - 3)
                path.addRect(CGRect(x: px, y: mid - hh, width: 1.4, height: max(0.6, hh * 2)))
                px += 2
            }
            inner.fill(path, with: .color(EdTheme.lane(ReplayEdit.system).opacity(0.9)))
        }
    }

    static func drawAudio(ctx: GraphicsContext, seg s: ReplaySegment, lane: Int, rect r: CGRect, shape: Path, edit: ReplayEdit, wave: [Float],
                          duration: Double, src: (Double) -> Double) {
        let color = EdTheme.lane(lane)
        let muted = s.gain <= 0.001 || edit.laneMuted[lane]
        var inner = ctx
        inner.clip(to: shape)
        inner.fill(shape, with: .color(color.opacity(muted ? 0.06 : 0.16)))
        if !wave.isEmpty {
            var path = Path()
            let mid = r.midY
            var px = max(r.minX, 0)
            while px < r.maxX {
                let tt = src(px)
                let b = min(wave.count - 1, max(0, Int(tt / duration * Double(wave.count))))
                // Drawn as it will sound: volume, mute and fades included.
                let g = Double(edit.audioGain(lane: lane, at: tt))
                let hh = min(1, Double(wave[b]) * g) * (r.height / 2 - 4)
                path.addRect(CGRect(x: px, y: mid - hh, width: 1.4, height: max(0.6, hh * 2)))
                px += 2
            }
            inner.fill(path, with: .color(muted ? Color.white.opacity(0.18) : color.opacity(0.9)))
        }
    }

    static func badge(_ ctx: GraphicsContext, text: String?, symbol: String, at p: CGPoint, tint: Color = .white) {
        let label = text.map { Text(Image(systemName: symbol)) + Text(" " + $0) } ?? Text(Image(systemName: symbol))
        let resolved = ctx.resolve(label.font(.system(size: 10, weight: .bold)).foregroundStyle(tint))
        let sz = resolved.measure(in: CGSize(width: 300, height: 30))
        let bg = CGRect(x: p.x, y: p.y, width: sz.width + 10, height: sz.height + 4)
        ctx.fill(Path(roundedRect: bg, cornerRadius: 5), with: .color(.black.opacity(0.6)))
        ctx.draw(resolved, at: CGPoint(x: p.x + 5, y: p.y + 2), anchor: .topLeading)
    }
}

/// The round button in the middle of a gap.
struct GapButton: View {
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.left.to.line")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(hover ? EdTheme.accent : Color.white.opacity(0.16)))
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                .contentShape(Circle())
                .scaleEffect(hover ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Close the gap: the parts on the right slide left and stick to the previous one (to the start if there's nothing on the left)")
    }
}

struct Playhead: View {
    var model: ReplayEditorModel
    var width: Double
    var height: Double
    var body: some View {
        let map = model.edit.timeline
        let px = map.length > 0 ? map.position(model.currentTime) / map.length * width : 0
        ZStack(alignment: .top) {
            Rectangle().fill(Color.white).frame(width: 2, height: height)
            Capsule().fill(Color.white).frame(width: 12, height: 20).offset(y: 2)
        }
        .frame(width: 12)
        .offset(x: px - 6)
    }
}

// MARK: - Saving

enum SaveSheetMode: String, Identifiable {
    case remembered, once
    var id: String { rawValue }
}

/// Starts writing the result in the background and closes the editor at once.
@MainActor
func saveAndClose(_ model: ReplayEditorModel, _ settings: ReplayEditorModel.ExportSettings) {
    guard model.save(settings) else { return }
    ReplayEditorWindows.close(model.url)
}

/// "Save" with the remembered settings, and a small arrow beside it: save this clip once with other settings.
struct SaveButton: View {
    var model: ReplayEditorModel
    @Binding var sheet: SaveSheetMode?
    @ViewState private var hoverMain = false
    @ViewState private var hoverArrow = false
    @ViewState private var showMenu = false
    var body: some View {
        let enabled = model.canSave
        HStack(spacing: 0) {
            Button { saveAndClose(model, model.exportSettings) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 12, weight: .semibold))
                    Text("Save").font(.system(size: 12, weight: .semibold))
                }
                .padding(.leading, 12).padding(.trailing, 10).frame(height: 30)
                .background(Color.white.opacity(hoverMain && enabled ? 0.12 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoverMain = $0 }
            .help("Save with the options in settings and close (⌘S)")
            Rectangle().fill(Color.white.opacity(0.28)).frame(width: 1, height: 18)
            Button { showMenu = true } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    .frame(width: 26, height: 30)
                    .background(Color.white.opacity(hoverArrow && enabled ? 0.12 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoverArrow = $0 }
            .help("Save with settings just for this clip")
            .popover(isPresented: $showMenu, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    SaveMenuRow(symbol: "slider.horizontal.3", tint: EdTheme.accent, title: String(localized: "Save with settings just for this clip…"),
                            detail: String(localized: "Settings are asked; they apply only to this clip and aren't remembered")) {
                        showMenu = false
                        sheet = .once
                    }
                    SaveMenuRow(symbol: "gearshape", tint: .white.opacity(0.8), title: String(localized: "Save settings…"),
                            detail: String(localized: "The settings the Save button uses every time")) {
                        showMenu = false
                        sheet = .remembered
                    }
                }
                .padding(6)
                .frame(width: 330)
                .preferredColorScheme(.dark)
            }
        }
        .foregroundStyle(Color.white.opacity(enabled ? 1 : 0.5))
        .background(RoundedRectangle(cornerRadius: 8).fill(EdTheme.accent.opacity(enabled ? 0.88 : 0.4)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .disabled(!enabled)
    }
}

private struct SaveMenuRow: View {
    var symbol: String
    var tint: Color
    var title: String
    var detail: String
    var action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint).frame(width: 20).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hover ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// The save settings: remembered (gear button; every "Save" uses them) or for this one save only.
struct SaveSettingsSheet: View {
    var model: ReplayEditorModel
    var mode: SaveSheetMode
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft = ReplayEditorModel.ExportSettings()
    @ViewState private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(mode == .remembered ? String(localized: "Save settings") : String(localized: "Save this clip with these settings")).font(.title2.weight(.semibold))
                Text(mode == .remembered
                     ? String(localized: "The Save button saves with these settings every time. Changes are remembered.")
                     : String(localized: "These settings are used only for this clip; they aren't remembered. Later clips are saved with the ones in settings again."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                Picker("How to save", selection: $draft.replaceOriginal) {
                    Text("Save as a copy").tag(false)
                    Text("Replace the original clip").tag(true)
                }
                .pickerStyle(.radioGroup)
                Picker("File format", selection: $draft.container) {
                    Text("MP4 (opens everywhere)").tag(ReplayContainer.mp4)
                    Text("MOV (QuickTime)").tag(ReplayContainer.mov)
                }
                Picker("Codec", selection: $draft.codec) {
                    ForEach(ReplayCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Quality", selection: $draft.quality) {
                    ForEach(ReplayEditorModel.ExportSettings.Quality.allCases) { Text($0.title).tag($0) }
                }
                Picker("Resolution", selection: $draft.resolution) {
                    Text(mode == .remembered ? String(localized: "Same as source") : String(localized: "Same as source (\(String(Int(model.videoSize.width)))×\(String(Int(model.videoSize.height))))")).tag(ReplayResolution.native)
                    ForEach([ReplayResolution.p1440, .p1080, .p720, .p480], id: \.self) { r in
                        // Remembered settings serve every clip: all sizes are offered (a bigger one keeps the source size).
                        if mode == .remembered || r == draft.resolution || (r.maxHeight.map { Double($0) < model.videoSize.height } ?? false) { Text(r.title).tag(r) }
                    }
                }
                Picker("Frame rate", selection: $draft.maxFPS) {
                    Text(mode == .remembered ? String(localized: "Same as source") : String(localized: "Same as source (\(String(Int(model.sourceFPS.rounded()))) FPS)")).tag(Int?.none)
                    ForEach([60, 30, 24], id: \.self) { f in
                        if mode == .remembered || f == draft.maxFPS || Double(f) < model.sourceFPS - 1 { Text("\(String(f)) FPS").tag(Int?.some(f)) }
                    }
                }
                Toggle("Also keep system sound and the microphone as separate tracks (to edit again later)", isOn: $draft.keepLanes)
                if VoiceIsolation.isAvailable && (mode == .remembered || model.hasMic) {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Clean the microphone with AI (Apple voice isolation)", isOn: $draft.cleanMic)
                        Text("Separates your voice; removes keyboard, fan and room sound. Runs only while saving (a few seconds for a 1-minute clip).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            if mode == .once {
                Text("Length \(ReplayFormat.clock(model.resultDuration)) · estimated size ~\(ByteCountFormatter.string(fromByteCount: Int64(model.estimatedBytes(draft)), countStyle: .file))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if draft.replaceOriginal {
                Label(mode == .remembered
                      ? String(localized: "Save replaces the original clip with the edited version every time; this can't be undone.")
                      : String(localized: "The original clip is replaced with the edited version; this can't be undone."), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if mode == .remembered {
                    Button("Back to defaults") { draft = ReplayEditorModel.ExportSettings() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if mode == .remembered {
                    Button("OK") {
                        model.exportSettings = draft
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Save") {
                        let s = draft
                        dismiss()
                        // After the sheet is gone, so the window (not the sheet) is closed.
                        DispatchQueue.main.async { MainActor.assumeIsolated { saveAndClose(model, s) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            if !ready {
                draft = model.exportSettings
                ready = true
            }
        }
    }
}
