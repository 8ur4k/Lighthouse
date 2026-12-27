import AppKit
import LighthouseKit

/// Files that come over with the pointer of the other computer. Here they become a real drag, so that they can be let go
/// wherever a drag from the Finder can. Everything happens on the main thread.
final class Drop: NSObject, NSDraggingSource, NSFilePromiseProviderDelegate {
    private let center: Center
    private var now: Incoming?
    private var folder: URL?
    private var isHere = false, hasBegun = false
    /// Since when they are a drag of macOS.
    private var since: DispatchTime?
    private var letGo = false
    /// This Mac's own mouse brought them back: its button holds them, and lets them go.
    private var isOurs = false
    private let isHeld: () -> Bool
    /// Writers that wait for the files.
    private var waiting: [(Bool) -> Void] = []
    private let window = Sink.pane()
    private let queue = OperationQueue()

    private final class Grip: NSView {
        var pressed: ((NSEvent) -> Void)?
        override func mouseDown(with e: NSEvent) { pressed?(e) }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }

    init(center: Center, isHeld: @escaping () -> Bool) {
        self.center = center
        self.isHeld = isHeld
        super.init()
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
            center.hands.hasOurs = !ours
            DispatchQueue.main.async { [self] in isOurs = ours }
            center.take(i.token, into: f, progress: { _ in }) { [self] ok in
                guard now?.token == i.token else { return }
                isHere = ok
                for w in waiting { w(ok) }
                waiting = []
                if ok { grip() } else if since == nil { end() }
            }
        }
        // Small files are here in a moment and go anywhere; for large ones the drag begins with a promise.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [self] in if now?.token == i.token { grip() } }
    }

    /// Puts an unseen window under the pointer and presses the button there, where the drag begins. macOS has not heard of the
    /// press of this Mac's own mouse either: it was meant for the other computer. The window is as large as the screen, or a
    /// quick hand would be beside it by the time it is there.
    private func grip() {
        guard let token = now?.token, !hasBegun else { return }
        hasBegun = true
        Sink.cover(window)
        press(CGWindowID(window.windowNumber), tries: 40)
        // It must not stay if the press has gone elsewhere: nothing on this screen could be clicked.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            guard now?.token == token, since == nil else { return }
            letGo = true
            center.queue.async { [center] in center.hands.fall(after: 0) }
            end()
        }
    }

    /// The window server needs a moment until the window is there to be pressed on, the first time a longer one.
    private func press(_ window: CGWindowID, tries: Int) {
        center.queue.asyncAfter(deadline: .now() + 0.01) { [self] in
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[CFString: Any]]
            if list?.first?[kCGWindowIsOnscreen] as? Bool == true {
                center.queue.asyncAfter(deadline: .now() + 0.02) { [center] in center.hands.grab() }
            } else if tries > 0 { press(window, tries: tries - 1) }
        }
    }

    private func begin(_ e: NSEvent) {
        guard let i = now, let folder else { return }
        var items: [NSDraggingItem] = []
        let at = e.locationInWindow
        let picture = i.picture.flatMap(NSImage.init(data:))
        func add(_ w: NSPasteboardWriting, _ icon: NSImage) {
            let d = NSDraggingItem(pasteboardWriter: w), image = picture ?? icon, k = Portrait.size / max(image.size.width, image.size.height, 1)
            let (w, h) = (image.size.width * k, image.size.height * k)
            d.draggingFrame = NSRect(x: at.x - w / 2, y: at.y - h / 2, width: w, height: h)
            // One picture and one name stand for all; macOS writes beside it how many they are.
            d.imageComponentsProvider = items.isEmpty ? { Portrait.parts(image, NSSize(width: w, height: h), i.name) } : { [] }
            items.append(d)
        }
        if isHere {
            let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for u in all { add(u as NSURL, NSWorkspace.shared.icon(forFile: u.path)) }
        } else {
            add(NSFilePromiseProvider(fileType: "public.data", delegate: self), NSWorkspace.shared.icon(for: .init(filenameExtension: (i.name as NSString).pathExtension) ?? .data))
        }
        guard !items.isEmpty else { end(); return }
        window.contentView!.beginDraggingSession(with: items, event: e, source: self).animatesToStartingPositionsOnCancelOrFail = false
        since = .now()
        // The window would be the first thing the drag meets.
        window.ignoresMouseEvents = true
        DispatchQueue.main.async { [self] in
            window.orderOut(nil)
            window.ignoresMouseEvents = false
            if letGo || isOurs && !isHeld() { release() }
        }
    }

    func drop(_ token: String) {
        guard now?.token == token else { thaw(); return }
        // The drag may still be about to begin; it ends as soon as it has.
        letGo = true
        if since != nil { release() }
    }
    private func thaw() { center.queue.async { [center] in center.hands.fallen() } }
    private func release() {
        guard let since else { return }
        let isNew = DispatchTime.now() < since + 0.3
        center.queue.async { [center] in center.hands.fall(after: isNew ? 10 : 1) }
    }

    /// Forgets the last one; its files go when nobody waits for them any more.
    private func end() {
        if let folder, waiting.isEmpty { try? FileManager.default.removeItem(at: folder) }
        if letGo { thaw() }
        now = nil; folder = nil; isHere = false; hasBegun = false; since = nil; letGo = false; isOurs = false
        window.orderOut(nil)
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        letGo = false
        thaw()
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
