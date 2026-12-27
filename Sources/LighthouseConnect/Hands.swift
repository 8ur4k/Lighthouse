import AppKit
import LighthouseKit

/// The screens of this Mac as one area, in the coordinates of the pointer (origin at the top left of the main screen).
struct Desk: Equatable {
    var all = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    var screens = [CGRect(x: 0, y: 0, width: 1920, height: 1080)]
    /// Pixels in a metre, on the main screen; 0: unknown.
    var density = 0

    static func now() -> Desk {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let rects = ids.prefix(Int(n)).map { CGDisplayBounds($0) }
        guard let first = rects.first else { return Desk() }
        return Desk(all: rects.dropFirst().reduce(first) { $0.union($1) }, screens: rects, density: density(CGMainDisplayID()))
    }
    private static func density(_ id: CGDirectDisplayID) -> Int {
        let px = CGDisplayBounds(id).size
        var mm = CGDisplayScreenSize(id)
        if (px.width < px.height) != (mm.width < mm.height) { mm = CGSize(width: mm.height, height: mm.width) }     // turned
        guard px.height > 0, mm.width > 50, mm.height > 50 else { return 0 }
        let across = px.width / mm.width, shape = across / (px.height / mm.height)
        // 72 dots in an inch is what macOS says when the screen does not tell its size.
        return abs(across - 72 / 25.4) < 0.002 || shape < 0.85 || shape > 1.18 ? 0 : Int((across * 1000).rounded())
    }

    /// The nearest point that lies on a screen.
    func inside(_ p: CGPoint) -> CGPoint {
        let all = screens.map { s in CGPoint(x: min(max(p.x, s.minX), s.maxX - 1), y: min(max(p.y, s.minY), s.maxY - 1)) }
        return all.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) } ?? p
    }
    /// Does the pointer stand at this outer edge?
    func touches(_ side: ConnectSide, _ p: CGPoint) -> Bool {
        switch side {
        case .left: return p.x < all.minX + 1
        case .right: return p.x >= all.maxX - 1
        case .top: return p.y < all.minY + 1
        case .bottom: return p.y >= all.maxY - 1
        }
    }
    func place(_ side: ConnectSide, _ p: CGPoint) -> Int { Int(side.isVertical ? p.y - all.minY : p.x - all.minX) }
    func point(_ side: ConnectSide, _ place: Int) -> CGPoint {
        let x = all.minX + CGFloat(place), y = all.minY + CGFloat(place)
        switch side {
        case .left: return inside(CGPoint(x: all.minX, y: y))
        case .right: return inside(CGPoint(x: all.maxX - 1, y: y))
        case .top: return inside(CGPoint(x: x, y: all.minY))
        case .bottom: return inside(CGPoint(x: x, y: all.maxY - 1))
        }
    }
}

/// Moves the pointer and types here for the other computer. Everything happens on the queue of `Center`.
final class Hands {
    /// Marks our own events, so that they are not taken for the person's.
    static let mark: Int64 = 0x5048_4f53

