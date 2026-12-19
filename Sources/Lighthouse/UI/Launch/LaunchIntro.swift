import SwiftUI
import AppKit

/// Opening scene. Before the main window shows, the screen goes dark, a lighthouse rises from the bottom edge, its
/// lamp lights and two beams sweep the whole screen. They keep turning until the app is ready (and at least for a
/// couple of turns), then a curtain of light runs over the main window from left to right and reveals it where it
/// passes, as if it had been standing in the dark. The tower stays behind the window and the dark lifts.
///
/// The main window is kept at alpha 0 until the sweep starts; the overlay is a click-through borderless window above
/// everything, drawn by one `Canvas` per frame on the GPU (`drawingGroup`). Off with `launchAnimation = false` or
/// when the system asks for reduced motion.
@MainActor
final class LaunchIntro {
    static let shared = LaunchIntro()

    /// Seconds from the first frame.
    enum T {
        static let darkIn = 0.35
        static let riseStart = 0.10
        static let riseLength = 1.20
        static let ignite = 1.05
        static let spinPeriod = 4.5           // one calm turn of the beacon (1.55 s tired the eyes, 6.5 s took too long)
        static let spinRamp = 1.0
        /// A beam faces the viewer every half turn. The first pass after the lamp lights only sweeps the dark; the
        /// window is revealed on the first pass after this time at which loading is done (fast launch: the second pass).
        static let minSpinUntil = 3.1
        static let windowSettle = 0.40        // window shown this long before it may be revealed
        static let openWindowAfter = 1.0      // no window by then (closed last time): open it ourselves
        static let giveUpOnWindow = 7.0
        /// The reveal is the beam itself: it starts when a beam turning toward the viewer is this far (radians) from
        /// pointing sideways, and its light falls on the window, crossing it from left to right.
        static let revealAngle = 0.50
        static var sweep: Double { (Double.pi - 2 * revealAngle) / (2 * Double.pi / spinPeriod) }
        static let fadeOut = 0.75
        static let fadeOverlap = 0.25

        /// Beacon angle about the tower's vertical axis: speeds up smoothly, then turns at a steady rate.
        static func theta(_ t: Double) -> Double {
            let w = 2 * Double.pi / spinPeriod, r = spinRamp
            let u = t - ignite
            let start = revealAngle             // the first beam lights up turning toward the viewer from the left
            guard u > 0 else { return start }
            let a = u < r ? w * u * u / (2 * r) : w * (u - r / 2)
            return a + start
        }
        /// Angle of whichever beam faces the viewer, 0…π (0 = pointing left, π/2 = at the viewer, π = right).
        static func frontAngle(_ t: Double) -> Double {
            let a = theta(t).truncatingRemainder(dividingBy: .pi)
            return a < 0 ? a + .pi : a
        }
    }

    /// Opens the main window when SwiftUI did not (it was closed when the app last quit). Set by the app's commands.
    var openMainWindow: (() -> Void)?
    private var askedToOpen = false
    private var lastTick = 0.0

