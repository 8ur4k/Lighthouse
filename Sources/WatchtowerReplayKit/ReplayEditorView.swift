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
            }
        }
    }

    public static var hasOpenWindows: Bool { !windows.isEmpty }

    public static func open(_ url: URL) {
        let key = url.standardizedFileURL.path
        if let w = windows[key] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let holder = EditorHolder(url: url)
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
        holder.onReplace = { newURL in
            w.title = newURL.deletingPathExtension().lastPathComponent
        }
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        NSApp.activate()
    }
}

/// Keeps the model of a window; after "replace original" the new file is loaded into a fresh model.
@MainActor
@Observable
final class EditorHolder {
    var model: ReplayEditorModel
    @ObservationIgnored var onReplace: ((URL) -> Void)?
    init(url: URL) {
        model = ReplayEditorModel(url: url)
        hook()
    }
    private func hook() {
        model.onReplacedOriginal = { [weak self] u in
            guard let self else { return }
            self.model.teardown()
            self.model = ReplayEditorModel(url: u)
            self.model.exportedURL = u
            self.hook()
            self.onReplace?(u)
        }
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

    static func percent(_ g: Double) -> String { g <= 0.001 ? "Sessiz" : "%" + String(Int((g * 100).rounded())) }
    static func seconds(_ s: Double) -> String { s < 0.05 ? "Yok" : String(format: "%.1f sn", s) }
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
    @ViewState private var showExport = false

    public init(model: ReplayEditorModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, showExport: $showExport)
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
                    Text("Kayıt açılıyor…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black).padding(14))
            } else {
                HStack(spacing: 12) {
                    PreviewPane(model: model)
                    Inspector(model: model).frame(width: 310)
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
                TimelinePanel(model: model)
            }
        }
        .frame(minWidth: 1000, minHeight: 680)
        .background(EdTheme.bg)
        .ignoresSafeArea(.container, edges: .top)
        .background(KeyCommands(model: model, showExport: $showExport))
        .task { if !model.loaded { await model.load() } }
        .sheet(isPresented: $showExport) { ExportSheet(model: model) }
    }
}

/// Keyboard shortcuts of the whole window (hidden buttons).
struct KeyCommands: View {
    var model: ReplayEditorModel
    @Binding var showExport: Bool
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
            Button("") { showExport = true }.keyboardShortcut("s", modifiers: [.command])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .disabled(!model.loaded || showExport)
    }
}

// MARK: Top bar

