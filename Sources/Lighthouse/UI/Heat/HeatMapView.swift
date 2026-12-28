import SwiftUI
import LighthouseKit

/// The inside of the Mac with every part in its place: green up to the temperature that is expected of it, over yellow and
/// orange to red when it is much too hot. Drawn like the one in PharOS.
struct HeatMapView: View {
    var faces: [HeatFace]
    var parts: [HeatPart: HeatSensors.Reading]
    /// A drawing without the real places: every part carries its name.
    var labelled = false
    @ViewState private var over: Over?

    private struct Over: Equatable { var face: Int; var spot: Int }
    private struct Shown { var spot: HeatSpot; var box: CGRect; var part: HeatPart; var now: Double; var heat: Double; var whole: Bool; var radius: CGFloat }
    private static let caseRadius: CGFloat = 11, spacing: CGFloat = 22

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { g in
                let tall = height(g.size)
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(faces.indices, id: \.self) { i in
                        VStack(spacing: 6) {
                            face(i, tall)
                            Text(faces[i].side.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: 270)
            Text(words).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity)
        }
    }

    private func height(_ room: CGSize) -> CGFloat {
        let wide = faces.reduce(0) { $0 + $1.frame.width / $1.frame.height }
        return max(40, min(room.height - 24, (room.width - Self.spacing * CGFloat(faces.count - 1)) / wide))
    }

    private var words: String {
        guard let over, faces.indices.contains(over.face), faces[over.face].spots.indices.contains(over.spot),
              let at = state(faces[over.face].spots[over.spot]) else { return String(localized: "Point at a part to see what it is and how warm it is.") }
        return "\(at.part.title)  ·  \(Int(at.now))°  ·  " + String(localized: "Expected: up to \(at.part.most)°")
    }

    private func state(_ spot: HeatSpot) -> (part: HeatPart, now: Double)? {
        guard let reading = parts[spot.part] else { return nil }
        if spot.sensors.isEmpty { return (spot.part, reading.now) }
        return spot.sensors.compactMap { reading.sensors[$0] }.max().map { (spot.part, $0) }
    }

    private func shown(_ face: HeatFace, _ k: CGFloat) -> [(Int, Shown)] {
        face.spots.enumerated().compactMap { i, spot in
            guard let at = state(spot) else { return nil }
            let box = scaled(spot.box, face, k), whole = spot.box == face.frame
            return (i, Shown(spot: spot, box: box, part: at.part, now: at.now, heat: at.part.excess(at.now), whole: whole,
                             radius: whole ? Self.caseRadius : min(4, box.width / 4, box.height / 4)))
        }
    }

    private func scaled(_ r: CGRect, _ face: HeatFace, _ k: CGFloat) -> CGRect {
        CGRect(x: (r.minX - face.frame.minX) * k, y: (r.minY - face.frame.minY) * k, width: r.width * k, height: r.height * k)
    }

