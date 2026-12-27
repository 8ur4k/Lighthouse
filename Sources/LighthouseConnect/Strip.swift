import AppKit
import LighthouseKit

/// The light at the edge of the screen while somebody pushes against it, here or on the other computer. It swells where
/// the pointer is; on the side that gets it the pointer comes out of the edge bit by bit, so that both screens look like one.
final class Strip {
    private static let depth: CGFloat = 44, length: CGFloat = 420
    private let window: NSPanel
    private let light = CAShapeLayer(), glow = CAShapeLayer(), arrow = CALayer()
    private var shown = false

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
        let purple = NSColor(srgbRed: 0.66, green: 0.52, blue: 1, alpha: 1)
        glow.fillColor = purple.withAlphaComponent(0.55).cgColor
        glow.shadowColor = purple.cgColor
        glow.shadowOpacity = 1
        glow.shadowRadius = 10
        glow.shadowOffset = .zero
        light.fillColor = NSColor(srgbRed: 0.97, green: 0.95, blue: 1, alpha: 0.95).cgColor
        let image = NSCursor.arrow.image
        arrow.contents = image
        arrow.contentsGravity = .resize
        arrow.bounds.size = image.size
        arrow.anchorPoint = CGPoint(x: NSCursor.arrow.hotSpot.x / image.size.width, y: 1 - NSCursor.arrow.hotSpot.y / image.size.height)
        for l in [glow, light, arrow] { v.layer?.addSublayer(l) }
    }

    /// A smooth hill that lies on the edge: `x` runs along it, `y` away from it.
    private static func hill(height h: CGFloat, half w: CGFloat, middle m: CGFloat, side: ConnectSide) -> CGPath {
        func at(_ along: CGFloat, _ off: CGFloat) -> CGPoint {
            switch side {
            case .left: return CGPoint(x: off, y: along)
            case .right: return CGPoint(x: depth - off, y: along)
            case .bottom: return CGPoint(x: along, y: off)
            case .top: return CGPoint(x: along, y: depth - off)
            }
        }
        let p = CGMutablePath()
        p.move(to: at(m - w, 0))
        p.addCurve(to: at(m, h), control1: at(m - w * 0.45, 0), control2: at(m - w * 0.4, h))
        p.addCurve(to: at(m + w, 0), control1: at(m + w * 0.4, h), control2: at(m + w * 0.45, 0))
        p.closeSubpath()
        return p
    }

    /// `place` along the edge of the whole desk; `strength` 0…1000, 0 lets the light sink away.
    func show(_ side: ConnectSide, _ place: Int, _ strength: Int, arriving: Bool, desk: Desk) {
        guard strength > 0 else { hide(); return }
        let at = desk.point(side, place)
        let top = NSScreen.screens.first?.frame.maxY ?? 0       // AppKit counts from below
        let middle = side.isVertical ? top - at.y : at.x
        let from = middle - Self.length / 2
        let frame: NSRect
        switch side {
        case .left: frame = NSRect(x: at.x, y: from, width: Self.depth, height: Self.length)
        case .right: frame = NSRect(x: at.x + 1 - Self.depth, y: from, width: Self.depth, height: Self.length)
        case .top: frame = NSRect(x: from, y: top - at.y - Self.depth, width: Self.length, height: Self.depth)
        case .bottom: frame = NSRect(x: from, y: top - at.y - 1, width: Self.length, height: Self.depth)
        }
        let s = CGFloat(min(strength, 1000)) / 1000
        let new = !shown
        if new {
            shown = true
            window.alphaValue = 1
            window.setFrame(frame, display: false)
            window.orderFrontRegardless()
        } else if window.frame != frame { window.setFrame(frame, display: false) }
        CATransaction.begin()
        CATransaction.setAnimationDuration(new ? 0 : 0.09)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let m = Self.length / 2
        for (l, more) in [(light, 0.0), (glow, 4.0)] {
            let path = Self.hill(height: 3 + 11 * s + more, half: 60 + 110 * s, middle: m, side: side)
            if !new, let old = l.presentation()?.path {
                let a = CABasicAnimation(keyPath: "path")
                a.fromValue = old
                l.add(a, forKey: "path")
            }
            l.path = path
        }
        // The tip of the arrow comes out from halfway on.
        arrow.isHidden = !arriving || s < 0.35
        let out = -20 + 30 * (s - 0.35) / 0.65
        switch side {
        case .left: arrow.position = CGPoint(x: out, y: m)
        case .right: arrow.position = CGPoint(x: Self.depth - out - 10, y: m)
        case .top: arrow.position = CGPoint(x: m, y: Self.depth - out)
        case .bottom: arrow.position = CGPoint(x: m, y: out + 10)
        }
        CATransaction.commit()
    }

    func hide() {
        guard shown else { return }
        shown = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.22; window.animator().alphaValue = 0 }, completionHandler: { [self] in
            guard !shown else { return }
            window.orderOut(nil)
            for l in [light, glow] { l.path = nil }
        })
    }
}
