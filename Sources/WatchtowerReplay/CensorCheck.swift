import AppKit
import ScreenCaptureKit
import CoreMedia
import QuartzCore

/// `WatchtowerReplay --censor-check <report file>` (needs the service's screen recording permission, so start it
/// through LaunchServices: `open -n "Watchtower Replay.app" --args --censor-check /path/report.txt`).
/// Opens a plain red window of its own, captures the display the way the service does for a censored app (left out of
/// the picture, alone in the overlay stream) and moves the window through what used to leak: appearing, the genie
/// animation to and from the Dock, hiding, fading out and in. Every picture frame is searched for red pixels.
enum CensorCheck {
    final class Probe: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "censor-check")
        var main: SCStream?
        var overlay: SCStream?
        var phase = "start"
        var lines: [String] = []
        var mainFrames = 0, overlayFrames = 0
        /// Red points per picture frame and its phase. Whatever red the screen shows anyway (a red icon in the menu bar)
        /// is in every frame: the smallest count is that baseline, a leak is anything above it.
        var reds: [(phase: String, red: Int)] = []
        var overlayCenterAlpha: [String: Int] = [:]
        var overlayOutsideAlpha = 0
        var windowRect = CGRect.zero   // in frame-relative fractions, top-left origin

        func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, let pb = sb.imageBuffer,
                  let att = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = att.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
            func px(_ x: Int, _ y: Int) -> (b: Int, g: Int, r: Int, a: Int) {
                let p = (base + y * bpr + x * 4).assumingMemoryBound(to: UInt8.self)
                return (Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
            }
            if stream === main {
                mainFrames += 1
                var red = 0
                for y in stride(from: 0, to: h, by: 2) {
                    for x in stride(from: 0, to: w, by: 2) {
                        let p = px(x, y)
                        if p.r > 200 && p.g < 70 && p.b < 70 { red += 1 }
                    }
                }
                reds.append((phase, red))
            } else if stream === overlay {
                overlayFrames += 1
                let c = px(Int(windowRect.midX * Double(w)), Int(windowRect.midY * Double(h)))
                overlayCenterAlpha[phase] = max(overlayCenterAlpha[phase] ?? 0, c.a)
                overlayOutsideAlpha = max(overlayOutsideAlpha, px(4, h - 4).a)
            }
        }
        func stream(_ stream: SCStream, didStopWithError error: Error) {
            queue.async { self.lines.append("akış durdu: \(error.localizedDescription)") }
        }
    }

    static func run(report: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let probe = Probe()
        var out: [String] = []
        func finish(_ code: Int32) -> Never {
            try? (out + probe.queue.sync { probe.lines }).joined(separator: "\n").appending("\n").write(toFile: report, atomically: true, encoding: .utf8)
            exit(code)
        }
        let screen = NSScreen.main!.frame
        let rect = NSRect(x: screen.midX - 260, y: screen.midY - 180, width: 520, height: 360)
        let win = NSWindow(contentRect: rect, styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        win.title = "Watchtower sansür denetimi"
        win.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let label = NSTextField(labelWithString: "Watchtower Replay sansür denetimi — birkaç saniye sürer")
        label.textColor = .white
        label.frame = NSRect(x: 20, y: 20, width: 480, height: 20)
        win.contentView?.addSubview(label)
        Task { @MainActor in
            let permitted = CGPreflightScreenCaptureAccess()
            if !permitted { out.append("ekran kaydı izni yok: yalnızca pencere adımları denenecek") }
            win.makeKeyAndOrderFront(nil)
            app.activate()
            try? await Task.sleep(nanoseconds: 600_000_000)
            do {
                func step(_ name: String, _ wait: Double, _ act: @escaping @MainActor () -> Void) async {
                    probe.queue.sync { probe.phase = name }
                    // AppKit window changes (miniaturize above all) must run from the run loop, not inside a task job:
                    // called here directly, -miniaturize: hit a trap in NSWMWindowCoordinator.
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated { act() }
                            c.resume()
                        }
                    }
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                }
                func steps() async {
                    await step("görünür", 1.0) {}
                    await step("Dock'a küçültme", 1.5) { win.miniaturize(nil) }
                    await step("Dock'tan geri açma", 1.5) { win.deminiaturize(nil); app.activate() }
                    await step("gizleme", 1.0) { app.hide(nil) }
                    await step("gizlemeden çıkma", 1.2) { app.unhide(nil); app.activate() }
                    await step("kapanma (solma)", 1.0) { win.orderOut(nil) }
                    await step("yeniden açılma", 1.2) { win.makeKeyAndOrderFront(nil); app.activate() }
                    await step("kaydırma", 1.2) {
                        var f = win.frame
                        for _ in 0..<10 { f.origin.x += 12; win.setFrame(f, display: true) }
                    }
                }
                guard permitted else {
                    await steps()
                    out.append("pencere adımları çökmeden bitti")
                    finish(2)
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
                      let me = content.applications.first(where: { $0.processID == getpid() }) else {
                    out.append("ekran ya da bu uygulama bulunamadı"); finish(3)
                }
                let wf = win.frame
                let db = CGDisplayBounds(display.displayID)
                probe.windowRect = CGRect(x: (wf.minX - db.minX) / db.width, y: (screen.maxY - wf.maxY - db.minY) / db.height,
                                          width: wf.width / db.width, height: wf.height / db.height)
                func config(_ w: Int) -> SCStreamConfiguration {
                    let c = SCStreamConfiguration()
                    c.width = w
                    c.height = Int(Double(w) * db.height / db.width) / 2 * 2
                    c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                    c.pixelFormat = kCVPixelFormatType_32BGRA
                    c.colorSpaceName = CGColorSpace.sRGB
                    c.showsCursor = false
                    c.queueDepth = 6
                    return c
                }
                let mainCfg = config(960)
                let ovCfg = config(640)
                ovCfg.backgroundColor = CGColor.clear
                let m = SCStream(filter: SCContentFilter(display: display, excludingApplications: [me], exceptingWindows: []), configuration: mainCfg, delegate: probe)
                let o = SCStream(filter: SCContentFilter(display: display, including: [me], exceptingWindows: []), configuration: ovCfg, delegate: probe)
                try m.addStreamOutput(probe, type: .screen, sampleHandlerQueue: probe.queue)
                try o.addStreamOutput(probe, type: .screen, sampleHandlerQueue: probe.queue)
                probe.main = m
                probe.overlay = o
                try await o.startCapture()
                try await m.startCapture()
                await steps()
                try? await m.stopCapture()
                try? await o.stopCapture()
                let r = probe.queue.sync { (probe.mainFrames, probe.overlayFrames, probe.reds, probe.overlayCenterAlpha, probe.overlayOutsideAlpha) }
                let baseline = r.2.map(\.red).min() ?? 0
                // The window alone is ~11 700 sampled points at full size; 40 above the baseline is a clear leak.
                let leaks = r.2.filter { $0.red > baseline + 40 }
                var perPhase: [String: Int] = [:]
                for l in leaks { perPhase[l.phase, default: 0] += 1 }
                out.append("ana görüntü: \(r.0) kare, ekranda zaten olan kırmızı: \(baseline) nokta, en çok: \(r.2.map(\.red).max() ?? 0), sızıntılı kare: \(leaks.count)")
                for (k, v) in perPhase.sorted(by: { $0.key < $1.key }) { out.append("SIZINTI [\(k)]: \(v) kare") }
                out.append("bindirme: \(r.1) kare, pencere dışındaki alfa: \(r.4)")
                for (k, v) in r.3.sorted(by: { $0.key < $1.key }) { out.append("bindirme pencere ortası alfa [\(k)]: \(v)") }
                let passed = leaks.isEmpty && r.0 > 0
                out.append(passed ? "SONUÇ: GEÇTİ" : "SONUÇ: KALDI")
                finish(passed ? 0 : 1)
            } catch {
                out.append("hata: \(error)")
                finish(4)
            }
        }
        app.run()
        exit(0)
    }
}
