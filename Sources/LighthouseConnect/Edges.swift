import AppKit
import Carbon.HIToolbox
import LighthouseKit

/// Watches the edges of the screen and takes mouse and keyboard along when the pointer goes over to the other computer.
///
/// Two event taps on a thread of their own. `watching` only looks at the movement of the mouse, and only while another
/// computer is there; no key ever reaches it. `taking` is switched on while the pointer is away: then every event of this
/// Mac's mouse and keyboard goes to the other computer and nothing of it to the apps here.
final class Edges: @unchecked Sendable {
    /// What is known about the others; set from the queue of `Center`.
    struct Around: Equatable {
        struct Gate: Equatable { var side: ConnectSide; var offset, length: Int }
        var gates: [Gate] = []
        /// Somebody is there who is not linked: pushing against an edge brings the link about.
        var free = false
    }

    private let center: Center
    private let lock = NSLock()
    private var around = Around()
    private var desk = Desk()
    private var isAway = false
    /// Files that travel with the pointer: their token as soon as they are on their way.
    private var carrying: String?

    // Only on the thread of the taps.
    private var watching: CFMachPort?, taking: CFMachPort?
    private var loop: CFRunLoop?
    private var strength = 0.0
    private var side: ConnectSide?
    private var dragCount = 0
    private var pressed = Set<Int>()
    private var isHidden = false
    private var isDown = false

    /// Shows how hard somebody pushes against our edge (0…1000). On the main thread.
    var pushing: ((ConnectSide, Int, Int) -> Void)?
    /// The pointer went over (true) or is back. On the main thread.
    var away: ((Bool) -> Void)?
    /// Files go over with the pointer; answers with their token, on the main thread as well.
    var carry: (([URL], @escaping (String?) -> Void) -> Void)?

    init(center: Center) { self.center = center }