    static var enabled: Bool {
        let on = UserDefaults.standard.object(forKey: "launchAnimation") as? Bool ?? true
        return on && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var overlay: NSWindow?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private weak var mainWindow: NSWindow?
    private var mainSeenAt: Double?

    /// Read by the view every frame.
    private(set) var startDate: Date?
    private(set) var revealAt: Double?
    private(set) var windowRect: CGRect?

    var isRunning: Bool { overlay != nil }
    /// `--intro-demo`: log the timings and quit when done.
    var demo = false
    var frames = 0

    func begin() {
        guard overlay == nil, Self.enabled, let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        // Keep the main window invisible from its very first appearance until the light reaches it.
        let nc = NotificationCenter.default
        for name in [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let w = n.object as? NSWindow else { return }
                    self.consider(w)
                }
            })
        }

        let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
        w.identifier = NSUserInterfaceItemIdentifier("wt-launch-intro")
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .screenSaver
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: LaunchIntroView())
        host.frame = CGRect(origin: .zero, size: screen.frame.size)
        w.contentView = host
        w.setFrame(screen.frame, display: false)
        w.orderFrontRegardless()
        overlay = w
        NSApp.activate(ignoringOtherApps: true)

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        if demo {   // stands in for the real window, appearing a moment into the scene like a slow launch
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let d = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                d.identifier = NSUserInterfaceItemIdentifier("main-demo")
                d.title = "Lighthouse (demo)"
                d.center()
                d.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func isMain(_ w: NSWindow) -> Bool {
        // Sheets (the "what's new" card after an update, onboarding) must never be hidden: an invisible sheet still
        // blocks its window, and 1.2.5 left the whole app unclickable that way.
        guard w !== overlay, !(w is NSPanel), !w.isSheet, w.sheetParent == nil, w.styleMask.contains(.titled) else { return false }
        let id = w.identifier?.rawValue ?? ""
        if id == "main" || id.hasPrefix("main-") { return true }
        // SwiftUI's own naming may change: any other ordinary titled window but Settings counts too.
        return id.range(of: "settings", options: .caseInsensitive, locale: nil) == nil && !id.hasPrefix("wt-")
    }

    private func consider(_ w: NSWindow) {
        guard isMain(w), mainWindow == nil || w === mainWindow else { return }
        if revealAt == nil, w.alphaValue != 0 { w.alphaValue = 0 }
        if w.isMiniaturized { w.deminiaturize(nil) }
        if mainWindow == nil {
            mainWindow = w
            mainSeenAt = elapsed
            bringToFront()
        }
    }

    private var elapsed: Double {
        guard let s = startDate else { return 0 }
        return Date().timeIntervalSince(s)
    }

    private func tick() {
        // The clock starts with the first frame, after launch work, so nothing of the rise is skipped.
        if startDate == nil { startDate = Date() }
        let t = elapsed
        if mainWindow == nil, let w = NSApp.windows.first(where: isMain) { consider(w) }
        if mainWindow == nil, !askedToOpen, t >= T.openWindowAfter, let open = openMainWindow {
            askedToOpen = true
            open()
        }
        if let w = mainWindow, revealAt == nil, w.alphaValue != 0 { w.alphaValue = 0 }
        updateWindowRect()

        if revealAt == nil {
            let ready: Bool
            if let seen = mainSeenAt, mainWindow?.isVisible == true { ready = t - seen >= T.windowSettle }
            else { ready = t >= T.giveUpOnWindow }
            if ready && t >= T.minSpinUntil {
                if windowRect == nil {
                    revealAt = t - T.sweep                          // no window to light: just lift the dark
                } else {
                    // Wait for the next beam to swing toward the viewer, so its light is what uncovers the window.
                    let a0 = T.frontAngle(lastTick), a1 = T.frontAngle(t)
                    if a0 < T.revealAngle && a1 >= T.revealAngle && a1 - a0 < 1 {
                        revealAt = t - (a1 - T.revealAngle) / (2 * Double.pi / T.spinPeriod)
                    }
                }
                if revealAt != nil {
                    showAllWindows()
                    bringToFront()
                }
            }
        } else if let r = revealAt, t >= r + T.sweep - T.fadeOverlap + T.fadeOut + 0.05 {
            finish()
        }
        lastTick = t
    }

    /// Every window of ours is visible again: whatever happened in between, nothing may stay at alpha 0.
    private func showAllWindows() {
        for w in NSApp.windows where w !== overlay && w.alphaValue < 1 { w.alphaValue = 1 }
    }

    /// The window must open in front and focused, also when `open` started us from a background script (update
    /// restart): otherwise the light would reveal it behind other apps' windows.
    private func bringToFront() {
        if #available(macOS 14.0, *) { NSApp.activate() }
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        mainWindow?.orderFrontRegardless()
    }

    private func updateWindowRect() {
        guard let o = overlay, let w = mainWindow, w.isVisible else { windowRect = nil; return }
        let s = o.frame, f = w.frame
        let r = CGRect(x: f.minX - s.minX, y: s.maxY - f.maxY, width: f.width, height: f.height)
        windowRect = r.intersects(CGRect(origin: .zero, size: s.size)) ? r : nil
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        showAllWindows()
        overlay?.orderOut(nil)
        if !demo { bringToFront() }
        overlay?.contentView = nil
        overlay = nil
        if demo {
            let t = elapsed
            print(String(format: "intro: window seen %.2f s, reveal %.2f s, done %.2f s, %.0f fps", mainSeenAt ?? -1, revealAt ?? -1, t, Double(frames) / max(t, 0.01)))
            exit(0)
        }
    }
}

// MARK: - Drawing