    var desk = Desk()
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        s?.userData = Hands.mark
        return s
    }()
    private var at = CGPoint.zero
    private var buttons = Set<Int>()
    private var keys = Set<Int>()
    private var modifiers: UInt64 = 0
    private var clicks = 0, lastClick = (time: 0.0, at: CGPoint.zero, button: -1)
    private var rest = CGPoint.zero
    private var again: DispatchSourceTimer?
    var isAllowed: Bool { AXIsProcessTrusted() }

    func enter(_ side: ConnectSide, _ place: Int) {
        at = desk.point(side, place)
        rest = .zero
        CGWarpMouseCursorPosition(at)
        CGAssociateMouseAndMouseCursorPosition(1)       // ends the pause macOS makes after a jump
        point(0, 0)
    }

    enum Way { case home(Int), homeWithFiles(Int, [URL]) }
    /// Answers with the place along the edge when the pointer wants to go home over it, alone or with files in its hand.
    func move(_ x: Double, _ y: Double, over side: ConnectSide) -> Way? {
        // The person may have moved the mouse of this Mac meanwhile.
        if spot == nil, let real = CGEvent(source: nil)?.location, hypot(real.x - at.x, real.y - at.y) > 2 { at = real }
        let to = CGPoint(x: at.x + x, y: at.y + y)
        if spot == nil, buttons.isEmpty || buttons == [0] {
            let past: Bool
            switch side {
            case .left: past = to.x < desk.all.minX
            case .right: past = to.x > desk.all.maxX - 1
            case .top: past = to.y < desk.all.minY
            case .bottom: past = to.y > desk.all.maxY - 1
            }
            if past {
                if buttons.isEmpty { return .home(desk.place(side, to)) }
                let files = hasOurs ? [] : carried()
                if hasOurs || !files.isEmpty { return .homeWithFiles(desk.place(side, to), files) }
            }
        }
        at = desk.inside(to)
        if spot == nil { point(x, y) }
        return nil
    }

    /// What hangs on the pointer was brought here by the other computer's mouse.
    var hasOurs = false
    /// The number of the drag clipboard that was looked at last: at the press of the button, then once for each drag.
    private var dragSeen = 0
    private var dragged: [URL] = []
    private func carried() -> [URL] {
        let p = NSPasteboard(name: .drag)
        guard p.changeCount != dragSeen else { return dragged }
        dragSeen = p.changeCount
        dragged = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return dragged
    }

    /// Presses the button for files that hang on the pointer already.
    func grab() {
        if let real = CGEvent(source: nil)?.location, spot == nil { at = real }
        button(0, true)
        if spot == nil { point(0, 0) }
    }
    /// Where the files were let go: the pointer stands still there until they have fallen, however quick the hand is.
    private var spot: CGPoint?
    func freeze() { spot = spot ?? at }
    /// Lets the button go. A drag takes several movements until it sees the window that is under it.
    func fall(after moves: Int) {
        guard buttons.contains(0) else { return }
        guard moves > 0 else {
            let on = at
            if let there = spot ?? CGEvent(source: nil)?.location { at = there }
            button(0, false)
            if spot != nil { at = on }
            return
        }
        Self.stir(moves % 2 == 0)
        Center.work.asyncAfter(deadline: .now() + 0.02) { [self] in fall(after: moves - 1) }
    }
    /// The files have been let go, maybe by this Mac's own mouse.
    func fallen() {
        hasOurs = false
        buttons.remove(0)
        guard spot != nil else { return }
        spot = nil
        point(0, 0)
    }
    /// Makes a drag look what is under the pointer, which stands still: one point down, and back the next time.
    static func stir(_ down: Bool) {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.localEventsSuppressionInterval = 0
        s?.userData = mark
        guard let at = CGEvent(source: nil)?.location else { return }
        CGEvent(mouseEventSource: s, mouseType: .leftMouseDragged, mouseCursorPosition: CGPoint(x: at.x, y: at.y + (down ? 1 : -1)), mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private func point(_ x: Double, _ y: Double) {
        let type: CGEventType = buttons.contains(0) ? .leftMouseDragged : buttons.contains(1) ? .rightMouseDragged : buttons.isEmpty ? .mouseMoved : .otherMouseDragged
        let button = buttons.min() ?? 0
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: CGMouseButton(rawValue: UInt32(button)) ?? .left) else { return }
        // Games look only at the way, not at the place: whole points, what is left goes along with the next one.
        rest.x += x; rest.y += y
        let whole = CGPoint(x: rest.x.rounded(.towardZero), y: rest.y.rounded(.towardZero))
        rest.x -= whole.x; rest.y -= whole.y
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(whole.x))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(whole.y))
        post(e)
    }

    private func post(_ e: CGEvent) {
        e.flags = CGEventFlags(rawValue: e.flags.rawValue & ~Self.allModifiers | modifiers)
        e.post(tap: .cghidEventTap)
    }
    private static let allModifiers: UInt64 = CGEventFlags([.maskControl, .maskShift, .maskCommand, .maskAlternate]).rawValue | 0x207f

    func button(_ n: Int, _ down: Bool) {
        guard n < 5, buttons.contains(n) != down else { return }
        if down { buttons.insert(n) } else { buttons.remove(n) }
        if down {
            if n == 0 { dragSeen = NSPasteboard(name: .drag).changeCount; dragged = [] }
            let now = ProcessInfo.processInfo.systemUptime
            let again = n == lastClick.button && now - lastClick.time < NSEvent.doubleClickInterval && hypot(at.x - lastClick.at.x, at.y - lastClick.at.y) < 5
            clicks = again ? clicks + 1 : 1
            lastClick = (now, at, n)
        }
        let type: CGEventType = n == 0 ? (down ? .leftMouseDown : .leftMouseUp) : n == 1 ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .otherMouseDown : .otherMouseUp)
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: CGMouseButton(rawValue: UInt32(n)) ?? .center) else { return }
        e.setIntegerValueField(.mouseEventButtonNumber, value: Int64(n))
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        post(e)
    }

    private var rolled = CGPoint.zero
    /// In notches of a wheel; up and right are positive.
    func scroll(_ x: Double, _ y: Double) {
        rolled.x -= x * 40; rolled.y += y * 40      // points; macOS counts to the left
        let whole = (Int32(rolled.x), Int32(rolled.y))
        guard whole != (0, 0) else { return }
        rolled.x -= Double(whole.0); rolled.y -= Double(whole.1)
        if let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: whole.1, wheel2: whole.0, wheel3: 0) { post(e) }
    }

    func key(_ code: Int, _ down: Bool) {
        guard keys.contains(code) != down else { return }
        if down { keys.insert(code) } else { keys.remove(code) }
        again?.cancel(); again = nil
        if let m = Keys.media(code) { media(m, down); return }
        guard let k = Keys.mac(code) else { return }
        if let f = Keys.flags(k) {
            modifiers = down ? modifiers | f : modifiers & ~f
            // The other key of the pair may still be held.
            for other in keys { if let o = Keys.mac(other).flatMap(Keys.flags) { modifiers |= o } }
            press(k, down, false)
            return
        }
        press(k, down, false)
        // A key that is held goes on by itself; for keys of a keyboard macOS does that, for ours nobody.
        guard down else { return }
        let t = DispatchSource.makeTimerSource(queue: Center.work)
        t.schedule(deadline: .now() + NSEvent.keyRepeatDelay, repeating: max(NSEvent.keyRepeatInterval, 0.015))
        t.setEventHandler { [unowned self] in press(k, true, true) }
        t.resume()
        again = t
    }

    private func press(_ k: Int, _ down: Bool, _ repeated: Bool) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(k), keyDown: down) else { return }
        if repeated { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        post(e)
    }

    private func media(_ key: Int, _ down: Bool) {
        let data = key << 16 | (down ? 0xa : 0xb) << 8
        let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(down ? 0xa00 : 0xb00)), timestamp: 0,
                                   windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent
        e?.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        e?.post(tap: .cghidEventTap)
    }

    /// Nothing may stay pressed when the other one goes; the button that holds files only until they have a place to fall.
    func letGo(butFiles: Bool) {
        for k in keys { key(k, false) }
        for b in buttons where !(butFiles && b == 0) { button(b, false) }
    }
}
