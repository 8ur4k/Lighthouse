import AppKit
import LighthouseKit

/// The lines 1 to 3 at an edge while somebody arranges the screens. The other screen shows the same three, so where they go
/// on in a straight line the pointer does too.
final class Ruler {
    private static let reach: CGFloat = 76, stay = 8.0
    private let window: NSPanel
    private let marks = (1...3).map { Mark($0) }
    private var round = 0

    private final class Mark {
        let line = CALayer(), glow = CALayer(), badge = CATextLayer(), disc = CALayer()
        init(_ n: Int) {
            let purple = NSColor(srgbRed: 0.42, green: 0.13, blue: 0.85, alpha: 1).cgColor
            glow.backgroundColor = purple.copy(alpha: 0.55)
            line.backgroundColor = .white
            disc.backgroundColor = purple
            disc.borderColor = .white
            disc.borderWidth = 2
            disc.cornerRadius = 13
            disc.bounds.size = CGSize(width: 26, height: 26)
            badge.string = "\(n)"
            badge.font = NSFont.systemFont(ofSize: 15, weight: .bold)
            badge.fontSize = 15
            badge.alignmentMode = .center
            badge.bounds.size = CGSize(width: 26, height: 19)
        }
    }

    init() {
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView()
        v.wantsLayer = true
        window.contentView = v
        for m in marks { for l in [m.glow, m.line, m.disc, m.badge] { v.layer?.addSublayer(l) } }
    }

    /// `places` along the edge of the whole desk.
    func show(_ side: ConnectSide, _ places: [Int], desk: Desk) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0       // AppKit counts from below
        let points = places.map { desk.point(side, $0) }

        let all = NSRect(x: desk.all.minX, y: top - desk.all.maxY, width: desk.all.width, height: desk.all.height), reach = Self.reach
        let frame: NSRect
        switch side {
        case .left: frame = NSRect(x: all.minX, y: all.minY, width: reach, height: all.height)
        case .right: frame = NSRect(x: all.maxX - reach, y: all.minY, width: reach, height: all.height)
        case .top: frame = NSRect(x: all.minX, y: all.maxY - reach, width: all.width, height: reach)
        case .bottom: frame = NSRect(x: all.minX, y: all.minY, width: all.width, height: reach)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (m, p) in zip(marks, points) {
            let along = side.isVertical ? top - p.y - 0.5 - frame.minY : p.x + 0.5 - frame.minX
            func put(_ l: CALayer, _ thick: CGFloat) {
                let long = reach - 16, from: CGFloat = side == .right || side == .top ? 16 : 0
                l.frame = side.isVertical ? CGRect(x: from, y: along - thick / 2, width: long, height: thick) : CGRect(x: along - thick / 2, y: from, width: thick, height: long)
            }
            put(m.glow, 7)
            put(m.line, 2)
            let off: CGFloat = side == .right || side == .top ? 16 : reach - 16
            m.disc.position = side.isVertical ? CGPoint(x: off, y: along) : CGPoint(x: along, y: off)
            m.badge.position = m.disc.position
            m.badge.contentsScale = window.backingScaleFactor
        }
        CATransaction.commit()
        window.setFrame(frame, display: false)
        window.alphaValue = 1
        window.orderFrontRegardless()
        round += 1
        let now = round
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stay) { [self] in
            guard now == round else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; window.animator().alphaValue = 0 }, completionHandler: { [self] in if now == round { window.orderOut(nil) } })
        }
    }
}