private struct LaunchIntroView: View {
    var body: some View {
        TimelineView(.animation) { tl in
            let intro = LaunchIntro.shared
            let t = intro.startDate.map { tl.date.timeIntervalSince($0) } ?? 0
            let _ = (intro.frames += 1)
            let scene = IntroScene(t: t, revealAt: intro.revealAt, window: intro.windowRect)
            Canvas(rendersAsynchronously: false) { ctx, size in scene.draw(in: &ctx, size: size) }
        }
        .drawingGroup()
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
private func smooth(_ x: Double) -> Double { let c = clamp01(x); return c * c * (3 - 2 * c) }
private func easeOutQuint(_ x: Double) -> Double { let c = clamp01(x); return 1 - pow(1 - c, 5) }
private func easeInOutCubic(_ x: Double) -> Double {
    let c = clamp01(x)
    return c < 0.5 ? 4 * c * c * c : 1 - pow(-2 * c + 2, 3) / 2
}

private extension Color {
    static let introDark = Color(red: 0.010, green: 0.018, blue: 0.032)
    static let introBeam = Color(red: 0.82, green: 0.97, blue: 1.0)
    static let introSteel = Color(red: 0.11, green: 0.14, blue: 0.19)
    static let introSteelDeep = Color(red: 0.035, green: 0.05, blue: 0.075)
    static let introSteelLit = Color(red: 0.24, green: 0.31, blue: 0.40)
    static let introWarm = Color(red: 1.0, green: 0.80, blue: 0.52)
}

private struct IntroScene {
    let t: Double
    let revealAt: Double?
    let window: CGRect?

    typealias TT = LaunchIntro.T

    // Phase values
    /// 0…1 while the front beam's light crosses the window (follows the beam's angle, so it is linear in time).
    var sweep: Double { revealAt.map { clamp01((t - $0) / TT.sweep) } ?? 0 }
    var exit: Double { revealAt.map { smooth((t - $0 - TT.sweep + TT.fadeOverlap) / TT.fadeOut) } ?? 0 }
    var dark: Double { smooth(t / TT.darkIn) * 0.95 * (1 - exit) }
    var rise: Double { easeOutQuint((t - TT.riseStart) / TT.riseLength) }
    var ignite: Double { smooth((t - TT.ignite) / 0.5) }

    var theta: Double { TT.theta(t) }

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let H = min(size.height * 0.64, size.width * 0.56)
        let cx = size.width / 2
        let sink = (1 - rise) * (H + 60) + exit * exit * H * 0.10
        let top = size.height - H * 0.97 + sink
        let geo = TowerGeo(cx: cx, top: top, H: H)
        let lamp = geo.lamp
        let beamFade = ignite * (1 - exit)
        let beams = [theta, theta + .pi].map { Beam(theta: $0, origin: lamp, H: H, reach: hypot(size.width, size.height) * 1.05) }

        ctx.drawLayer { l in
            // Night
            let full = CGRect(origin: .zero, size: size)
            l.fill(Path(full), with: .linearGradient(Gradient(colors: [Color.introDark.opacity(dark), Color(red: 0.02, green: 0.045, blue: 0.07).opacity(dark)]),
                                                  startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            // Ground glow where the tower comes up
            let glowA = 0.30 * smooth(t / 0.6) * (1 - exit)
            // An ellipse-shaped glow: a round gradient squashed vertically, so it has no hard edge.
            var gl = l
            gl.translateBy(x: cx, y: size.height)
            gl.scaleBy(x: 1, y: 0.38)
            let gr = size.width * 0.45
            gl.fill(Path(ellipseIn: CGRect(x: -gr, y: -gr, width: gr * 2, height: gr * 2)),
                    with: .radialGradient(Gradient(stops: [.init(color: Color.wtAccent.opacity(glowA), location: 0),
                                                           .init(color: Color.wtAccent.opacity(glowA * 0.35), location: 0.45),
                                                           .init(color: Color.wtAccent.opacity(glowA * 0.08), location: 0.75),
                                                           .init(color: .clear, location: 1)]),
                                          center: .zero, startRadius: 0, endRadius: gr))

            // Halo of the lamp over the whole scene
            let halo = 0.28 * ignite * (1 - exit)
            l.fill(Path(full), with: .radialGradient(Gradient(colors: [Color.wtAccent.opacity(halo), Color.wtAccent.opacity(halo * 0.25), .clear]),
                                                     center: lamp, startRadius: 0, endRadius: H * 0.9))

            // Beams pointing away pass behind the tower
            for b in beams where b.facing < 0 { b.draw(in: &l, intensity: beamFade) }
            geo.draw(in: &l, t: t, ignite: ignite, theta: theta, alpha: 1 - exit)
            for b in beams where b.facing >= 0 { b.draw(in: &l, intensity: beamFade) }

            drawMotes(in: &l, size: size, beams: beams, intensity: beamFade)
            drawFlare(in: &l, size: size, lamp: lamp, H: H)

            // Where the beam's light has fallen, the window shows through everything drawn so far.
            if let w = window, revealAt != nil, let spot = spot(on: w, lamp: lamp) {
                var cut = l
                cut.blendMode = .destinationOut
                cut.clip(to: Path(roundedRect: w, cornerRadius: 20, style: .continuous))
                // Everything the light has already crossed…
                cut.fill(Path(CGRect(x: w.minX - 2, y: w.minY, width: max(0, spot.x - w.minX + 2), height: w.height)),
                         with: .color(.black))
                // …and the pool of light itself, round at its leading edge.
                var e = cut
                e.translateBy(x: spot.x, y: spot.y)
                e.scaleBy(x: 1, y: spot.ry / spot.rx)
                e.fill(Path(ellipseIn: CGRect(x: -spot.rx, y: -spot.rx, width: spot.rx * 2, height: spot.rx * 2)),
                       with: .radialGradient(Gradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                                              .init(color: .black.opacity(0.5), location: 0.72), .init(color: .clear, location: 1)]),
                                             center: .zero, startRadius: 0, endRadius: spot.rx))
            }
        }

        if let w = window, sweep > 0, sweep < 1, let spot = spot(on: w, lamp: lamp) { drawLight(in: &ctx, spot: spot) }
    }

    struct Spot { let x: Double; let y: Double; let rx: Double; let ry: Double }

    /// Where the front beam's light falls on the window's plane, which stands between the tower and the viewer: a beam
    /// at angle a (0 left, π/2 toward the viewer, π right) lands at lamp.x − D·cot a, so the pool runs left to right,
    /// fastest at the edges and slowest in the middle, like a real searchlight sweeping a wall.
    private func spot(on w: CGRect, lamp: CGPoint) -> Spot? {
        guard let r = revealAt, t >= r else { return nil }
        let a0 = TT.revealAngle
        let a = a0 + sweep * (Double.pi - 2 * a0)
        let rx = max(170, w.width * 0.22), ry = w.height * 1.2
        let reach = max(lamp.x - (w.minX - rx * 0.6), (w.maxX + rx * 0.6) - lamp.x)
        let d = reach / (cos(a0) / sin(a0))
        let x = lamp.x - d * cos(a) / sin(a)
        return Spot(x: x, y: w.midY, rx: rx, ry: ry)
    }

    /// The pool of light on the window, brightest in its middle, with a glow that trails behind it.
    private func drawLight(in ctx: inout GraphicsContext, spot: Spot) {
        let k = smooth(sweep * 7) * smooth((1 - sweep) * 7)
        guard k > 0.005 else { return }
        var c = ctx
        c.blendMode = .plusLighter
        var e = c
        e.translateBy(x: spot.x, y: spot.y)
        e.scaleBy(x: 1, y: spot.ry / spot.rx)
        let r = spot.rx * 1.25
        e.fill(Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
               with: .radialGradient(Gradient(stops: [.init(color: Color.white.opacity(0.40 * k), location: 0),
                                                      .init(color: Color.introBeam.opacity(0.20 * k), location: 0.25),
                                                      .init(color: Color.wtAccent.opacity(0.10 * k), location: 0.55),
                                                      .init(color: Color.wtAccent.opacity(0.03 * k), location: 0.8),
                                                      .init(color: .clear, location: 1)]),
                                     center: .zero, startRadius: 0, endRadius: r))
    }

    /// Dust in the air, lit only where a beam crosses it.
    private func drawMotes(in ctx: inout GraphicsContext, size: CGSize, beams: [Beam], intensity: Double) {
        guard intensity > 0.01 else { return }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        for _ in 0..<140 {
            let bx = rnd(), by = rnd(), sp = 0.15 + rnd() * 0.5, ph = rnd() * 6.28, r = 0.6 + rnd() * 1.8
            let x = (bx * size.width + sin(t * 0.4 * sp + ph) * 18).truncatingRemainder(dividingBy: size.width)
            var y = (by * size.height - t * 9 * sp).truncatingRemainder(dividingBy: size.height)
            if y < 0 { y += size.height }
            let p = CGPoint(x: x, y: y)
            let lit = beams.map { $0.light(at: p) }.max() ?? 0
            guard lit > 0.02 else { continue }
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                     with: .color(Color.introBeam.opacity(min(1, lit * 1.3) * intensity)))
        }
    }

