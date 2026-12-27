import AppKit
import LighthouseKit

/// Ends a drag of this Mac whose files have gone over to the other computer: an unseen window at the edge takes the drop
/// and does nothing with it. Escape would end more than the drag, such as the view of the desktop, and a release that no
/// hand has made keeps macOS from telling the real one. Everything happens on the main thread.
final class Sink {
    private final class Mouth: NSView {
        var entered: (() -> Void)?
        override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
            // What is dragged is over there now, so its picture goes from here.
            s.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { d, _, _ in d.imageComponentsProvider = { [] } }
            entered?()
            entered = nil
            return answer(s)
        }
        override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { answer(s) }
        override func performDragOperation(_ s: NSDraggingInfo) -> Bool { true }
        override func concludeDragOperation(_ s: NSDraggingInfo?) { window?.orderOut(nil) }
        /// Never one after which the source would remove its files.
        private func answer(_ s: NSDraggingInfo) -> NSDragOperation { [.copy, .link, .generic].first { s.draggingSourceOperationMask.contains($0) } ?? [] }
    }

    private let window = Sink.pane(side: 160)
    private let mouth = Mouth()

    init() {
        mouth.registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
        window.contentView = mouth
    }

    /// A window that cannot be seen, but takes the mouse, and stays where it is when the others make way for the desktop.
    static func pane(side: CGFloat) -> NSPanel {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = NSColor(white: 1, alpha: 0.01)      // a window without any colour lets clicks through
        w.hasShadow = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return w
    }

    /// Lies under the pointer until the drop or `close`; `entered` comes when the drag has arrived in it.
    func open(entered: (() -> Void)? = nil) {
        let at = NSEvent.mouseLocation, half = window.frame.width / 2
        mouth.entered = entered
        window.setFrameOrigin(NSPoint(x: at.x - half, y: at.y - half))
        window.orderFrontRegardless()
        // The pointer stands still, so the drag has to be told to look what is under it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { Hands.stir() }
    }
    func close() {
        mouth.entered = nil
        window.orderOut(nil)
    }
}
