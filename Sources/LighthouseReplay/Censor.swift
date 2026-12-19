import Foundation
import CoreImage
import CoreGraphics
import CoreVideo
import Metal
import QuartzCore
import LighthouseReplayKit

/// Blurs, pixelates or blacks out the censored apps in each frame.
///
/// The censored apps are left out of the main picture by ScreenCaptureKit itself, like hidden apps: their windows never
/// reach the recording, so nothing leaks while a window appears, fades, comes back from the Dock (the genie animation is
/// not in the window list at all) or while the Cmd+Tab switcher is up. A second, small stream (`overlay`) captures only
/// those apps on a clear background; its picture, blurred or pixelated, is laid over the frame where its alpha says a
/// censored window is. Windows in front of a censored one (from the window list, ≤ 10 reads a second) are cut out of
/// that overlay so they stay readable.
///
/// An app that was just started is not known to ScreenCaptureKit for about a second (the filter is updated after
/// that): until then its windows are found by their process's bundle folder in the window list (read for every frame
/// then) and covered from the frame itself. Hidden apps the same way.
final class Censor: @unchecked Sendable {
    /// Censored apps the main picture already leaves out (set once the stream filter is in effect).
    var censoredPIDs: Set<pid_t> = []
    /// Apps not in the main picture at all (hidden apps, this service): never covered, never cover anything.
    var invisiblePIDs: Set<pid_t> = []
    /// Bundle folders ("/Applications/WhatsApp.app/") of the censored and the hidden apps: a window of such a process
    /// that ScreenCaptureKit does not leave out yet is covered from the frame.
    var censoredPaths: [String] = [] { didSet { pathCache.removeAll() } }
    var hiddenPaths: [String] = [] { didSet { pathCache.removeAll() } }
    private var pathCache: [pid_t: String] = [:]
    /// Until then the window list is read for every frame (an app was just started: its first window must not slip through).
    private var fastUntil = 0.0
    var style: ReplayCensorStyle = .blur
    /// The captured display in global points (CGWindow coordinates: top-left origin of the main display).
    var displayBounds: CGRect = .zero

    private let context: CIContext
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private var poolFormat: OSType = 0
    private var masks = Masks()
    private var maskTime = 0.0
    private var lastRects: [CGWindowID: CGRect] = [:]
    private static let refresh = 0.1

    /// The overlay stream's latest picture (BGRA, small) and the box (CI pixels) where its alpha is not zero.
    private var overlay: CVPixelBuffer?
    private var overlayBox: CGRect?

    struct Masks {
        /// White where a censored window that is still in the main picture shows (not left out yet), with its pixel box.
        var pending: (image: CIImage, rect: CGRect)?
        /// Black where a window sits in front of a censored one (the overlay is not drawn there), white elsewhere.
        var keep: CIImage?
        /// The last read saw a censored window on screen / one that is not left out yet.
        var censoredOnScreen = false
        var pendingOnScreen = false
    }