    /// When a beam points at the viewer the lamp flares across the screen.
    private func drawFlare(in ctx: inout GraphicsContext, size: CGSize, lamp: CGPoint, H: Double) {
        let f = pow(abs(sin(theta)), 14) * ignite * (1 - exit) * (1 - 0.5 * sweep)
        guard f > 0.005 else { return }
        var c = ctx
        c.blendMode = .plusLighter
        c.fill(Path(ellipseIn: CGRect(x: lamp.x - size.height * 0.7, y: lamp.y - size.height * 0.7, width: size.height * 1.4, height: size.height * 1.4)),
               with: .radialGradient(Gradient(colors: [Color.introBeam.opacity(0.40 * f), Color.wtAccent.opacity(0.10 * f), .clear]),
                                     center: lamp, startRadius: 0, endRadius: size.height * 0.7))
        // Anamorphic streak
        let sw = size.width * 0.9, sh = max(6, H * 0.018)
        c.fill(Path(ellipseIn: CGRect(x: lamp.x - sw / 2, y: lamp.y - sh / 2, width: sw, height: sh)),
               with: .linearGradient(Gradient(colors: [.clear, Color.wtAccent.opacity(0.55 * f), .white.opacity(0.9 * f), Color.wtAccent.opacity(0.55 * f), .clear]),
                                     startPoint: CGPoint(x: lamp.x - sw / 2, y: 0), endPoint: CGPoint(x: lamp.x + sw / 2, y: 0)))
    }
}

