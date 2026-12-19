// Renders the Lighthouse app icon (lighthouse + radar beam) with CoreGraphics.
// Usage: swift scripts/make-icon.swift <output-dir>
// Produces <output-dir>/AppIcon.iconset/*.png and a 1024px master PNG.
import AppKit
import CoreGraphics
import Foundation

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let S: CGFloat = 1024

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func squircle(in r: CGRect, n: CGFloat = 5.0) -> CGPath {
    let p = CGMutablePath()
    let cx = r.midX, cy = r.midY, a = r.width / 2, b = r.height / 2
    let steps = 1440
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

func linear(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radial(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat], center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locs)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func render(size px: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / S, y: CGFloat(px) / S)
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(in: body)

    // Drop shadow under the squircle
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0x000000, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x08101F))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Night-sky background
    linear(ctx, [color(0x18305A), color(0x0B1630), color(0x050A17)], [0, 0.55, 1],
           from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    let lantern = CGPoint(x: 512, y: 590)

    // Soft teal atmosphere around the lantern
    radial(ctx, [color(0x2EE6E8, 0.30), color(0x2EE6E8, 0.08), color(0x2EE6E8, 0)], [0, 0.5, 1], center: lantern, radius: 470)

    // Stars
    let stars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (210, 820, 4.5, 0.9), (290, 742, 3, 0.6), (180, 690, 2.5, 0.5), (360, 860, 3.2, 0.7),
        (812, 830, 3.5, 0.65), (860, 720, 2.5, 0.45), (250, 600, 2.2, 0.35), (760, 880, 2.4, 0.5),
    ]
    for (x, y, r, a) in stars {
        ctx.setFillColor(color(0xFFFFFF, a))
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    // Radar rings
    for (i, r) in [140.0, 250.0, 360.0, 470.0, 580.0].enumerated() {
        ctx.setStrokeColor(color(0x5FF3F0, 0.20 - CGFloat(i) * 0.03))
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: CGRect(x: lantern.x - r, y: lantern.y - r, width: r * 2, height: r * 2))
    }

    // Radar sweep: many thin wedges, brighter toward the leading edge
    let startDeg: CGFloat = 4, endDeg: CGFloat = 62, slices = 120
    for i in 0..<slices {
        let f = CGFloat(i) / CGFloat(slices - 1)
        let a0 = (startDeg + (endDeg - startDeg) * f) * .pi / 180
        let a1 = (startDeg + (endDeg - startDeg) * (f + 1.2 / CGFloat(slices))) * .pi / 180
        let wedge = CGMutablePath()
        wedge.move(to: lantern)
        wedge.addArc(center: lantern, radius: 640, startAngle: a0, endAngle: a1, clockwise: false)
        wedge.closeSubpath()
        ctx.saveGState()
        ctx.addPath(wedge)
        ctx.clip()
        let alpha = pow(f, 1.7) * 0.95
        radial(ctx, [color(0x9FFCF8, alpha), color(0x2EE6E8, alpha * 0.6), color(0x1BB8C4, alpha * 0.18)], [0, 0.5, 1], center: lantern, radius: 640)
        ctx.restoreGState()
    }
    // Leading edge line
    ctx.saveGState()
    let edge = endDeg * .pi / 180
    ctx.setStrokeColor(color(0xBFFFFB, 0.85))
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.move(to: lantern)
    ctx.addLine(to: CGPoint(x: lantern.x + cos(edge) * 560, y: lantern.y + sin(edge) * 560))
    ctx.strokePath()
    ctx.restoreGState()

    // A detected "blip" on the radar
    let blip = CGPoint(x: lantern.x + cos(48 * .pi / 180) * 360, y: lantern.y + sin(48 * .pi / 180) * 360)
    radial(ctx, [color(0xFFFFFF, 0.95), color(0x7FFBF6, 0.6), color(0x2EE6E8, 0)], [0, 0.35, 1], center: blip, radius: 30)

    // Ground / hill
    let hill = CGMutablePath()
    hill.addEllipse(in: CGRect(x: -60, y: -20, width: 1144, height: 260))
    ctx.saveGState()
    ctx.addPath(hill)
    ctx.clip()
    linear(ctx, [color(0x123B52), color(0x0A1F33), color(0x050D19)], [0, 0.5, 1], from: CGPoint(x: 512, y: 240), to: CGPoint(x: 512, y: 100))
    ctx.restoreGState()
    ctx.setStrokeColor(color(0x3FD9E0, 0.35))
    ctx.setLineWidth(3)
    ctx.addPath(hill)
    ctx.strokePath()

    // ---- Tower ----
    let baseY: CGFloat = 196, topY: CGFloat = 500
    let towerPath = CGMutablePath()
    towerPath.move(to: CGPoint(x: 384, y: baseY))
    towerPath.addLine(to: CGPoint(x: 640, y: baseY))
    towerPath.addLine(to: CGPoint(x: 586, y: topY))
    towerPath.addLine(to: CGPoint(x: 438, y: topY))
    towerPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: color(0x000000, 0.5))
    ctx.addPath(towerPath)
    ctx.setFillColor(color(0xDDE5EF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(towerPath)
    ctx.clip()
    linear(ctx, [color(0xFFFFFF), color(0xE7EDF5), color(0xA9B8CC)], [0, 0.45, 1], from: CGPoint(x: 400, y: 300), to: CGPoint(x: 640, y: 300))
    // Bands
    for (y0, h) in [(CGFloat(258), CGFloat(40)), (CGFloat(376), CGFloat(34))] {
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 300, y: y0, width: 420, height: h))
        linear(ctx, [color(0x39D5DE), color(0x1FA9B8), color(0x13788A)], [0, 0.5, 1], from: CGPoint(x: 400, y: y0), to: CGPoint(x: 640, y: y0))
        ctx.restoreGState()
    }
    // Windows
    ctx.setFillColor(color(0x0C1A30, 0.85))
    ctx.fill(CGRect(x: 499, y: 324, width: 26, height: 34))
    ctx.fill(CGRect(x: 501, y: 430, width: 22, height: 30))
    ctx.restoreGState()

    // Door
    let door = CGMutablePath()
    door.move(to: CGPoint(x: 488, y: baseY))
    door.addLine(to: CGPoint(x: 488, y: baseY + 44))
    door.addArc(center: CGPoint(x: 512, y: baseY + 44), radius: 24, startAngle: .pi, endAngle: 0, clockwise: true)
    door.addLine(to: CGPoint(x: 536, y: baseY))
    door.closeSubpath()
    ctx.addPath(door)
    ctx.setFillColor(color(0x0A1628))
    ctx.fillPath()

    // Gallery (balcony)
    let gallery = CGRect(x: 414, y: topY, width: 196, height: 26)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: gallery, cornerWidth: 6, cornerHeight: 6, transform: nil))
    ctx.clip()
    linear(ctx, [color(0xF5F8FC), color(0xB4C2D4)], [0, 1], from: CGPoint(x: 414, y: topY), to: CGPoint(x: 610, y: topY))
    ctx.restoreGState()
    // Railing posts
    ctx.setStrokeColor(color(0xC9D4E2))
    ctx.setLineWidth(4)
    for x in stride(from: CGFloat(424), through: 600, by: 22) {
        ctx.move(to: CGPoint(x: x, y: topY + 26)); ctx.addLine(to: CGPoint(x: x, y: topY + 44))
    }
    ctx.strokePath()
    ctx.move(to: CGPoint(x: 420, y: topY + 44)); ctx.addLine(to: CGPoint(x: 604, y: topY + 44)); ctx.strokePath()

    // Lantern glow
    radial(ctx, [color(0xFFFFFF, 0.95), color(0xA8FFFA, 0.55), color(0x2EE6E8, 0)], [0, 0.3, 1], center: lantern, radius: 150)

    // Lantern room glass
    let glass = CGRect(x: 456, y: topY + 30, width: 112, height: 84)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: glass, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.clip()
    radial(ctx, [color(0xFFFFFF), color(0xCFFFFC), color(0x58E9EA)], [0, 0.45, 1], center: CGPoint(x: 512, y: glass.midY), radius: 80)
    ctx.restoreGState()
    ctx.setStrokeColor(color(0x1A3350, 0.75))
    ctx.setLineWidth(4)
    for x in [CGFloat(484), 512, 540] {
        ctx.move(to: CGPoint(x: x, y: glass.minY)); ctx.addLine(to: CGPoint(x: x, y: glass.maxY))
    }
    ctx.strokePath()
    ctx.setStrokeColor(color(0xDCE5EF))
    ctx.setLineWidth(5)
    ctx.addPath(CGPath(roundedRect: glass, cornerWidth: 8, cornerHeight: 8, transform: nil))
    ctx.strokePath()

    // Roof
    let roofBase = glass.maxY
    let roof = CGMutablePath()
    roof.move(to: CGPoint(x: 436, y: roofBase))
    roof.addQuadCurve(to: CGPoint(x: 512, y: roofBase + 92), control: CGPoint(x: 452, y: roofBase + 70))
    roof.addQuadCurve(to: CGPoint(x: 588, y: roofBase), control: CGPoint(x: 572, y: roofBase + 70))
    roof.closeSubpath()
    ctx.saveGState()
    ctx.addPath(roof)
    ctx.clip()
    linear(ctx, [color(0xFFFFFF), color(0xDCE4EE), color(0x93A6BE)], [0, 0.45, 1], from: CGPoint(x: 440, y: roofBase), to: CGPoint(x: 590, y: roofBase))
    ctx.restoreGState()
    // Finial
    ctx.setFillColor(color(0xF2F6FA))
    ctx.fillEllipse(in: CGRect(x: 502, y: roofBase + 86, width: 20, height: 20))

    ctx.restoreGState() // end squircle clip

    // Subtle inner highlight along the top edge
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0xFFFFFF, 0.10))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, to path: String) {
    let rep = NSBitmapImageRep(cgImage: img)
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
}

let iconset = (outDir as NSString).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(atPath: iconset)
try! FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
let specs: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in specs {
    writePNG(render(size: px), to: (iconset as NSString).appendingPathComponent("\(name).png"))
}
writePNG(render(size: 1024), to: (outDir as NSString).appendingPathComponent("AppIcon-1024.png"))
print("Icon rendered to \(iconset)")
