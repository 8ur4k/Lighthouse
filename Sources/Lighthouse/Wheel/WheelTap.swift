import AppKit
import LighthouseKit

/// An app chosen on the Mouse Wheel screen. `key` is the app bundle's path (or the program's own path when it has no
/// bundle, e.g. a game running in a bare `java`).
struct WheelApp: Codable, Hashable, Identifiable, Sendable {
    var key: String
    var name: String
    var bundleID: String?
    var id: String { key }
}

struct WheelConfig: Codable, Equatable, Sendable {
    enum Scope: String, Codable, CaseIterable, Sendable { case everywhere, except, only }
    var enabled = true
    var scope: Scope = .everywhere
    /// Apps left alone (`scope == .except`) and apps corrected (`scope == .only`): two lists, so trying one does not lose the other.
    var except: [WheelApp] = []
    var only: [WheelApp] = []
    /// Lines one notch of the wheel moves.
    var step = 1

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        scope = (try? c.decode(Scope.self, forKey: .scope)) ?? .everywhere
        except = (try? c.decode([WheelApp].self, forKey: .except)) ?? []
        only = (try? c.decode([WheelApp].self, forKey: .only)) ?? []
        step = min(max((try? c.decode(Int.self, forKey: .step)) ?? 1, 1), 10)
    }

    /// Whether the wheel is corrected in an app.
    func applies(to id: ProcIdentity) -> Bool {
        switch scope {
        case .everywhere: return true
        case .except: return !except.contains { WheelTap.matches($0, id) }
        case .only: return only.contains { WheelTap.matches($0, id) }
        }
    }
}

/// What happened to one wheel event, for the "Try it" card.
struct WheelNotch: Sendable {
    /// Lines macOS had made of it (0.1 for one slow notch).
    var received: Double
    /// Lines the app got.
    var sent: Double
    var corrected: Bool
}

/// macOS accelerates a mouse wheel: one slow notch arrives as 0.1 line, a fast one as several. A program that acts on
/// whole lines (Minecraft's hotbar) then ignores slow notches and jumps over items on fast ones. This event tap makes
/// every wheel event exactly `step` lines, keeping only its direction.
///
/// Only scroll events reach the tap (its mask holds nothing else: no keys, clicks or movement). Continuous events
/// (trackpad, Magic Mouse) pass unchanged. It sits at the annotated session tap, where the window server has already
/// written the receiving process into the event, so the per-app choice follows the window under the pointer.
final class WheelTap: @unchecked Sendable {
    private let lock = NSLock()
    private var config = WheelConfig()
    /// Per process: corrected or not. Emptied when the settings change and when apps start or quit (pids are reused).
    private var decisions: [Int32: Bool] = [:]
    private var observer: (@Sendable (WheelNotch) -> Void)?
    private var port: CFMachPort?
    private var loop: CFRunLoop?

    var isRunning: Bool { lock.withLock { port != nil } }

    func update(_ c: WheelConfig) { lock.withLock { config = c; decisions = [:] } }
    func forgetProcesses() { lock.withLock { decisions = [:] } }
    /// Called on the tap's thread for every wheel event while set.
    func observe(_ f: (@Sendable (WheelNotch) -> Void)?) { lock.withLock { observer = f } }

    /// False when macOS refuses the tap (no Accessibility permission).
    func start() -> Bool {
        if isRunning { return true }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let p = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
                                        callback: { _, type, event, ctx in
                                            if let ctx { Unmanaged<WheelTap>.fromOpaque(ctx).takeUnretainedValue().handle(type, event) }
                                            return Unmanaged.passUnretained(event)
                                        }, userInfo: me) else { return false }
        let ready = DispatchSemaphore(value: 0)
        // The thread keeps the tap object alive as long as its callback can run.
        let t = Thread { [self] in
            let source = CFMachPortCreateRunLoopSource(nil, p, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            lock.withLock { port = p; loop = CFRunLoopGetCurrent() }
            ready.signal()
            while CFMachPortIsValid(p) { _ = CFRunLoopRunInMode(.defaultMode, 3600, false) }
        }
        t.name = "wt.wheel"
        t.qualityOfService = .userInteractive   // the wheel waits for the answer
        t.start()
        ready.wait()
        return true
    }

    func stop() {
        let (p, l) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { port = nil; loop = nil; decisions = [:] }
            return (port, loop)
        }
        guard let p else { return }
        CGEvent.tapEnable(tap: p, enable: false)
        CFMachPortInvalidate(p)
        if let l { CFRunLoopStop(l) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Never switched back on without the permission: `WheelModel.check` then takes the tap down.
            if AXIsProcessTrusted(), let p = lock.withLock({ port }) { CGEvent.tapEnable(tap: p, enable: true) }
            return
        }
        guard type == .scrollWheel else { return }
        SelfMeter.measure(SelfFeature.wheel.rawValue) { transform(event) }
    }

    private func transform(_ event: CGEvent) {
        guard Self.isWheel(event) else { return }
        let (c, seen) = lock.withLock { (config, observer) }
        let before = Self.lines(event)
        let on = c.scope == .everywhere || applies(c, pid: Int32(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID)))
        if on { Self.correct(event, step: c.step) }
        seen?(WheelNotch(received: before, sent: Self.lines(event), corrected: on))
    }

    private func applies(_ c: WheelConfig, pid: Int32) -> Bool {
        // No receiver known: the app in front.
        let pid = pid > 0 ? pid : (NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
        if let d = lock.withLock({ decisions[pid] }) { return d }
        let d = c.applies(to: IdentityCache.shared.identity(pid: pid))
        lock.withLock { if config == c { decisions[pid] = d } }
        return d
    }

    // MARK: Events

    /// A notched wheel; trackpads and the Magic Mouse send continuous events with phases.
    static func isWheel(_ e: CGEvent) -> Bool {
        e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
            && e.getIntegerValueField(.scrollWheelEventScrollPhase) == 0
            && e.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
    }

    private static let axes: [(line: CGEventField, fixed: CGEventField, point: CGEventField)] = [
        (.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1),
        (.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2),
    ]

    /// The larger movement of both axes, in lines.
    static func lines(_ e: CGEvent) -> Double {
        axes.map { e.getDoubleValueField($0.fixed) }.max { abs($0) < abs($1) } ?? 0
    }

    /// Every axis that moved gets exactly `step` lines in its direction (Shift + wheel scrolls sideways on axis 2).
    static func correct(_ e: CGEvent, step: Int) {
        for a in axes {
            // The slowest notch can be 0 in the whole-line field and still have a fraction or a pixel.
            let v = [e.getDoubleValueField(a.fixed), Double(e.getIntegerValueField(a.line)), Double(e.getIntegerValueField(a.point))].first { $0 != 0 }
            guard let v else { continue }
            let n = Int64(v > 0 ? step : -step)
            // The line field first: setting it rewrites the other two (measured 2026-12-23).
            e.setIntegerValueField(a.line, value: n)
            e.setDoubleValueField(a.fixed, value: Double(n))
            e.setIntegerValueField(a.point, value: n * 10)   // 10 points a line, as macOS makes them
        }
    }

    // MARK: Apps

    static func matches(_ a: WheelApp, _ id: ProcIdentity) -> Bool {
        if a.key == id.groupKey || a.key == id.appBundlePath || a.key == id.path { return true }
        guard let b = a.bundleID else { return false }
        if b == id.bundleID { return true }
        // Minecraft: the game is a bare `java` from the launcher's folder, and the launcher may have quit already.
        return b == "com.mojang.minecraftlauncher" && id.path?.contains("/Application Support/minecraft/") == true
    }
}