// MARK: - Beam

private struct Beam {
    let origin: CGPoint
    let end: CGPoint
    let halfStart: Double
    let halfEnd: Double
    let length: Double
    let dir: CGVector      // unit, on screen
    let facing: Double     // +1 toward the viewer, −1 away

    init(theta: Double, origin: CGPoint, H: Double, reach: Double) {
        // Seen from a little below the lamp: beams toward the viewer dip, beams away rise slightly.
        let dx = -cos(theta), dy = 0.16 * sin(theta)
        let m = max(hypot(dx, dy), 0.0001)
        self.origin = origin
        self.facing = sin(theta)
        self.length = reach * m
        self.dir = CGVector(dx: dx / m, dy: dy / m)
        self.end = CGPoint(x: origin.x + dx * reach, y: origin.y + dy * reach)
        self.halfStart = H * 0.016
        self.halfEnd = reach * 0.075 * (1 + 0.4 * sin(theta))
    }

    private func wedge(_ k: Double) -> Path {
        let n = CGVector(dx: -dir.dy, dy: dir.dx)
        var p = Path()
        p.move(to: CGPoint(x: origin.x + n.dx * halfStart * k, y: origin.y + n.dy * halfStart * k))
        p.addLine(to: CGPoint(x: end.x + n.dx * halfEnd * k, y: end.y + n.dy * halfEnd * k))
        p.addLine(to: CGPoint(x: end.x - n.dx * halfEnd * k, y: end.y - n.dy * halfEnd * k))
        p.addLine(to: CGPoint(x: origin.x - n.dx * halfStart * k, y: origin.y - n.dy * halfStart * k))
        p.closeSubpath()
        return p
    }

    func draw(in ctx: inout GraphicsContext, intensity: Double) {
        let i = intensity * (0.62 + 0.38 * facing)
        guard i > 0.005 else { return }
        var c = ctx
        c.blendMode = .plusLighter
        for (k, a) in [(2.2, 0.045), (1.75, 0.06), (1.35, 0.08), (1.0, 0.10), (0.7, 0.13), (0.42, 0.17)] {
            c.fill(wedge(k), with: .linearGradient(
                Gradient(stops: [.init(color: Color.introBeam.opacity(a * i), location: 0),
                                 .init(color: Color.introBeam.opacity(a * i * 0.55), location: 0.25),
                                 .init(color: Color.wtAccent.opacity(a * i * 0.18), location: 0.65),
                                 .init(color: .clear, location: 1)]),
                startPoint: origin, endPoint: end))
        }
    }

    /// 0…1: how much of this beam falls on a point.
    func light(at p: CGPoint) -> Double {
        let vx = p.x - origin.x, vy = p.y - origin.y
        let along = vx * dir.dx + vy * dir.dy
        guard along > 0, along < length else { return 0 }
        let perp = abs(vx * dir.dy - vy * dir.dx)
        let f = along / length
        let half = halfStart + (halfEnd - halfStart) * f
        guard perp < half else { return 0 }
        return (1 - perp / half) * (1 - f) * (0.6 + 0.4 * facing)
    }
}

// MARK: - Tower

private struct TowerGeo {
    let cx: Double
    let top: Double
    let H: Double

    func y(_ u: Double) -> Double { top + u * H }
    var lamp: CGPoint { CGPoint(x: cx, y: y(0.178)) }