    init() {
        let opts: [CIContextOption: Any] = [.cacheIntermediates: false, .priorityRequestLow: true, .name: "replay-censor",
                                            .workingFormat: NSNumber(value: CIFormat.RGBA8.rawValue)]
        if let dev = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: dev, options: opts)
        } else {
            context = CIContext(options: opts)
        }
    }

    var isActive: Bool { !censoredPIDs.isEmpty || !censoredPaths.isEmpty || !hiddenPaths.isEmpty || overlayBox != nil }

    /// An app was started: read the window list for every frame for a few seconds.
    func appLaunched() {
        fastUntil = CACurrentMediaTime() + 4
        pathCache.removeAll()
    }

    /// A new picture of the overlay stream (nil: none, e.g. the stream stopped).
    func setOverlay(_ pb: CVPixelBuffer?) {
        overlay = pb
        overlayBox = pb.flatMap(Self.alphaBox)
    }

    var hasOverlayContent: Bool { overlayBox != nil }

    private func path(of pid: pid_t) -> String {
        if let p = pathCache[pid] { return p }
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        let p = n > 0 ? String(cString: buf) : ""
        if pathCache.count > 4000 { pathCache.removeAll() }
        pathCache[pid] = p
        return p
    }

    private func matches(_ pid: pid_t, _ folders: [String]) -> Bool {
        guard !folders.isEmpty else { return false }
        let p = path(of: pid)
        return !p.isEmpty && folders.contains(where: { p.hasPrefix($0) })
    }

    /// The frame with the censored windows covered, or nil when none of them is visible (use the frame as it is).
    func apply(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        guard isActive, displayBounds.width > 0 else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let now = CACurrentMediaTime()
        // Something may slip through: every frame. A censored window on screen: 10 a second (only the cut-outs of the
        // windows in front of it depend on it). Otherwise a slow look (an app start turns on the per-frame look).
        let every = now < fastUntil || masks.pendingOnScreen ? 0
            : (masks.censoredOnScreen || overlayBox != nil) ? Self.refresh : 0.5
        if now - maskTime >= every {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            masks = buildMasks(list, width: w, height: h)
            maskTime = now
        }
        return render(pb, width: w, height: h)
    }

    /// For the self-test: the masks from a made-up window list.
    func applyForTest(_ pb: CVPixelBuffer, windows list: [[String: Any]]) -> CVPixelBuffer? {
        guard displayBounds.width > 0 else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        masks = buildMasks(list, width: w, height: h)
        maskTime = CACurrentMediaTime()
        return render(pb, width: w, height: h)
    }

    private func render(_ pb: CVPixelBuffer, width w: Int, height h: Int) -> CVPixelBuffer? {
        let src = CIImage(cvPixelBuffer: pb)
        let extent = src.extent
        let pxPerPoint = Double(w) / displayBounds.width
        var out = src
        var region = CGRect.null

        // 1. Censored apps left out of the picture: their look comes from the overlay stream.
        if let ov = overlay, let box = overlayBox {
            let sx = Double(w) / Double(CVPixelBufferGetWidth(ov)), sy = Double(h) / Double(CVPixelBufferGetHeight(ov))
            let r = Self.evenRect(box.applying(CGAffineTransform(scaleX: sx, y: sy)).insetBy(dx: -4, dy: -4), in: extent)
            if !r.isEmpty {
                var layer = CIImage(cvPixelBuffer: ov).transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                if let keep = masks.keep {
                    let clear = CIImage(color: .clear).cropped(to: layer.extent)
                    layer = layer.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: keep])
                }
                // What the screen would show (the windows over what is behind them), then made unreadable.
                let base = layer.composited(over: out)
                let cover = coverImage(base, region: r, pxPerPoint: pxPerPoint)
                out = cover.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: layer])
                region = region.union(r)
            }
        }

        // 2. Windows still in the picture (an app just started, not yet left out): covered from the frame itself.
        if let (maskImage, rect) = masks.pending {
            let r = rect.intersection(extent)
            if !r.isEmpty {
                let cover = coverImage(out, region: r, pxPerPoint: pxPerPoint)
                out = cover.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: maskImage])
                region = region.union(r)
            }
        }

        guard !region.isNull, !region.isEmpty else { return nil }
        region = Self.evenRect(region, in: extent)
        guard let dst = makeBuffer(like: pb), copy(pb, to: dst) else { return nil }
        let dest = CIRenderDestination(pixelBuffer: dst)
        dest.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        do {
            try context.startTask(toRender: out.cropped(to: region), from: region, to: dest, at: region.origin).waitUntilCompleted()
        } catch {
            return nil
        }
        CVBufferPropagateAttachments(pb, dst)
        return dst
    }

    private func coverImage(_ img: CIImage, region: CGRect, pxPerPoint: Double) -> CIImage {
        switch style {
        case .black:
            return CIImage(color: CIColor(red: 0.06, green: 0.06, blue: 0.07)).cropped(to: region)
        case .pixelate:
            return img.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(12, 18 * pxPerPoint),
                                                                  kCIInputCenterKey: CIVector(x: 0, y: 0)]).cropped(to: region)
        case .blur:
            // Shrink a lot, blur a little, scale back up: strong and cheap even at 5K.
            let f = 1.0 / 40
            return img.cropped(to: region.insetBy(dx: -80, dy: -80))
                .transformed(by: CGAffineTransform(scaleX: f, y: f))
                .clampedToExtent()
                .applyingGaussianBlur(sigma: 1.6)
                .transformed(by: CGAffineTransform(scaleX: 1 / f, y: 1 / f))
                .cropped(to: region)
        }
    }

    /// A pixel rectangle on even coordinates (4:2:0 chroma), inside the frame.
    private static func evenRect(_ rect: CGRect, in extent: CGRect) -> CGRect {
        var r = rect.integral
        r.origin.x = floor(r.minX / 2) * 2
        r.origin.y = floor(r.minY / 2) * 2
        r.size.width = ceil(r.width / 2) * 2 + 2
        r.size.height = ceil(r.height / 2) * 2 + 2
        return r.intersection(extent)
    }

    /// Box (CI coordinates: bottom-left origin) of the pixels that are not fully transparent; nil when there are none.
    static func alphaBox(_ pb: CVPixelBuffer) -> CGRect? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        var minX = w, maxX = -1, minRow = h, maxRow = -1
        for y in 0..<h {
            let row = (base + y * bpr).assumingMemoryBound(to: UInt32.self)
            var first = -1, last = -1
            for x in 0..<w where row[x] >> 24 > 4 {
                if first < 0 { first = x }
                last = x
            }
            if first >= 0 {
                minX = min(minX, first)
                maxX = max(maxX, last)
                if y < minRow { minRow = y }
                maxRow = y
            }
        }
        guard maxRow >= 0 else { return nil }
        // Memory row 0 is the top of the picture; Core Image counts from the bottom.
        return CGRect(x: minX, y: h - 1 - maxRow, width: maxX - minX + 1, height: maxRow - minRow + 1)
    }

    /// From the window list (front to back): where windows of censored apps that are still in the picture show, and
    /// which windows in front of a censored one must stay readable.
    private func buildMasks(_ list: [[String: Any]], width: Int, height: Int) -> Masks {
        var result = Masks()
        let div = 4
        let mw = max(1, width / div), mh = max(1, height / div)
        let s = Double(mw) / displayBounds.width
        let displayArea = displayBounds.width * displayBounds.height
        func context() -> CGContext? {
            CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        func local(_ b: CGRect) -> CGRect {
            CGRect(x: (b.minX - displayBounds.minX) * s, y: Double(mh) - (b.maxY - displayBounds.minY) * s, width: b.width * s, height: b.height * s)
        }
        var pendingCtx: CGContext?
        var keepCtx: CGContext?
        var pendingWhite = CGRect.null
        var censoredSoFar = CGRect.null
        var rects: [CGWindowID: CGRect] = [:]
        // The list is front to back: paint back to front so whatever is in front wins.
        for info in list.reversed() {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bd = info[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: bd as CFDictionary), b.intersects(displayBounds) else { continue }
            if invisiblePIDs.contains(pid) { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let excluded = censoredPIDs.contains(pid)
            // Hidden apps are left out by ScreenCaptureKit, but only once it knows them: until then they are covered too.
            let pending = !excluded && (matches(pid, censoredPaths) || matches(pid, hiddenPaths))
            if excluded || pending {
                // Even a fading (nearly transparent) window: it is on its way in or out.
                guard alpha > 0.001 else { continue }
                // Moving: cover where it was, where it is and where it will likely be at the next read.
                var area = b
                let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
                if let old = lastRects[id], old != b {
                    let next = b.offsetBy(dx: b.minX - old.minX, dy: b.minY - old.minY)
                    area = area.union(old).union(next)
                }
                rects[id] = b
                // A little margin: shadows never show an edge.
                let r = local(area).insetBy(dx: -3, dy: -3)
                censoredSoFar = censoredSoFar.union(r)
                result.censoredOnScreen = true
                if pending {
                    result.pendingOnScreen = true
                    if pendingCtx == nil {
                        pendingCtx = context()
                        pendingCtx?.setFillColor(gray: 0, alpha: 1)
                        pendingCtx?.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                    }
                    pendingCtx?.setFillColor(gray: 1, alpha: 1)
                    pendingCtx?.fill(r)
                    pendingWhite = pendingWhite.union(r)
                }
                // A censored window in front of a cut-out is covered again there.
                if let k = keepCtx {
                    k.setFillColor(gray: 1, alpha: 1)
                    k.fill(local(b))
                }
                continue
            }
            // Another app's window: only an opaque one in front of a censored window keeps its own look there. Overlays
            // that span the whole display (the Cmd+Tab switcher, Mission Control, screen-wide transparent windows of
            // other apps) are not counted: they are mostly see-through.
            guard !censoredSoFar.isNull, alpha >= 0.98 else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 && b.width * b.height >= 0.9 * displayArea { continue }
            let lb = local(b)
            guard lb.intersects(censoredSoFar) else { continue }
            if let p = pendingCtx, lb.intersects(pendingWhite) {
                p.setFillColor(gray: 0, alpha: 1)
                p.fill(lb)
            }
            if keepCtx == nil {
                keepCtx = context()
                keepCtx?.setFillColor(gray: 1, alpha: 1)
                keepCtx?.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
            }
            keepCtx?.setFillColor(gray: 0, alpha: 1)
            keepCtx?.fill(lb)
        }
        lastRects = rects
        let sx = Double(width) / Double(mw), sy = Double(height) / Double(mh)
        let up = CGAffineTransform(scaleX: sx, y: sy)
        if let p = pendingCtx, !pendingWhite.isNull, let img = p.makeImage() {
            let r = Self.evenRect(pendingWhite.applying(up).insetBy(dx: -2, dy: -2), in: CGRect(x: 0, y: 0, width: width, height: height))
            if !r.isEmpty { result.pending = (CIImage(cgImage: img).transformed(by: up), r) }
        }
        if let k = keepCtx, let img = k.makeImage() {
            result.keep = CIImage(cgImage: img).transformed(by: up)
        }
        return result
    }

    /// Plain memory copy of the whole frame (a few MB: far cheaper than rendering it).
    private func copy(_ src: CVPixelBuffer, to dst: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        let planes = CVPixelBufferGetPlaneCount(src)
        func copyPlane(_ s: UnsafeMutableRawPointer?, _ sb: Int, _ d: UnsafeMutableRawPointer?, _ db: Int, rows: Int) -> Bool {
            guard let s, let d else { return false }
            if sb == db {
                memcpy(d, s, sb * rows)
            } else {
                let n = min(sb, db)
                for y in 0..<rows { memcpy(d + y * db, s + y * sb, n) }
            }
            return true
        }
        if planes == 0 {
            return copyPlane(CVPixelBufferGetBaseAddress(src), CVPixelBufferGetBytesPerRow(src), CVPixelBufferGetBaseAddress(dst),
                             CVPixelBufferGetBytesPerRow(dst), rows: CVPixelBufferGetHeight(src))
        }
        guard CVPixelBufferGetPlaneCount(dst) == planes else { return false }
        for i in 0..<planes {
            guard copyPlane(CVPixelBufferGetBaseAddressOfPlane(src, i), CVPixelBufferGetBytesPerRowOfPlane(src, i),
                            CVPixelBufferGetBaseAddressOfPlane(dst, i), CVPixelBufferGetBytesPerRowOfPlane(dst, i),
                            rows: min(CVPixelBufferGetHeightOfPlane(src, i), CVPixelBufferGetHeightOfPlane(dst, i))) else { return false }
        }
        return true
    }

    private func makeBuffer(like pb: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        if pool == nil || poolSize != (w, h) || poolFormat != fmt {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: fmt,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 6] as CFDictionary, attrs as CFDictionary, &p)
            pool = p
            poolSize = (w, h)
            poolFormat = fmt
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        return out
    }
}
