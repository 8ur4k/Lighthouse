import SwiftUI
import AppKit
import AVKit
import WatchtowerReplayKit

/// Plays a recording inside Watchtower, full screen. Esc or the ✕ closes it; "Düzenle" opens the editor.
@MainActor
enum ReplayPlayerWindow {
    private static var window: PlayerWindow?
    private static var player: AVPlayer?
    private static var closer: Closer?
    private static var monitors: [Any] = []
    private static var bar: NSView?
    private static var hideWork: DispatchWorkItem?

    private final class PlayerWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { ReplayPlayerWindow.close() }
    }

    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated { ReplayPlayerWindow.cleanUp() }
        }
        func windowDidExitFullScreen(_ notification: Notification) {
            // Leaving full screen (green button, Ctrl+⌘F) ends watching too.
            MainActor.assumeIsolated { ReplayPlayerWindow.close() }
        }
    }

    static func open(_ rec: ReplayRecording, edit: @escaping () -> Void) {
        close()
        let player = AVPlayer(url: rec.url)
        let pv = AVPlayerView()
        pv.player = player
        pv.controlsStyle = .floating
        pv.showsFullScreenToggleButton = false
        pv.videoGravity = .resizeAspect
        pv.wantsLayer = true
        pv.layer?.backgroundColor = NSColor.black.cgColor

        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = PlayerWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = rec.name
        w.backgroundColor = .black
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior = [.fullScreenPrimary]

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.autoresizingMask = [.width, .height]
        pv.frame = container.bounds
        pv.autoresizingMask = [.width, .height]
        container.addSubview(pv)
        // Top bar (name, Düzenle, ✕): only the bar itself takes clicks, the player keeps the rest.
        let barView = NSHostingView(rootView: PlayerTopBar(name: rec.name, edit: {
            close()
            edit()
        }, close: { close() }))
        let barHeight: CGFloat = 64
        barView.frame = NSRect(x: 0, y: container.bounds.height - barHeight, width: container.bounds.width, height: barHeight)
        barView.autoresizingMask = [.width, .minYMargin]
        container.addSubview(barView)
        w.contentView = container

        let c = Closer()
        w.delegate = c
        closer = c
        window = w
        self.player = player
        bar = barView

        // Esc even when the player view has the keyboard; the bar shows on mouse movement and hides after a while.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let w = window, e.window === w else { return e }
            if e.keyCode == 53 { close(); return nil }
            return e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { e in
            if let w = window, e.window === w { showBar() }
            return e
        } as Any)

        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(pv)
        NSApp.activate()
        w.toggleFullScreen(nil)
        player.play()
        showBar()
    }

    private static func showBar() {
        guard let bar else { return }
        if bar.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; bar.animator().alphaValue = 1 }
        }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                guard let bar = ReplayPlayerWindow.bar else { return }
                NSAnimationContext.runAnimationGroup { $0.duration = 0.4; bar.animator().alphaValue = 0 }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    static func close() {
        guard let w = window else { return }
        window = nil
        player?.pause()
        w.delegate = nil
        w.close()
        cleanUp()
    }

    fileprivate static func cleanUp() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        hideWork?.cancel()
        hideWork = nil
        bar = nil
        window = nil
        closer = nil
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
            .help("Kapat (Esc)")
            Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer()
            Button(action: edit) {
                Label("Düzenle", systemImage: "scissors").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Bu kaydı düzenleyicide aç")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
        .preferredColorScheme(.dark)
    }
}