    private func face(_ n: Int, _ tall: CGFloat) -> some View {
        let face = faces[n], k = tall / face.frame.height, size = CGSize(width: face.frame.width * k, height: tall)
        let spots = shown(face, k), lit = over?.face == n ? over?.spot : nil
        return Canvas { c, _ in
            let body = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Self.caseRadius)
            c.clip(to: body)
            c.fill(body, with: Self.fade(size.height, Color(red: 0.29, green: 0.26, blue: 0.36), Color(red: 0.15, green: 0.13, blue: 0.2)))
            for (_, s) in spots where s.whole { c.fill(body, with: .color(HeatColour.of(s.heat).opacity(0.16 + 0.4 * s.heat))) }
            for shape in face.plain { Self.draw(shape.kind, scaled(shape.box, face, k), in: c) }
            for (_, s) in spots where !s.whole && s.heat > 0 { Self.glow(s.box, s.heat, in: c) }
            for (i, s) in spots where !s.whole {
                Self.part(s.box, s.radius, s.heat, lit: lit == i, in: c)
                if labelled {
                    c.draw(Text(s.part.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black.opacity(0.75)),
                           in: CGRect(x: s.box.minX + 7, y: s.box.midY - 14, width: s.box.width - 14, height: 15))
                    c.draw(Text("\(Int(s.now))°").font(.system(size: 11).monospacedDigit()).foregroundStyle(.black.opacity(0.75)),
                           in: CGRect(x: s.box.minX + 7, y: s.box.midY + 1, width: s.box.width - 14, height: 15))
                }
            }
            c.stroke(Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5), cornerRadius: Self.caseRadius), with: .color(.white.opacity(0.24)))
        }
        .frame(width: size.width, height: size.height)
        .onContinuousHover { phase in
            var now: Over?
            // what lies above the others counts
            if case .active(let p) = phase, let hit = spots.last(where: { $0.1.box.contains(p) }) { now = Over(face: n, spot: hit.0) }
            if now == nil, over?.face != n { return }
            if over != now { over = now }
        }
        .accessibilityElement()
        .accessibilityLabel(face.side.title)
        .accessibilityValue(spots.map { "\($0.1.part.title) \(Int($0.1.now))°" }.joined(separator: ", "))
    }

    // MARK: Drawing

    private static func fade(_ height: CGFloat, from y: CGFloat = 0, _ top: Color, _ bottom: Color) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: [top, bottom]), startPoint: CGPoint(x: 0, y: y), endPoint: CGPoint(x: 0, y: y + height))
    }

    private static func draw(_ kind: HeatShape.Kind, _ box: CGRect, in c: GraphicsContext) {
        switch kind {
        case .box:
            let p = Path(roundedRect: box, cornerRadius: 4)
            c.fill(p, with: fade(box.height, from: box.minY, .black.opacity(0.34), .black.opacity(0.2)))
            c.stroke(p, with: .color(.white.opacity(0.09)))
        case .keys:
            let rows = 6, columns = 14, gap: CGFloat = 1.6
            let wide = (box.width + gap) / CGFloat(columns), high = (box.height + gap) / CGFloat(rows)
            var keys = Path()
            for row in 0..<rows {
                for column in 0..<columns where !(row == rows - 1 && column > 4 && column < 9) {
                    let long: CGFloat = row == rows - 1 && column == 4 ? 5 : 1   // the space bar
                    keys.addRoundedRect(in: CGRect(x: box.minX + CGFloat(column) * wide, y: box.minY + CGFloat(row) * high, width: long * wide - gap, height: high - gap),
                                        cornerSize: CGSize(width: 1.6, height: 1.6))
                }
            }
            c.fill(keys, with: .color(.black.opacity(0.42)))
        case .fan:
            let r = min(box.width, box.height) / 2, o = CGPoint(x: box.midX, y: box.midY), blades = 26
            let disc = Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r))
            c.fill(disc, with: fade(2 * r, from: o.y - r, Color(red: 0.05, green: 0.04, blue: 0.08).opacity(0.85), Color(red: 0.12, green: 0.1, blue: 0.17).opacity(0.85)))
            c.stroke(disc, with: .color(.white.opacity(0.2)))
            var all = Path()
            for n in 0..<blades {
                var blade = Path()
                blade.move(to: CGPoint(x: 0, y: -0.4 * r))
                blade.addCurve(to: CGPoint(x: 0.02 * r, y: -0.9 * r), control1: CGPoint(x: 0.1 * r, y: -0.6 * r), control2: CGPoint(x: 0.1 * r, y: -0.75 * r))
                all.addPath(blade, transform: CGAffineTransform(translationX: o.x, y: o.y).rotated(by: 2 * .pi * CGFloat(n) / CGFloat(blades)))
            }
            c.stroke(all, with: .color(.white.opacity(0.17)))
            c.fill(Path(ellipseIn: CGRect(x: o.x - 0.32 * r, y: o.y - 0.32 * r, width: 0.64 * r, height: 0.64 * r)),
                   with: fade(0.6 * r, from: o.y - 0.3 * r, Color(red: 0.36, green: 0.32, blue: 0.44), Color(red: 0.2, green: 0.17, blue: 0.26)))
        }
    }

    /// The light around something that is too hot.
    private static func glow(_ box: CGRect, _ heat: Double, in c: GraphicsContext) {
        let reach = 16 + 10 * heat, colour = HeatColour.of(heat)
        var g = c
        g.translateBy(x: box.midX, y: box.midY)
        g.scaleBy(x: box.width / 2 + reach, y: box.height / 2 + reach)
        g.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
               with: .radialGradient(Gradient(stops: [.init(color: colour.opacity(0.85 * heat), location: 0), .init(color: colour.opacity(0.4 * heat), location: 0.5),
                                                      .init(color: colour.opacity(0), location: 1)]), center: .zero, startRadius: 0, endRadius: 1))
    }

    private static func part(_ box: CGRect, _ radius: CGFloat, _ heat: Double, lit: Bool, in c: GraphicsContext) {
        let (r, g, b) = HeatColour.values(heat), p = Path(roundedRect: box, cornerRadius: radius)
        c.fill(p, with: fade(box.height, from: box.minY, Color(red: r + (1 - r) * 0.18, green: g + (1 - g) * 0.18, blue: b + (1 - b) * 0.18).opacity(0.95),
                             Color(red: r * 0.68, green: g * 0.68, blue: b * 0.68).opacity(0.95)))
        c.stroke(p, with: .color(.black.opacity(0.4)))
        // light from above
        var edge = Path()
        edge.move(to: CGPoint(x: box.minX + radius, y: box.minY + 1))
        edge.addLine(to: CGPoint(x: box.maxX - radius, y: box.minY + 1))
        c.stroke(edge, with: .color(.white.opacity(0.4)))
        if lit { c.stroke(Path(roundedRect: box.insetBy(dx: -1, dy: -1), cornerRadius: radius + 1), with: .color(.white.opacity(0.85)), lineWidth: 1.5) }
    }
}

/// The colour of a part, by how much too hot it is (`HeatPart.excess`).
enum HeatColour {
    private static let stops: [(at: Double, r: Double, g: Double, b: Double)] = [(0, 62, 196, 120), (0.35, 246, 205, 70), (0.65, 250, 140, 50), (1, 255, 52, 48)]

    static func values(_ heat: Double) -> (Double, Double, Double) {
        let n = max(1, stops.firstIndex { heat <= $0.at } ?? stops.count - 1), a = stops[n - 1], b = stops[n]
        let t = (heat - a.at) / (b.at - a.at)
        return ((a.r + (b.r - a.r) * t) / 255, (a.g + (b.g - a.g) * t) / 255, (a.b + (b.b - a.b) * t) / 255)
    }
    static func of(_ heat: Double) -> Color { let (r, g, b) = values(heat); return Color(red: r, green: g, blue: b) }
}