    private func trapezoid(_ u0: Double, _ u1: Double, _ w0: Double, _ w1: Double) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: cx - w0 * H / 2, y: y(u0)))
        p.addLine(to: CGPoint(x: cx + w0 * H / 2, y: y(u0)))
        p.addLine(to: CGPoint(x: cx + w1 * H / 2, y: y(u1)))
        p.addLine(to: CGPoint(x: cx - w1 * H / 2, y: y(u1)))
        p.closeSubpath()
        return p
    }

    /// Body shading across the width: dark on the left, the lamp-side catches cyan on the right edge.
    private func steel(_ w: Double, lit: Double, alpha: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: [
            .init(color: Color.wtAccent.opacity(0.35 * lit * alpha), location: 0),
            .init(color: Color.introSteelDeep.opacity(alpha), location: 0.06),
            .init(color: Color.introSteel.opacity(alpha), location: 0.45),
            .init(color: Color.introSteelLit.opacity(alpha), location: 0.78),
            .init(color: Color.introSteel.opacity(alpha), location: 0.93),
            .init(color: Color.wtAccent.opacity(0.55 * lit * alpha), location: 1),
        ]), startPoint: CGPoint(x: cx - w * H / 2, y: 0), endPoint: CGPoint(x: cx + w * H / 2, y: 0))
    }

    func draw(in ctx: inout GraphicsContext, t: Double, ignite: Double, theta: Double, alpha a: Double) {
        guard a > 0.001 else { return }
        let rim = 0.35 + 0.65 * ignite
        let line = max(1, H * 0.0028)

        // Shaft
        let shaftTop = 0.265, shaftW0 = 0.13, shaftW1 = 0.215
        func shaftHalf(_ u: Double) -> Double { (shaftW0 + (shaftW1 - shaftW0) * (u - shaftTop) / (1 - shaftTop)) * H / 2 }
        let shaft = trapezoid(shaftTop, 1.06, shaftW0, shaftHalf(1.06) * 2 / H)
        ctx.fill(shaft, with: steel(0.17, lit: rim, alpha: a))
        // Lamp light falling down the shaft
        ctx.fill(shaft, with: .linearGradient(Gradient(colors: [Color.wtAccent.opacity(0.22 * ignite * a), .clear]),
                                              startPoint: CGPoint(x: cx, y: y(shaftTop)), endPoint: CGPoint(x: cx, y: y(0.6))))

        // Vertical seams
        for s in [-0.42, 0.0, 0.42] {
            var p = Path()
            p.move(to: CGPoint(x: cx + s * shaftHalf(shaftTop), y: y(shaftTop)))
            p.addLine(to: CGPoint(x: cx + s * shaftHalf(1.06), y: y(1.06)))
            ctx.stroke(p, with: .color(.black.opacity(0.35 * a)), lineWidth: line * 0.8)
        }
        // Ring bands
        for u in [0.36, 0.50, 0.64, 0.78, 0.92] {
            let hw = shaftHalf(u)
            ctx.fill(Path(CGRect(x: cx - hw, y: y(u), width: hw * 2, height: H * 0.011)),
                     with: .linearGradient(Gradient(colors: [Color.introSteelDeep.opacity(a), Color.introSteelLit.opacity(0.9 * a), Color.introSteel.opacity(a)]),
                                           startPoint: CGPoint(x: cx - hw, y: 0), endPoint: CGPoint(x: cx + hw, y: 0)))
            ctx.fill(Path(CGRect(x: cx - hw, y: y(u) + H * 0.011, width: hw * 2, height: line)), with: .color(.black.opacity(0.45 * a)))
        }
        // Windows, softly lit
        let windows: [(Double, Double, Bool)] = [(0.30, 0.0, false), (0.43, -0.30, true), (0.57, 0.28, false), (0.71, -0.05, true), (0.85, 0.32, false)]
        for (i, (u, s, warm)) in windows.enumerated() {
            let ww = H * 0.016, wh = H * 0.042
            let x = cx + s * shaftHalf(u)
            let flick = 0.75 + 0.25 * sin(t * 1.3 + Double(i) * 1.7)
            let c = warm ? Color.introWarm : Color.wtAccent
            let on = smooth((t - 0.5 - Double(i) * 0.12) / 0.4) * flick * a
            let r = CGRect(x: x - ww / 2, y: y(u), width: ww, height: wh)
            ctx.fill(Path(roundedRect: r.insetBy(dx: -ww * 1.6, dy: -ww * 1.2), cornerRadius: ww),
                     with: .radialGradient(Gradient(colors: [c.opacity(0.22 * on), .clear]), center: CGPoint(x: r.midX, y: r.midY), startRadius: 0, endRadius: ww * 2.6))
            ctx.fill(Path(roundedRect: r, cornerRadius: ww * 0.3), with: .color(Color.introSteelDeep.opacity(a)))
            ctx.fill(Path(roundedRect: r.insetBy(dx: line * 0.6, dy: line * 0.6), cornerRadius: ww * 0.25), with: .color(c.opacity(0.75 * on)))
        }
        // Rim light on the outline
        var c = ctx
        c.blendMode = .plusLighter
        c.stroke(shaft, with: .linearGradient(Gradient(colors: [Color.wtAccent.opacity(0.5 * rim * a), Color.wtAccent.opacity(0.08 * a), .clear]),
                                               startPoint: CGPoint(x: cx, y: y(shaftTop)), endPoint: CGPoint(x: cx, y: y(1))), lineWidth: line)

        // Corbel under the gallery, with brackets
        let corbel = trapezoid(0.228, shaftTop + 0.002, 0.205, shaftW0)
        ctx.fill(corbel, with: steel(0.205, lit: rim, alpha: a))
        for s in stride(from: -0.8, through: 0.8, by: 0.4) {
            var p = Path()
            p.move(to: CGPoint(x: cx + s * 0.1025 * H, y: y(0.228)))
            p.addLine(to: CGPoint(x: cx + s * 0.065 * H, y: y(shaftTop)))
            ctx.stroke(p, with: .color(.black.opacity(0.5 * a)), lineWidth: line)
        }

        // Gallery deck
        let deck = CGRect(x: cx - 0.115 * H, y: y(0.215), width: 0.23 * H, height: 0.014 * H)
        ctx.fill(Path(roundedRect: deck, cornerRadius: line), with: steel(0.23, lit: rim, alpha: a))
        ctx.fill(Path(CGRect(x: deck.minX, y: deck.minY, width: deck.width, height: line)), with: .color(Color.wtAccent.opacity(0.55 * rim * a)))

        // Lantern room: glass lit from inside
        let glass = CGRect(x: cx - 0.055 * H, y: y(0.142), width: 0.11 * H, height: 0.073 * H)
        ctx.fill(Path(glass), with: .linearGradient(Gradient(colors: [Color.introSteelDeep.opacity(a), Color(red: 0.06, green: 0.12, blue: 0.16).opacity(a)]),
                                                    startPoint: CGPoint(x: 0, y: glass.minY), endPoint: CGPoint(x: 0, y: glass.maxY)))
        var g = ctx
        g.blendMode = .plusLighter
        g.clip(to: Path(glass))
        g.fill(Path(glass), with: .radialGradient(Gradient(colors: [Color.white.opacity(0.95 * ignite * a), Color.introBeam.opacity(0.6 * ignite * a), Color.wtAccent.opacity(0.25 * ignite * a)]),
                                                  center: lamp, startRadius: 0, endRadius: glass.width * 0.75))
        // The lamp's two reflectors turn with the beams
        for k in [0.0, Double.pi] {
            let x = -cos(theta + k) * glass.width * 0.28
            let depth = sin(theta + k)
            let rw = glass.width * (0.10 + 0.12 * abs(cos(theta + k)))
            g.fill(Path(ellipseIn: CGRect(x: lamp.x + x - rw / 2, y: lamp.y - glass.height * 0.22, width: rw, height: glass.height * 0.44)),
                   with: .color(Color.white.opacity((0.35 + 0.5 * max(0, depth)) * ignite * a)))
        }
        // Mullions
        for s in [-0.5, -0.17, 0.17, 0.5] {
            let x = glass.midX + s * glass.width
            ctx.fill(Path(CGRect(x: x - line * 0.7, y: glass.minY, width: line * 1.4, height: glass.height)), with: .color(Color.introSteelDeep.opacity(a)))
        }

        // Railing around the gallery
        let railTop = y(0.188), railMid = y(0.202), railBase = y(0.215)
        for i in 0...12 {
            let x = deck.minX + Double(i) / 12 * deck.width
            ctx.fill(Path(CGRect(x: x - line * 0.5, y: railTop, width: line, height: railBase - railTop)), with: .color(Color.introSteelLit.opacity(0.9 * a)))
        }
        for ry in [railTop, railMid] {
            ctx.fill(Path(CGRect(x: deck.minX, y: ry, width: deck.width, height: line * 1.1)), with: .color(Color.introSteelLit.opacity(a)))
        }
        ctx.fill(Path(CGRect(x: deck.minX, y: railTop, width: deck.width, height: line * 0.6)), with: .color(Color.wtAccent.opacity(0.45 * rim * a)))

        // Roof: eave and dome
        let eave = CGRect(x: cx - 0.082 * H, y: y(0.132), width: 0.164 * H, height: 0.012 * H)
        ctx.fill(Path(roundedRect: eave, cornerRadius: line), with: steel(0.164, lit: rim, alpha: a))
        var dome = Path()
        dome.move(to: CGPoint(x: cx - 0.072 * H, y: y(0.133)))
        dome.addCurve(to: CGPoint(x: cx, y: y(0.082)), control1: CGPoint(x: cx - 0.068 * H, y: y(0.10)), control2: CGPoint(x: cx - 0.03 * H, y: y(0.082)))
        dome.addCurve(to: CGPoint(x: cx + 0.072 * H, y: y(0.133)), control1: CGPoint(x: cx + 0.03 * H, y: y(0.082)), control2: CGPoint(x: cx + 0.068 * H, y: y(0.10)))
        dome.closeSubpath()
        ctx.fill(dome, with: steel(0.144, lit: rim, alpha: a))
        ctx.fill(dome, with: .radialGradient(Gradient(colors: [Color.wtAccent.opacity(0.30 * ignite * a), .clear]),
                                             center: CGPoint(x: cx, y: y(0.135)), startRadius: 0, endRadius: 0.07 * H))
        // Finial and antenna
        ctx.fill(Path(ellipseIn: CGRect(x: cx - 0.008 * H, y: y(0.074), width: 0.016 * H, height: 0.012 * H)), with: .color(Color.introSteelLit.opacity(a)))
        ctx.fill(Path(CGRect(x: cx - line * 0.6, y: y(0.008), width: line * 1.2, height: y(0.078) - y(0.008))), with: .color(Color.introSteelLit.opacity(a)))
        for u in [0.03, 0.05] {
            ctx.fill(Path(CGRect(x: cx - 0.007 * H, y: y(u), width: 0.014 * H, height: line)), with: .color(Color.introSteelLit.opacity(0.8 * a)))
        }
        // Aviation light: slow red blink
        let blink = pow(max(0, sin(t * 2.4)), 6) * smooth((t - 0.6) / 0.4) * a
        let tip = CGPoint(x: cx, y: y(0.006))
        var b = ctx
        b.blendMode = .plusLighter
        b.fill(Path(ellipseIn: CGRect(x: tip.x - H * 0.03, y: tip.y - H * 0.03, width: H * 0.06, height: H * 0.06)),
               with: .radialGradient(Gradient(colors: [Color.red.opacity(0.55 * blink), Color.red.opacity(0.12 * blink), .clear]),
                                     center: tip, startRadius: 0, endRadius: H * 0.03))
        ctx.fill(Path(ellipseIn: CGRect(x: tip.x - H * 0.0045, y: tip.y - H * 0.0045, width: H * 0.009, height: H * 0.009)),
                 with: .color(Color(red: 0.35 + 0.65 * blink, green: 0.08, blue: 0.08).opacity(a)))
    }
}

