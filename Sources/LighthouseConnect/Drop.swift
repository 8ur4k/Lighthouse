import AppKit
import LighthouseKit

/// Files that come over with the pointer of the other computer. Here they become a real drag, so that they can be let go
/// wherever a drag from the Finder can. Everything happens on the main thread.
final class Drop: NSObject, NSDraggingSource, NSFilePromiseProviderDelegate {
    private let center: Center
    private var now: Incoming?
    private var folder: URL?
    private var isHere = false, hasBegun = false
    private var letGo = false
    /// This Mac's own mouse brought them back: its button holds them, and lets them go.
    private var isOurs = false
    /// Writers that wait for the files.
    private var waiting: [(Bool) -> Void] = []
    private let window: NSPanel
    private let queue = OperationQueue()

    private final class Grip: NSView {
        var pressed: ((NSEvent) -> Void)?
        override func mouseDown(with e: NSEvent) { pressed?(e) }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }

    init(center: Center) {
        self.center = center
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 48, height: 48), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        window.isOpaque = false
        window.backgroundColor = NSColor(white: 1, alpha: 0.01)     // a window without any colour lets clicks through
        window.hasShadow = false
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let g = Grip()
        g.pressed = { [unowned self] in begin($0) }
        window.contentView = g
    }

    func come(_ i: Incoming) {
        end()
        let f = Connect.stagingDir.appendingPathComponent("drag-\(i.token)", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        now = i; folder = f
        center.queue.async { [self] in
            let ours = center.guest == nil
            center.hasOurs = !ours
            DispatchQueue.main.async { [self] in isOurs = ours }
            center.take(i.token, into: f, progress: { _ in }) { [self] ok in
                guard now?.token == i.token else { return }
                isHere = ok
                for w in waiting { w(ok) }
                waiting = []
                if ok { grip() } else if !hasBegun { end() }
            }
        }
        // Small files are here in a moment and go anywhere; for large ones the drag begins with a promise.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in if now?.token == i.token { grip() } }
    }

    /// Puts a small window under the pointer and presses the button on it: with that macOS begins a drag.
    private func grip() {
        guard now != nil, !hasBegun else { return }
        hasBegun = true
        let at = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: at.x - 24, y: at.y - 24))
        window.orderFrontRegardless()
        if isOurs, !CGEventSource.buttonState(.hidSystemState, button: .left) { letGo = true }
        center.queue.async { [center] in center.hands.grab() }
    }

    private func begin(_ e: NSEvent) {
        guard let i = now, let folder else { return }
        var items: [NSDraggingItem] = []
        func add(_ w: NSPasteboardWriting, _ icon: NSImage) {
            let d = NSDraggingItem(pasteboardWriter: w)
            d.setDraggingFrame(NSRect(x: 4 + 3 * items.count, y: 4 - 3 * items.count, width: 40, height: 40), contents: icon)
            items.append(d)
        }
        if isHere {
            for u in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { add(u as NSURL, NSWorkspace.shared.icon(forFile: u.path)) }
        } else {
            add(NSFilePromiseProvider(fileType: "public.data", delegate: self), NSWorkspace.shared.icon(for: .init(filenameExtension: (i.name as NSString).pathExtension) ?? .data))
        }
        guard !items.isEmpty else { end(); return }
        window.contentView!.beginDraggingSession(with: items, event: e, source: self).animatesToStartingPositionsOnCancelOrFail = false
        // The window would be the first thing the drag meets.
        window.ignoresMouseEvents = true
        DispatchQueue.main.async { [self] in
            window.orderOut(nil)
            window.ignoresMouseEvents = false
            if letGo { release() }
        }
    }

    func drop(_ token: String) {
        guard now?.token == token else { return }
        letGo = true
        if hasBegun { release() } else { grip() }
    }
    private func release() { center.queue.async { [center] in center.hands.button(0, false) } }

    /// Forgets the last one; its files go when nobody waits for them any more.
    private func end() {
        if let folder, waiting.isEmpty { try? FileManager.default.removeItem(at: folder) }
        now = nil; folder = nil; isHere = false; hasBegun = false; letGo = false; isOurs = false
        window.orderOut(nil)
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        center.queue.async { [center, isOurs] in
            center.hasOurs = false
            if isOurs { center.hands.forget() }
        }
    }

    // MARK: The promise

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType t: String) -> String { now?.name ?? "" }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { queue }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler done: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { [self] in
            guard let folder else { done(CocoaError(.fileNoSuchFile)); return }
            let first = now?.name ?? ""
            func write(_ ok: Bool) {
                guard ok else { done(CocoaError(.fileReadUnknown)); return }
                do {
                    // The promise is for the first one; the others go beside it.
                    for u in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                        var to = u.lastPathComponent == first ? url : url.deletingLastPathComponent().appendingPathComponent(u.lastPathComponent)
                        var n = 2
                        while FileManager.default.fileExists(atPath: to.path) {
                            let name = u.deletingPathExtension().lastPathComponent + " \(n)"
                            to = url.deletingLastPathComponent().appendingPathComponent(u.pathExtension.isEmpty ? name : name + "." + u.pathExtension)
                            n += 1
                        }
                        try FileManager.default.moveItem(at: u, to: to)
                    }
                    done(nil)
                } catch { done(error) }
            }
            if isHere { write(true) } else { waiting.append(write) }
        }
    }
}
