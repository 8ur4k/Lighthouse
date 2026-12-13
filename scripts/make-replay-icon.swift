// Renders the Replay Buffer icon from the Watchtower icon: the same lighthouse in warm red tones with a replay badge,
// so Cmd+Tab and the Dock tell the editor apart from Watchtower.
// Usage: swift scripts/make-replay-icon.swift Resources/AppIcon-1024.png <output-dir>
// Produces <output-dir>/ReplayIcon.iconset/*.png, then: iconutil -c icns <output-dir>/ReplayIcon.iconset
import AppKit
import CoreImage
import Foundation

let args = CommandLine.arguments
guard args.count > 2, let base = NSImage(contentsOfFile: args[1]),
      let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("kullanım: swift scripts/make-replay-icon.swift <AppIcon-1024.png> <klasör>")
    exit(1)
}
let outDir = args[2]
let S = 1024

func render(size: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Navy/teal → plum/violet (hue rotation).
    let ci = CIImage(cgImage: baseCG)
        .applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: 1.25])
        .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
    let cictx = CIContext()
    if let tinted = cictx.createCGImage(ci, from: ci.extent) {
        ctx.draw(tinted, in: CGRect(x: 0, y: 0, width: S, height: S))
    }
    // Badge: a round red disc with a white replay arrow, bottom right, overlapping the edge of the squircle.
    let d: CGFloat = 400
    let r = CGRect(x: 1024 - 100 - d + 40, y: 100 - 40, width: d, height: d)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.55))
    ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.26, blue: 0.30, alpha: 1))
    ctx.fillEllipse(in: r)
    ctx.restoreGState()
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(srgbRed: 1, green: 0.45, blue: 0.42, alpha: 1),
                                                 CGColor(srgbRed: 0.86, green: 0.12, blue: 0.22, alpha: 1)] as CFArray,
                       locations: [0, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: r)
    ctx.clip()
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
    ctx.restoreGState()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
    ctx.setLineWidth(14)
    ctx.strokeEllipse(in: r.insetBy(dx: 7, dy: 7))
    // The symbol, drawn through AppKit.
    let cfg = NSImage.SymbolConfiguration(pointSize: 210, weight: .bold)
    if let sym = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: sym.size, flipped: false) { rect in
            sym.draw(in: rect)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let sz = tinted.size
        tinted.draw(in: CGRect(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2, width: sz.width, height: sz.height))
        NSGraphicsContext.restoreGraphicsState()
    }
    // A small record dot inside the arrow.
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: r.midX - 34, y: r.midY - 34, width: 68, height: 68))
    let full = ctx.makeImage()!
    if size == S { return full }
    let small = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    small.interpolationQuality = .high
    small.draw(full, in: CGRect(x: 0, y: 0, width: size, height: size))
    return small.makeImage()!
}

func writePNG(_ img: CGImage, to path: String) {
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let iconset = (outDir as NSString).appendingPathComponent("ReplayIcon.iconset")
try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
    writePNG(render(size: pt * scale), to: (iconset as NSString).appendingPathComponent(name))
}
writePNG(render(size: 1024), to: (outDir as NSString).appendingPathComponent("ReplayIcon-1024.png"))
print("✓ \(iconset)")