// MARK: - Still frames for checking the look (`Lighthouse --intro-frames <folder>`)

extension LaunchIntro {
    static func renderFrames(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: 1728, height: 1117)
        let win = CGRect(x: (size.width - 1360) / 2, y: 80, width: 1360, height: 880)
        var reveal = T.minSpinUntil
        while !(T.frontAngle(reveal) < T.revealAngle && T.frontAngle(reveal + 0.005) >= T.revealAngle) { reveal += 0.005 }
        print("reveal at", reveal, "sweep", T.sweep)
        let times = [1.2, 2.2] + stride(from: 0.0, through: T.sweep + 0.9, by: 0.35).map { reveal + $0 }
        for t in times {
            let scene = IntroScene(t: t, revealAt: reveal, window: win)
            let view = ZStack {
                // A stand-in for the desktop and the window under the overlay
                LinearGradient(colors: [.purple.opacity(0.6), .orange.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.16)).frame(width: win.width, height: win.height)
                    .overlay(Text("Lighthouse").font(.system(size: 60, weight: .bold)).foregroundStyle(.white))
                    .position(x: win.midX, y: win.midY)
                    .opacity(t >= reveal ? 1 : 0)
                Canvas { ctx, s in scene.draw(in: &ctx, size: s) }
            }.frame(width: size.width, height: size.height)
            let r = ImageRenderer(content: view)
            r.scale = 1
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: dir.appendingPathComponent(String(format: "t%04.1f.png", t)))
        }
    }
}