struct TopBar: View {
    var model: ReplayEditorModel
    @Binding var showExport: Bool
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill").font(.system(size: 18)).foregroundStyle(EdTheme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if model.loaded {
                    Text(model.isEdited
                         ? "Kaynak \(ReplayFormat.clock(model.duration)) → sonuç \(ReplayFormat.clock(model.resultDuration))"
                         : "\(ReplayFormat.clock(model.duration)) · henüz değişiklik yok")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 20)
            if let u = model.exportedURL, !model.exporting {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                } label: { Label("Kaydedildi — Finder'da göster", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.plain).foregroundStyle(.green)
            }
            EdIconButton(symbol: "arrow.uturn.backward", size: 30, help: "Geri al (⌘Z)") { model.undo() }.disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.4)
            EdIconButton(symbol: "arrow.uturn.forward", size: 30, help: "Yinele (⇧⌘Z)") { model.redo() }.disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.4)
            if model.isEdited {
                EdToolButton(title: "Sıfırla", symbol: "arrow.counterclockwise", help: "Tüm düzenlemeleri kaldır") { model.resetAll() }
            }
            EdToolButton(title: "Dışa aktar", symbol: "square.and.arrow.up", prominent: true, help: "Videoyu kaydet (⌘S)") { showExport = true }
                .disabled(!model.loaded)
        }
        .padding(.leading, 86).padding(.trailing, 16)
        .frame(height: 56)
        .background(EdTheme.bg)
        .gesture(WindowDragGesture())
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
        if model.edit.isRemoved(at: model.currentTime) {
            Label("Bu bölüm videodan çıkarıldı", systemImage: "scissors")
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
                EdIconButton(symbol: "backward.end.fill", help: "Başa git") { model.seek(model.edit.trimStart) }
                EdIconButton(symbol: "gobackward.5", help: "5 saniye geri (⇧←: 1 sn, ←: 1 kare)") { model.skip(-5) }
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
                .help("Oynat / duraklat (Boşluk)")
                EdIconButton(symbol: "goforward.5", help: "5 saniye ileri (⇧→: 1 sn, →: 1 kare)") { model.skip(5) }
                EdIconButton(symbol: "forward.end.fill", help: "Sona git") { model.seek(model.edit.trimEnd) }
            }
            Spacer()
            HStack(spacing: 8) {
                EdIconButton(symbol: "camera", help: "Bu kareyi PNG olarak kaydet") {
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

// MARK: Inspector

struct Inspector: View {
    var model: ReplayEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.selection.isEmpty {
                    LaneLevels(model: model)
                    HowTo()
                } else {
                    SelectionHeader(model: model)
                    if model.hasAudioSelection { AudioControls(model: model) }
                    if model.hasVideoSelection { VideoControls(model: model) }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
    }
}

struct SelectionHeader: View {
    var model: ReplayEditorModel
    var body: some View {
        let sel = model.selection
        EdCard(title: sel.count == 1 ? "Seçili: \(ReplayEditorModel.laneName(sel[0].lane))" : "\(String(sel.count)) parça seçili",
               symbol: "cursorarrow.click.2", tint: EdTheme.accent) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(sel.enumerated()), id: \.offset) { _, s in
                    HStack(spacing: 6) {
                        Image(systemName: EdTheme.symbol(s.lane)).foregroundStyle(EdTheme.lane(s.lane)).frame(width: 16)
                        Text("\(ReplayFormat.clock(s.start, tenths: true)) – \(ReplayFormat.clock(s.end, tenths: true))")
                        Text("(\(String(format: "%.1f", s.length)) sn)").foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11).monospacedDigit())
                }
            }
            HStack(spacing: 8) {
                EdToolButton(title: "Böl", symbol: "scissors", help: "Oynatma çizgisinden ikiye böl (S)") { model.splitAtPlayhead() }
                EdToolButton(title: "Sil", symbol: "trash", tint: EdTheme.danger,
                             help: "Görüntüde: bu bölümü videodan çıkarır. Seste: o bölümü sessize alır. (⌫)") { model.deleteSelection() }
                Spacer(minLength: 0)
                Button("Kaldır") { model.clearSelection() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    .help("Seçimi kaldır (Esc)")
            }
            Text("Shift'e basılı tutarak başka katmanlardan da parça ya da alan ekleyebilirsiniz; değişiklik hepsine birden uygulanır.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AudioControls: View {
    var model: ReplayEditorModel
    @ViewState private var dragging = false

    var body: some View {
        let segs = model.selectedSegments(video: false)
        let gain = segs.first?.gain ?? 1
        let fadeIn = segs.first?.fadeIn ?? 0, fadeOut = segs.first?.fadeOut ?? 0
        let maxFade = min(5, segs.map(\.length).min() ?? 5)
        EdCard(title: "Ses", symbol: "speaker.wave.2.fill", tint: EdTheme.lane(ReplayEdit.system)) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ses seviyesi").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text(EdTheme.percent(gain)).font(.system(size: 20, weight: .bold).monospacedDigit())
                    .foregroundStyle(gain == 0 ? EdTheme.danger : gain > 1 ? .orange : .primary)
            }
            Slider(value: Binding(get: { gain * 100 }, set: { model.setGain($0 / 100, record: false) }), in: 0...400, step: 5) { editing in
                if editing { model.checkpoint() }
            }
            .tint(EdTheme.accent)
            HStack(spacing: 6) {
                ForEach([0.0, 0.5, 1, 1.5, 2, 3], id: \.self) { v in
                    Button {
                        model.setGain(v)
                    } label: {
                        Text(v == 0 ? "Kapat" : EdTheme.percent(v))
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(abs(gain - v) < 0.001 ? EdTheme.accent : Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("%100 olduğu gibi, altı kısar, üstü yükseltir (en çok %400). Değişikliği oynatırken hemen duyarsınız.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider().overlay(EdTheme.line)
            FadeSlider(title: "Yavaşça aç", value: fadeIn, maxValue: maxFade) { model.setFade(audio: true, fadeIn: $0, record: false) } began: { model.checkpoint() }
            FadeSlider(title: "Yavaşça kapat", value: fadeOut, maxValue: maxFade) { model.setFade(audio: true, fadeOut: $0, record: false) } began: { model.checkpoint() }
        }
    }
}

struct VideoControls: View {
    var model: ReplayEditorModel
    var body: some View {
        let segs = model.selectedSegments(video: true)
        let look = segs.first?.look ?? .none
        let allRemoved = !segs.isEmpty && segs.allSatisfy(\.removed)
        let fadeIn = segs.first?.fadeIn ?? 0, fadeOut = segs.first?.fadeOut ?? 0
        let maxFade = min(5, segs.map(\.length).min() ?? 5)
        EdCard(title: "Görüntü", symbol: "film", tint: EdTheme.lane(ReplayEdit.video)) {
            if allRemoved {
                Label("Bu bölüm videodan çıkarıldı.", systemImage: "scissors").font(.system(size: 12)).foregroundStyle(EdTheme.danger)
                EdToolButton(title: "Videoya geri ekle", symbol: "arrow.uturn.backward", help: "Bu bölümü sonuca geri koy") { model.setRemoved(false) }
            } else {
                Text("Efekt").font(.system(size: 12)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(ReplayLook.allCases) { l in
                        Button { model.setLook(l) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: l.symbol).font(.system(size: 18))
                                Text(l.title).font(.system(size: 11, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity).frame(height: 58)
                            .background(RoundedRectangle(cornerRadius: 10).fill(look == l ? EdTheme.accent.opacity(0.28) : Color.white.opacity(0.06)))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(look == l ? EdTheme.accent : .clear, lineWidth: 1.5))
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Divider().overlay(EdTheme.line)
                FadeSlider(title: "Siyahtan aç", value: fadeIn, maxValue: maxFade) { model.setFade(audio: false, fadeIn: $0, record: false) } began: { model.checkpoint() }
                FadeSlider(title: "Siyaha kapat", value: fadeOut, maxValue: maxFade) { model.setFade(audio: false, fadeOut: $0, record: false) } began: { model.checkpoint() }
                Divider().overlay(EdTheme.line)
                EdToolButton(title: "Videodan çıkar", symbol: "scissors", tint: EdTheme.danger,
                             help: "Bu bölüm sonuçta olmaz (sesiyle birlikte)") { model.setRemoved(true) }
            }
        }
    }
}

struct FadeSlider: View {
    var title: String
    var value: Double
    var maxValue: Double
    var set: (Double) -> Void
    var began: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Text(EdTheme.seconds(value)).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            Slider(value: Binding(get: { min(value, max(0.1, maxValue)) }, set: set), in: 0...max(0.1, maxValue), step: 0.1) { editing in
                if editing { began() }
            }
            .tint(EdTheme.accent)
        }
    }
}

/// Whole-layer volume (nothing selected).
struct LaneLevels: View {
    var model: ReplayEditorModel
    var body: some View {
        EdCard(title: "Katmanların sesi (tüm video)", symbol: "slider.horizontal.3", tint: EdTheme.accent) {
            let lanes = model.lanesShown.filter { $0 != ReplayEdit.video }
            if lanes.isEmpty {
                Text("Bu kayıtta ses yok.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(lanes, id: \.self) { lane in
                let muted = model.edit.laneMuted[lane]
                let g = model.edit.laneGain[lane]
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Image(systemName: EdTheme.symbol(lane)).foregroundStyle(EdTheme.lane(lane)).frame(width: 16)
                        Text(ReplayEditorModel.laneName(lane)).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(muted ? "Kapalı" : EdTheme.percent(g)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(muted ? EdTheme.danger : .primary)
                        Button { model.toggleLaneMute(lane) } label: {
                            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .frame(width: 26, height: 22)
                                .background(RoundedRectangle(cornerRadius: 6).fill(muted ? EdTheme.danger.opacity(0.3) : Color.white.opacity(0.07)))
                        }
                        .buttonStyle(.plain)
                        .help(muted ? "Bu katmanın sesini aç" : "Bu katmanı tamamen kapat")
                    }
                    Slider(value: Binding(get: { g * 100 }, set: { model.setLaneGain(lane, $0 / 100) }), in: 0...400, step: 5) { editing in
                        if editing { model.checkpoint() }
                    }
                    .tint(EdTheme.lane(lane))
                    .disabled(muted)
                }
            }
        }
    }
}

struct HowTo: View {
    var body: some View {
        EdCard(title: "Nasıl düzenlenir?", symbol: "lightbulb.fill", tint: .yellow) {
            VStack(alignment: .leading, spacing: 9) {
                tip("cursorarrow.click", "Alttaki bir parçaya tıklayın: ayarları burada açılır.")
                tip("arrow.left.and.right", "Bir katmanın üzerinde sürükleyin: yalnızca o alanı seçersiniz (ör. sadece mikrofonda 10–15. saniye).")
                tip("shift", "Shift ile başka katmanları da ekleyin: kesme, kısma, kapatma hepsine birden uygulanır.")
                tip("scissors", "S: oynatma çizgisinden böl · ⌫: sil · M: sessize al · Boşluk: oynat")
                tip("arrow.left.and.right.square", "Görüntü katmanının iki ucundaki tutamakları sürükleyerek baştan ve sondan kırpın.")
            }
        }
    }
    private func tip(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Timeline

struct TimelineLayout {
    static let ruler = 26.0
    static let gap = 6.0
    static let headerWidth = 168.0
    let lanes: [Int]

    func height(_ lane: Int) -> Double { lane == ReplayEdit.video ? 70 : 56 }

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

struct TimelinePanel: View {
    var model: ReplayEditorModel
    @ViewState private var zoom = 1.0
    @ViewState private var scroll = ScrollPosition()
    @ViewState private var offset = 0.0
    @ViewState private var visible = 800.0

    var body: some View {
        let layout = TimelineLayout(lanes: model.lanesShown)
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
                    let width = max(100, (geo.size.width - 20) * zoom)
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
                }
            }
            .frame(height: layout.total + 16)
        }
        .background(EdTheme.panel)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            EdToolButton(title: "Böl", symbol: "scissors", help: "Oynatma çizgisinden ikiye böl: seçili katmanlar, seçim yoksa hepsi (S)") { model.splitAtPlayhead() }
            EdToolButton(title: "Sil", symbol: "trash", tint: EdTheme.danger,
                         help: "Görüntüde: bölümü videodan çıkarır. Seste: o bölümü sessize alır. (⌫)") { model.deleteSelection() }
                .disabled(model.selection.isEmpty)
            EdToolButton(title: "Sessize al", symbol: "speaker.slash.fill", help: "Seçili ses parçalarını kapat / aç (M)") { model.toggleMuteSelection() }
                .disabled(!model.hasAudioSelection)
            Text(model.selection.isEmpty ? "Parçaya tıklayın ya da katman üzerinde sürükleyerek alan seçin · Shift: birden fazla katman" : "")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6)
            Spacer(minLength: 8)
            Text("Sonuç \(ReplayFormat.clock(model.resultDuration))").font(.system(size: 12, weight: .semibold).monospacedDigit())
                .padding(.trailing, 8)
            EdIconButton(symbol: "minus.magnifyingglass", size: 28, help: "Uzaklaştır") { zoom = max(1, zoom / 1.5) }
            Slider(value: $zoom, in: 1...maxZoom).frame(width: 130).tint(EdTheme.accent)
            EdIconButton(symbol: "plus.magnifyingglass", size: 28, help: "Yakınlaştır") { zoom = min(maxZoom, zoom * 1.5) }
            EdToolButton(title: "Sığdır", symbol: "arrow.left.and.right", help: "Tüm videoyu göster") { zoom = 1 }
        }
        .padding(.horizontal, 14).frame(height: 48)
    }

    private var maxZoom: Double { max(2, min(40, model.duration / 4)) }
}

/// Keeps the playhead in view while playing (its own view: only it follows the time 30× a second).
struct FollowPlayhead: View {
    var model: ReplayEditorModel
    var width: Double
    var offset: Double
    var visible: Double
    @Binding var scroll: ScrollPosition
    var body: some View {
        Color.clear
            .onChange(of: model.currentTime) { _, t in
                guard model.isPlaying, model.duration > 0, width > visible + 1 else { return }
                let px = t / model.duration * width + 10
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
            Text(ReplayEditorModel.laneName(lane)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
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
                .help(muted ? "Katmanın sesini aç" : "Katmanı tamamen sessize al")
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
        .help("Tıklayın: bu katmanın tamamını seç")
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
    }
    @ViewState private var drag: Drag?

    private func x(_ t: Double) -> Double { model.duration > 0 ? t / model.duration * width : 0 }
    private func t(_ x: Double) -> Double { model.duration > 0 ? min(max(0, x / width * model.duration), model.duration) : 0 }

    var body: some View {
        // Read here (not inside the Canvas) so a change redraws it; the time is not read: the playhead is its own view.
        let edit = model.edit
        let thumbs = model.thumbnails
        let waves = [[], model.waveSystem, model.waveMic] as [[Float]]
        let sel = model.selection
        let duration = model.duration
        let w = width
        let layout = layout
        let aspect = model.videoSize.height > 0 ? model.videoSize.width / model.videoSize.height : 16 / 9
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                Self.draw(ctx: ctx, size: size, duration: duration, width: w, layout: layout, edit: edit, thumbs: thumbs,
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
            Playhead(model: model, width: w, height: layout.total)
                .allowsHitTesting(false)
        }
    }

    /// A split point or a trim handle under `x` on `lane`.
    private func hit(lane: Int, x px: Double) -> Drag? {
        if lane == ReplayEdit.video {
            if abs(px - x(model.edit.trimStart)) <= 7 { return .trimStart }
            if abs(px - x(model.edit.trimEnd)) <= 7 { return .trimEnd }
        }
        let segs = model.edit.lanes[lane]
        for i in 1..<max(1, segs.count) where abs(px - x(segs[i].start)) <= 5 {
            return .boundary(lane: lane, index: i)
        }
        return nil
    }

    private func changed(_ g: DragGesture.Value) {
        if drag == nil {
            let y = g.startLocation.y
            if y < TimelineLayout.ruler {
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
                drag = .scrub
            }
        }
        switch drag {
        case .scrub:
            model.seek(t(g.location.x))
        case .boundary(let lane, let index):
            model.moveBoundary(lane: lane, index: index, to: t(g.location.x))
            model.seek(t(g.location.x))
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
        case nil:
            break
        }
    }

    private func ended(_ g: DragGesture.Value) {
        if case .pending(let lane, let origin, let additive) = drag {
            // A click: selects the piece (shift: adds it) and puts the playhead there.
            model.selectSegment(lane: lane, at: origin, additive: additive)
            if !model.isPlaying { model.seek(origin) }
        }
        drag = nil
    }

    // MARK: Drawing

    static func draw(ctx: GraphicsContext, size: CGSize, duration: Double, width: Double, layout: TimelineLayout, edit: ReplayEdit,
                     thumbs: [CGImage], aspect: Double, waves: [[Float]], selection: [ReplaySelection]) {
        guard duration > 0 else { return }
        func x(_ t: Double) -> Double { t / duration * width }
        let pps = width / duration

        // Ruler
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first(where: { $0 * pps >= 80 }) ?? 3600
        let minor = step / 5
        var tick = 0.0
        while tick <= duration + 0.0001 {
            let px = x(tick)
            let major = abs((tick / step).rounded() * step - tick) < 0.0001
            ctx.fill(Path(CGRect(x: px, y: TimelineLayout.ruler - (major ? 9 : 4), width: 1, height: major ? 9 : 4)),
                     with: .color(.white.opacity(major ? 0.35 : 0.15)))
            if major {
                ctx.draw(Text(ReplayFormat.clock(tick)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary),
                         at: CGPoint(x: px + 4, y: 3), anchor: .topLeading)
            }
            tick += minor
        }

        for lane in layout.lanes {
            let y = layout.y(lane), h = layout.height(lane)
            let color = EdTheme.lane(lane)
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: width, height: h), cornerRadius: 9), with: .color(.white.opacity(0.025)))
            for s in edit.lanes[lane] {
                let r = CGRect(x: x(s.start) + 1, y: y + 1, width: max(2, x(s.end) - x(s.start) - 2), height: h - 2)
                let shape = Path(roundedRect: r, cornerRadius: 8)
                if lane == ReplayEdit.video {
                    drawVideo(ctx: ctx, seg: s, rect: r, shape: shape, thumbs: thumbs, aspect: aspect, duration: duration, width: width)
                } else {
                    drawAudio(ctx: ctx, seg: s, lane: lane, rect: r, shape: shape, edit: edit, wave: waves[lane], duration: duration, width: width)
                }
                // Fades: a dark wedge at each end.
                var inner = ctx
                inner.clip(to: shape)
                if s.fadeIn > 0.01 {
                    var p = Path()
                    p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + x(s.fadeIn), y: r.minY))
                    p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
                    inner.fill(p, with: .color(.black.opacity(0.45)))
                    var l = Path(); l.move(to: CGPoint(x: r.minX, y: r.maxY)); l.addLine(to: CGPoint(x: r.minX + x(s.fadeIn), y: r.minY))
                    inner.stroke(l, with: .color(.white.opacity(0.8)), lineWidth: 1.2)
                }
                if s.fadeOut > 0.01 {
                    var p = Path()
                    p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX - x(s.fadeOut), y: r.minY))
                    p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
                    inner.fill(p, with: .color(.black.opacity(0.45)))
                    var l = Path(); l.move(to: CGPoint(x: r.maxX, y: r.maxY)); l.addLine(to: CGPoint(x: r.maxX - x(s.fadeOut), y: r.minY))
                    inner.stroke(l, with: .color(.white.opacity(0.8)), lineWidth: 1.2)
                }
                ctx.stroke(shape, with: .color(color.opacity(s.removed ? 0.25 : 0.75)), lineWidth: 1)
            }
        }

        // Parts cut out of the video: the sound layers under them are dimmed too.
        for s in edit.lanes[ReplayEdit.video] where s.removed {
            for lane in layout.lanes where lane != ReplayEdit.video {
                let r = CGRect(x: x(s.start), y: layout.y(lane), width: max(1, x(s.end) - x(s.start)), height: layout.height(lane))
                ctx.fill(Path(roundedRect: r, cornerRadius: 8), with: .color(.black.opacity(0.55)))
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
                          duration: Double, width: Double) {
        var inner = ctx
        inner.clip(to: shape)
        inner.fill(shape, with: .color(EdTheme.lane(ReplayEdit.video).opacity(0.18)))
        if !thumbs.isEmpty {
            let tileW = max(24, r.height * aspect)
            // Tiles on a fixed grid of the whole timeline, so splitting never shifts the pictures.
            var tx = floor(r.minX / tileW) * tileW
            while tx < r.maxX {
                let center = min(0.9999, max(0, (tx + tileW / 2) / width))
                let idx = min(thumbs.count - 1, Int(center * Double(thumbs.count)))
                inner.draw(Image(decorative: thumbs[idx], scale: 1), in: CGRect(x: tx, y: r.minY, width: tileW, height: r.height))
                tx += tileW
            }
        }
        if s.removed {
            inner.fill(shape, with: .color(.black.opacity(0.72)))
            var hatch = Path()
            var hx = r.minX - r.height
            while hx < r.maxX {
                hatch.move(to: CGPoint(x: hx, y: r.maxY)); hatch.addLine(to: CGPoint(x: hx + r.height, y: r.minY))
                hx += 10
            }
            inner.stroke(hatch, with: .color(EdTheme.danger.opacity(0.45)), lineWidth: 1)
            if r.width > 70 {
                inner.draw(Text("Çıkarıldı").font(.system(size: 11, weight: .bold)).foregroundStyle(EdTheme.danger),
                           at: CGPoint(x: r.midX, y: r.midY), anchor: .center)
            }
            return
        }
        switch s.look {
        case .none: break
        case .black: inner.fill(shape, with: .color(.black.opacity(0.78)))
        case .blur: inner.fill(shape, with: .color(.white.opacity(0.22)))
        case .pixelate: inner.fill(shape, with: .color(EdTheme.accent.opacity(0.3)))
        }
        if s.look != .none && r.width > 30 {
            badge(inner, text: r.width > 110 ? s.look.title : nil, symbol: s.look.symbol, at: CGPoint(x: r.minX + 6, y: r.minY + 5))
        }
    }

    static func drawAudio(ctx: GraphicsContext, seg s: ReplaySegment, lane: Int, rect r: CGRect, shape: Path, edit: ReplayEdit, wave: [Float],
                          duration: Double, width: Double) {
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
                let tt = px / width * duration
                let b = min(wave.count - 1, max(0, Int(px / width * Double(wave.count))))
                // Drawn as it will sound: volume, mute and fades included.
                let g = Double(edit.audioGain(lane: lane, at: tt))
                let hh = min(1, Double(wave[b]) * g) * (r.height / 2 - 4)
                path.addRect(CGRect(x: px, y: mid - hh, width: 1.4, height: max(0.6, hh * 2)))
                px += 2
            }
            inner.fill(path, with: .color(muted ? Color.white.opacity(0.18) : color.opacity(0.9)))
        }
        if muted && r.width > 30 {
            badge(inner, text: r.width > 90 ? "Sessiz" : nil, symbol: "speaker.slash.fill", at: CGPoint(x: r.minX + 6, y: r.minY + 5), tint: EdTheme.danger)
        } else if abs(s.gain - 1) > 0.001 && r.width > 30 {
            badge(inner, text: EdTheme.percent(s.gain), symbol: s.gain > 1 ? "speaker.wave.3.fill" : "speaker.wave.1.fill",
                  at: CGPoint(x: r.minX + 6, y: r.minY + 5), tint: s.gain > 1 ? .orange : .white)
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

struct Playhead: View {
    var model: ReplayEditorModel
    var width: Double
    var height: Double
    var body: some View {
        let px = model.duration > 0 ? model.currentTime / model.duration * width : 0
        ZStack(alignment: .top) {
            Rectangle().fill(Color.white).frame(width: 2, height: height)
            Capsule().fill(Color.white).frame(width: 12, height: 20).offset(y: 2)
        }
        .frame(width: 12)
        .offset(x: px - 6)
    }
}

// MARK: - Export sheet

struct ExportSheet: View {
    var model: ReplayEditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 16) {
            Text("Videoyu kaydet").font(.title2.weight(.semibold))
            Form {
                Picker("Kaydetme şekli", selection: $model.exportSettings.replaceOriginal) {
                    Text("Kopya olarak kaydet").tag(false)
                    Text("Orijinal kaydın yerine kaydet").tag(true)
                }
                .pickerStyle(.radioGroup)
                Picker("Dosya biçimi", selection: $model.exportSettings.container) {
                    Text("MP4 (her yerde açılır)").tag(ReplayContainer.mp4)
                    Text("MOV (QuickTime)").tag(ReplayContainer.mov)
                }
                Picker("Codec", selection: $model.exportSettings.codec) {
                    ForEach(ReplayCodec.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Kalite", selection: $model.exportSettings.quality) {
                    ForEach(ReplayEditorModel.ExportSettings.Quality.allCases) { Text($0.title).tag($0) }
                }
                Picker("Çözünürlük", selection: $model.exportSettings.resolution) {
                    Text("Kaynakla aynı (\(String(Int(model.videoSize.width)))×\(String(Int(model.videoSize.height))))").tag(ReplayResolution.native)
                    ForEach([ReplayResolution.p1440, .p1080, .p720, .p480], id: \.self) { r in
                        if let h = r.maxHeight, Double(h) < model.videoSize.height { Text(r.title).tag(r) }
                    }
                }
                Picker("Kare hızı", selection: $model.exportSettings.maxFPS) {
                    Text("Kaynakla aynı (\(String(Int(model.sourceFPS.rounded()))) FPS)").tag(Int?.none)
                    ForEach([60, 30, 24], id: \.self) { f in
                        if Double(f) < model.sourceFPS - 1 { Text("\(String(f)) FPS").tag(Int?.some(f)) }
                    }
                }
                Toggle("Sistem sesi ve mikrofonu ayrı izler olarak da sakla (sonradan yeniden düzenlemek için)", isOn: $model.exportSettings.keepLanes)
                if model.hasMic && VoiceIsolation.isAvailable {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Mikrofonu yapay zekâ ile temizle (Apple ses ayrıştırma)", isOn: $model.exportSettings.cleanMic)
                        Text("Konuşmanızı ayırır; klavye, fan, oda sesini siler. Yalnızca kaydederken çalışır (1 dakikalık klip için birkaç saniye).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.exporting)
            HStack {
                Text("Süre \(ReplayFormat.clock(model.resultDuration)) · tahmini boyut ~\(ByteCountFormatter.string(fromByteCount: Int64(model.estimatedBytes()), countStyle: .file))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            if model.exportSettings.replaceOriginal {
                Label("Orijinal kayıt düzenlenmiş haliyle değiştirilir; bu geri alınamaz.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if model.exporting {
                ProgressView(value: model.exportProgress) { Text("Kaydediliyor… %\(Int(model.exportProgress * 100))").font(.caption) }
            }
            if let e = model.exportError { Text(e).font(.caption).foregroundStyle(.red) }
            if let u = model.exportedURL, !model.exporting {
                Label("Kaydedildi: \(u.lastPathComponent)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            }
            HStack {
                if let u = model.exportedURL, !model.exporting {
                    Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                }
                Spacer()
                if model.exporting {
                    Button("Vazgeç") { model.cancelExport() }
                } else {
                    Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Kaydet") { model.export() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.resultDuration < 0.1)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}
