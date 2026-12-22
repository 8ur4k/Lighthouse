import AppKit
import LighthouseKit

/// `Lighthouse --wheel-selftest`: the event arithmetic and app matching on made-up events; with the Accessibility
/// permission also the real way: slow and fast notches posted to a small window of its own, through the tap.
@MainActor
enum WheelSelfTest {
    private final class Receiver: NSView {
        var got: [Double] = []
        override func scrollWheel(with e: NSEvent) { got.append(e.scrollingDeltaY) }
    }

    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            print(pass ? "OK  " : "FAIL", name, detail)
            if !pass { ok = false }
        }
        func notch(_ lines: Double, sideways: Bool = false) -> CGEvent {
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!
            e.setIntegerValueField(sideways ? .scrollWheelEventDeltaAxis2 : .scrollWheelEventDeltaAxis1, value: Int64(lines))
            e.setDoubleValueField(sideways ? .scrollWheelEventFixedPtDeltaAxis2 : .scrollWheelEventFixedPtDeltaAxis1, value: lines)
            e.setIntegerValueField(sideways ? .scrollWheelEventPointDeltaAxis2 : .scrollWheelEventPointDeltaAxis1, value: Int64((lines * 10).rounded()))
            return e
        }
        for (v, step, want) in [(0.1, 1, 1.0), (-0.1, 1, -1), (7.4, 1, 1), (-12, 3, -3), (0.1, 3, 3)] {
            let e = notch(v)
            WheelTap.correct(e, step: step)
            let ns = NSEvent(cgEvent: e)
            check("\(v) line(s), step \(step)", ns?.scrollingDeltaY == CGFloat(want) && ns?.scrollingDeltaX == 0 && ns?.hasPreciseScrollingDeltas == false
                  && e.getIntegerValueField(.scrollWheelEventDeltaAxis1) == Int64(want) && e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == Int64(want * 10),
                  "→ \(ns?.scrollingDeltaY ?? 0)")
        }
        let side = notch(0.1, sideways: true)
        WheelTap.correct(side, step: 1)
        check("sideways", side.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) == 1 && side.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 0)
        let pad = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
        check("trackpad events are left alone", !WheelTap.isWheel(pad) && WheelTap.isWheel(notch(1)))

        func proc(_ path: String, group: String, bundle: String?) -> ProcIdentity {
            ProcIdentity(pid: 1, path: path, execName: "x", displayName: "x", appBundlePath: nil, appName: nil, bundleID: bundle, groupKey: group,
                         groupName: "x", groupPath: nil, isAppleSystem: false, role: nil, args: [])
        }
        let launcher = WheelApp(key: "/Applications/Minecraft.app", name: "Minecraft", bundleID: "com.mojang.minecraftlauncher")
        let java = "/Users/me/Library/Application Support/minecraft/runtime/java-runtime/bin/java"
        let game = proc(java, group: java, bundle: nil), other = proc("/Applications/Other.app/Contents/MacOS/Other", group: "/Applications/Other.app", bundle: "com.example.other")
        var c = WheelConfig()
        check("everywhere", c.applies(to: game) && c.applies(to: other))
        c.only = [launcher]; c.scope = .only
        check("only: the game of a chosen launcher", c.applies(to: game) && !c.applies(to: other))
        c.except = [launcher]; c.scope = .except
        check("except", !c.applies(to: game) && c.applies(to: other))
        check("settings survive saving", (try? JSONDecoder().decode(WheelConfig.self, from: JSONEncoder().encode(c))) == c)
        check("unknown settings file", (try? JSONDecoder().decode(WheelConfig.self, from: Data(#"{"scope":"x","step":99}"#.utf8)))?.step == 10)

        guard AXIsProcessTrusted() else { print("skipped: the live part needs the Accessibility permission"); return ok }
        live(notch, check)
        return ok
    }

    private static func live(_ notch: (Double, Bool) -> CGEvent, _ check: (String, Bool, String) -> Void) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let view = Receiver(frame: NSRect(x: 0, y: 0, width: 160, height: 100))
        let screen = NSScreen.screens[0].frame
        let w = NSWindow(contentRect: NSRect(x: screen.midX - 80, y: screen.midY - 50, width: 160, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = view
        w.level = .screenSaver
        w.orderFrontRegardless()
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end {
                if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
            }
        }
        pump(0.5)
        let mine = IdentityCache.shared.identity(pid: getpid())
        let me = WheelApp(key: mine.groupKey, name: "self", bundleID: nil)
        let tap = WheelTap()
        func send(_ c: WheelConfig?) -> [Double] {
            view.got = []
            if let c { tap.update(c) }
            for v in [0.1, 0.1, 6, -0.1] {
                let e = notch(v, false)
                e.location = CGPoint(x: screen.midX, y: screen.midY)
                e.post(tap: .cgSessionEventTap)
                pump(0.05)
            }
            pump(0.3)
            return view.got.map { ($0 * 100).rounded() / 100 }
        }
        let raw = send(nil)
        check("live: without the module", raw == [0.1, 0.1, 6, -0.1], "\(raw)")
        check("live: tap starts", tap.start(), "")
        var c = WheelConfig()
        c.scope = .only; c.only = [me]
        let on = send(c)
        check("live: chosen app gets whole notches", on == [1, 1, 1, -1], "\(on)")
        c.only = []
        let off = send(c)
        check("live: other apps are left alone", off == raw, "\(off)")
        c.scope = .except; c.except = [me]
        let ex = send(c)
        check("live: excluded app is left alone", ex == raw, "\(ex)")
        tap.stop()
        let stopped = send(nil)
        check("live: normal again after stopping", stopped == raw && !tap.isRunning, "\(stopped)")
        w.orderOut(nil)
    }
}