// MARK: - Video frames for the README (`Lighthouse --intro-video <folder> <window.png> [fps]`)

extension LaunchIntro {
    /// Renders the whole opening at `fps` over a stand-in desktop with a real screenshot as the window, as numbered PNGs
    /// (`f0000.png` …) for ffmpeg. Starts nothing; only for making the README's animation.
    static func renderVideo(to dir: URL, window shot: URL, fps: Double) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let image = NSImage(contentsOf: shot) else { print("no image at", shot.path); return }
        let size = CGSize(width: 1600, height: 1000)
        let w = 1320.0, h = w * image.size.height / max(image.size.width, 1)
        let win = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2 + 10, width: w, height: h)
        var reveal = T.minSpinUntil
        while !(T.frontAngle(reveal) < T.revealAngle && T.frontAngle(reveal + 0.005) >= T.revealAngle) { reveal += 0.005 }
        let end = reveal + T.sweep + T.fadeOut + 0.9
        let count = Int(end * fps)
        print("reveal at", reveal, "frames", count)
        for i in 0..<count {
            let t = Double(i) / fps
            let scene = IntroScene(t: t, revealAt: reveal, window: win)
            let view = ZStack {
                LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.20, green: 0.10, blue: 0.24),
                                        Color(red: 0.05, green: 0.16, blue: 0.20)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(nsImage: image).resizable().frame(width: win.width, height: win.height)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 14)
                    .position(x: win.midX, y: win.midY)
                    .opacity(t >= reveal ? 1 : 0)
                Canvas { ctx, s in scene.draw(in: &ctx, size: s) }
            }.frame(width: size.width, height: size.height)
            let r = ImageRenderer(content: view)
            r.scale = 1
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: dir.appendingPathComponent(String(format: "f%04d.png", i)))
        }
    }
}