    /// False without the permission (Accessibility).
    func start() -> Bool {
        guard watching == nil else { return true }
        let me = Unmanaged.passUnretained(self).toOpaque()
        func mask(_ t: [CGEventType]) -> CGEventMask { t.reduce(0) { $0 | 1 << $1.rawValue } }
        // 14: the keys with a picture on them; 18, 19, 20, 29…34: gestures of a trackpad.
        let all = mask([.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                        .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged])
            | [14, 18, 19, 20, 29, 30, 31, 32, 34].reduce(0) { $0 | CGEventMask(1) << $1 }
        guard AXIsProcessTrusted(),
              let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: all, callback: { _, type, event, me in
                  Unmanaged<Edges>.fromOpaque(me!).takeUnretainedValue().take(type, event) ? nil : Unmanaged.passUnretained(event)
              }, userInfo: me)
        else { return false }
        CGEvent.tapEnable(tap: t, enable: false)
        guard let w = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: mask([.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged]), callback: { _, type, event, me in
                                            Unmanaged<Edges>.fromOpaque(me!).takeUnretainedValue().watch(type, event)
                                            return Unmanaged.passUnretained(event)
                                        }, userInfo: me)
        else { return false }
        CGEvent.tapEnable(tap: w, enable: false)
        watching = w; taking = t
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            loop = CFRunLoopGetCurrent()
            for p in [w, t] { CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, p, 0), .commonModes) }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "connect.edges"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        Self.showCursorAlsoFromHere()
        Self.jumpWithoutPause()
        look()
        return true
    }

    /// Runs `f` on the thread of the taps.
    private func there(_ f: @escaping () -> Void) {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, f)
        CFRunLoopWakeUp(loop)
    }
    /// The edges are watched only while there is somebody to go to.
    private func look() {
        guard let watching else { return }
        CGEvent.tapEnable(tap: watching, enable: isWanted)
    }
    private var isWanted: Bool { lock.withLock { !isAway && (around.free || !around.gates.isEmpty) } }
    func set(_ a: Around) {
        guard lock.withLock({ () -> Bool in defer { around = a }; return around != a }) else { return }
        look()
        if a == Around() { there { [self] in appear() } }       // nobody watches the mouse any more
    }
    func set(_ d: Desk) { lock.withLock { desk = d } }

    // MARK: The way over

    private func watch(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS tells it also when we have turned it off ourselves. Doing that again would be told again, without end.
            if isWanted { CGEvent.tapEnable(tap: watching!, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Hands.mark else { return }
        appear()
        hold(type)
        if type == .leftMouseUp { return }
        if type == .leftMouseDown { dragCount = NSPasteboard(name: .drag).changeCount; return }
        let (a, d, already) = lock.withLock { (around, desk, isAway) }
        guard !already else { return }
        let at = event.location, x = event.getDoubleValueField(.mouseEventDeltaX), y = event.getDoubleValueField(.mouseEventDeltaY)
        let out: [ConnectSide: Double] = [.left: -x, .right: x, .top: -y, .bottom: y]
        guard let (s, force) = out.filter({ $0.value > 0 && d.touches($0.key, at) }).max(by: { $0.value < $1.value }) else {
            if let side, !d.touches(side, at) || out[side]! < 0 { relax() }
            return
        }
        let place = d.place(s, at)
        var files: [URL] = []
        if type == .leftMouseDragged {      // only with files in hand, never in the middle of drawing or selecting
            let p = NSPasteboard(name: .drag)
            guard p.changeCount != dragCount else { return }
            files = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !files.isEmpty else { return }
        }
        if a.gates.contains(where: { $0.side == s && place >= $0.offset && place < $0.offset + $0.length }) { go(s, place, files); return }
        guard a.free else { return }
        if side != s { relax() }
        side = s
        // Resistance: the harder it was pushed already, the less a push brings.
        strength += force * (3.4 - strength / 500)
        if strength >= 1000 { go(s, place, files); return }
        tell(s, place, Int(strength))
        pushes += 1
        let now = pushes
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.18) { [self] in there { [self] in if now == pushes { relax() } } }
    }
    private var pushes = 0

    private func tell(_ s: ConnectSide, _ place: Int, _ strength: Int) {
        center.queue.async { [self] in
            // Below 60 it is a touch, not a push; 0 is the end of one, and the other side has to hear of it.
            let there = strength > 0 && strength < 60 ? false : center.push(s, place, strength)
            DispatchQueue.main.async { [self] in pushing?(s, place, there ? strength : 0) }
        }
    }
    private func relax() {
        guard let s = side else { return }
        side = nil; strength = 0; pushes += 1
        tell(s, 0, 0)
    }

    private func go(_ s: ConnectSide, _ place: Int, _ files: [URL]) {
        relax()
        lock.withLock { isAway = true; carrying = files.isEmpty ? nil : "" }
        CGEvent.tapEnable(tap: watching!, enable: false)
        CGEvent.tapEnable(tap: taking!, enable: true)
        CGAssociateMouseAndMouseCursorPosition(0)
        CGDisplayHideCursor(CGMainDisplayID())
        looked = .now()
        pressed = []
        // What is held goes along.
        let held = CGEventSource.flagsState(.hidSystemState).rawValue
        let keys = [kVK_Control, kVK_Shift, kVK_RightShift, kVK_Command, kVK_RightCommand, kVK_Option, kVK_RightOption, kVK_RightControl]
            .filter { let f = Keys.flags($0)!; return held & f == f }
        center.queue.async { [self] in
            center.cross(s, place)
            for k in keys { center.key(Keys.wire(k)!, true) }
        }
        DispatchQueue.main.async { [self] in
            away?(true)
            guard !files.isEmpty else { return }
            carry?(files) { [self] token in
                // Let go already, before the token was there?
                if lock.withLock({ () -> Bool in defer { carrying = carrying == nil ? nil : token }; return carrying == nil }), let token { center.queue.async { [self] in center.drop(token) } }
            }
        }
    }

    /// The other side has given the pointer back; no place: the line is gone.
    func comeBack(_ s: ConnectSide, _ place: Int?) {
        there { [self] in
            guard lock.withLock({ () -> Bool in defer { isAway = false; carrying = nil }; return isAway }) else { return }
            CGEvent.tapEnable(tap: taking!, enable: false)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let place { CGWarpMouseCursorPosition(lock.withLock { desk }.point(s, place)); CGAssociateMouseAndMouseCursorPosition(1) }
            CGDisplayShowCursor(CGMainDisplayID())
            look()
            DispatchQueue.main.async { [self] in away?(false) }
        }
    }

    /// The pointer of the other one has gone home. Ours would be left at the edge, so it hides until somebody here moves it.
    func hide() {
        there { [self] in
            guard !isHidden, !lock.withLock({ isAway || around == Around() }) else { return }
            isHidden = true
            CGDisplayHideCursor(CGMainDisplayID())
        }
    }
    func show() { there { [self] in appear() } }

    /// The screen has changed by itself; macOS may draw the pointer only a moment later.
    func check() {
        for wait in [0.05, 0.4] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in there { [self] in keepHidden() } } }
    }
    private var looked = DispatchTime.now()
    /// macOS draws a hidden pointer again when another app comes to the front or a menu bar slides in, although nobody has
    /// asked for it: a second pointer that does nothing. Only hiding it anew helps; showing it first keeps the count right.
    private func keepHidden() {
        guard DispatchTime.now() > looked + 0.05 else { return }
        looked = .now()
        guard isHidden || lock.withLock({ isAway }), Self.isDrawn?() != 0 else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        CGDisplayHideCursor(CGMainDisplayID())
        if !isHidden { CGAssociateMouseAndMouseCursorPosition(0) }
    }
    private func appear() {
        guard isHidden else { return }
        isHidden = false
        CGDisplayShowCursor(CGMainDisplayID())
    }

    /// The person wants the mouse back by other means than the edge.
    func fetch() {
        center.queue.async { [self] in center.back() }
    }

    /// Whether the button of this Mac's own mouse is held, also when it was pressed over there.
    var isHeld: Bool { lock.withLock { isDown } }
    private func hold(_ type: CGEventType) {
        if type == .leftMouseDown || type == .leftMouseUp { lock.withLock { isDown = type == .leftMouseDown } }
    }

    // MARK: While away

    /// True: the event belongs to the other computer.
    private func take(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard lock.withLock({ isAway }) else { return false }
            // Without the permission it would be off for good, and the pointer lost.
            if AXIsProcessTrusted() { CGEvent.tapEnable(tap: taking!, enable: true) } else { fetch() }
            return false
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Hands.mark else { return false }
        let c = center
        hold(type)
        keepHidden()
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let x = event.getDoubleValueField(.mouseEventDeltaX), y = event.getDoubleValueField(.mouseEventDeltaY)
            c.queue.async { c.move(x, y) }
        case .leftMouseDown: button(0, true)
        case .leftMouseUp:
            let token = lock.withLock { () -> String? in defer { carrying = nil }; return carrying }
            guard let token else { button(0, false); break }
            if !token.isEmpty { c.queue.async { c.drop(token) } }
            return false        // the drag here ends with it, in the sink
        case .rightMouseDown: button(1, true)
        case .rightMouseUp: button(1, false)
        case .otherMouseDown, .otherMouseUp:
            let n = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            if n < 5 { button(n, type == .otherMouseDown) }
        case .scrollWheel:
            // One notch of a wheel is 1; ten points of a trackpad are as much as a line.
            let fine = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let y = event.getDoubleValueField(fine ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis1) / (fine ? 40 : 1)
            let x = -event.getDoubleValueField(fine ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventFixedPtDeltaAxis2) / (fine ? 40 : 1)
            c.queue.async { c.scroll(x, y) }
        case .keyDown, .keyUp:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return true }
            return key(Keys.wire(Int(event.getIntegerValueField(.keyboardEventKeycode))), type == .keyDown)
        case .flagsChanged:
            let k = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard let code = Keys.wire(k) else { return true }      // fn
            if k == kVK_CapsLock { _ = key(code, true); return key(code, false) }
            guard let f = Keys.flags(k) else { return true }
            return key(code, event.flags.rawValue & f == f)
        default:
            if type.rawValue == 14, let e = NSEvent(cgEvent: event), e.subtype.rawValue == 8, let code = Keys.wire(media: e.data1 >> 16 & 0xffff) {
                guard e.data1 & 1 == 0 else { return true }
                return key(code, e.data1 >> 8 & 0xff == 0xa)
            }
        }
        return true
    }

    private func button(_ n: Int, _ down: Bool) { center.queue.async { [center] in center.button(n, down) } }
    /// A key that went down here comes up here too, or it would stay pressed.
    private func key(_ code: Int?, _ down: Bool) -> Bool {
        guard let code else { return true }
        if down { pressed.insert(code) } else if pressed.remove(code) == nil {
            center.queue.async { [center] in center.key(code, false) }
            return false
        }
        center.queue.async { [center] in center.key(code, down) }
        return true
    }

    /// After the pointer is put somewhere macOS ignores the hand for a quarter of a second, and it would stick to the edge it
    /// has come home over. Connecting mouse and pointer anew ends that in some versions of macOS, in others only this does;
    /// Swift no longer knows it, and its successor speaks of events that are posted, not of this.
    private static func jumpWithoutPause() {
        typealias Set = @convention(c) (CFTimeInterval) -> Int32
        guard let lib = dlopen(nil, RTLD_NOW), let f = dlsym(lib, "CGSetLocalEventsSuppressionInterval") else { return }
        _ = unsafeBitCast(f, to: Set.self)(0)
    }

    /// Whether the pointer is really on the screen, whoever hides it. Deprecated without anything in its place, so Swift does
    /// not know it any more.
    private static let isDrawn: (@convention(c) () -> Int32)? = dlopen(nil, RTLD_NOW).flatMap { dlsym($0, "CGCursorIsVisible") }
        .map { unsafeBitCast($0, to: (@convention(c) () -> Int32).self) }

    /// Only the app in front may hide the pointer, unless the window server is told otherwise.
    private static func showCursorAlsoFromHere() {
        typealias Default = @convention(c) () -> Int32
        typealias Set = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let lib = dlopen(nil, RTLD_NOW), let a = dlsym(lib, "_CGSDefaultConnection"), let b = dlsym(lib, "CGSSetConnectionProperty") else { return }
        let me = unsafeBitCast(a, to: Default.self)()
        _ = unsafeBitCast(b, to: Set.self)(me, me, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
