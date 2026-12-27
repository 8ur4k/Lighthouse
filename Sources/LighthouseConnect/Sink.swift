import AppKit
import LighthouseKit

/// Ends a drag of this Mac whose files have gone over to the other computer: an unseen window at the edge takes the drop
/// and does nothing with it. Escape would end more than the drag, such as the view of the desktop, and a release that no
/// hand has made keeps macOS from telling the real one. When the pointer comes home before the files were let go, the same
/// drag goes on and gets its picture back. Everything happens on the main thread.
final class Sink {
    private final class Mouth: NSView {
        var entered: (() -> Void)?
        /// Called when what is dragged is seen again.
        var shown: (() -> Void)?
        /// What each file looked like before.
        private var looks: [[NSDraggingImageComponent]] = []
        var isHiding: Bool { !looks.isEmpty }

        override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { look(s); return answer(s) }
        override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { look(s); return answer(s) }
        override func performDragOperation(_ s: NSDraggingInfo) -> Bool { true }
        override func concludeDragOperation(_ s: NSDraggingInfo?) { looks = []; window?.orderOut(nil) }

        private func each(_ s: NSDraggingInfo, _ f: @escaping (NSDraggingItem, Int) -> Void) {
            s.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { d, n, _ in f(d, n) }
        }
        private func look(_ s: NSDraggingInfo) {
            if let entered {
                // What is dragged is over there now, so its picture goes from here.
                looks = []
                each(s) { [self] d, _ in looks.append(d.imageComponents ?? []); d.imageComponentsProvider = { [] } }
                entered()
                self.entered = nil
            } else if let shown {
                let before = looks
                each(s) { d, n in if n < before.count { d.imageComponentsProvider = { before[n] } } }
                looks = []
                self.shown = nil
                shown()
            }
        }
        /// Never one after which the source would remove its files.
        private func answer(_ s: NSDraggingInfo) -> NSDragOperation { [.copy, .link, .generic].first { s.draggingSourceOperationMask.contains($0) } ?? [] }
    }

    private let window = Sink.pane()
    private let mouth = Mouth()
    /// How often the drag is still to be told.
    private var stirs = 0

    init() {
        mouth.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
        window.contentView = mouth
    }

    /// A window that cannot be seen, but takes the mouse, and stays where it is when the others make way for the desktop.
    static func pane() -> NSPanel {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = NSColor(white: 1, alpha: 0.01)      // a window without any colour lets clicks through
        w.hasShadow = false
        w.level = .popUpMenu     // a drag does not see what lies above its own picture
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return w
    }

    /// Lays it over the screen the pointer is on.
    static func cover(_ w: NSPanel) {
        let at = NSEvent.mouseLocation
        w.setFrame((NSScreen.screens.first { NSMouseInRect(at, $0.frame, false) } ?? NSScreen.screens[0]).frame, display: false)
        w.orderFrontRegardless()
    }

    /// Lies under the pointer until the drop or `close`; `entered` comes when the drag has arrived in it.
    func open(entered: (() -> Void)? = nil) {
        mouth.shown = nil
        mouth.entered = { [unowned self] in stirs = 2; entered?() }      // so often until its picture is gone
        catchIt()
    }
    private func catchIt() {
        Self.cover(window)
        let isIdle = stirs == 0
        stirs = 12
        if isIdle { stir() }
    }
    /// The pointer stands still, so the drag has to be told to look what is under it. It takes a few times until it sees the window.
    private func stir() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [self] in
            guard window.isVisible, stirs > 0 else { stirs = 0; return }
            Hands.stir(stirs % 2 == 0)
            stirs -= 1
            stir()
        }
    }
    func close() {
        mouth.entered = nil
        mouth.shown = nil
        window.orderOut(nil)
    }
    /// The pointer is home again. What is still held is seen again and goes on here.
    func giveBack() {
        guard window.isVisible, mouth.isHiding else { close(); return }
        mouth.entered = nil
        // A little later: the drag has to tell its new look before the window is gone.
        mouth.shown = { [unowned self] in stirs = 2; DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in close() } }
        catchIt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in if mouth.shown != nil { close() } }
    }
}
