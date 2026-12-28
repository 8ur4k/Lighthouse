import SwiftUI
import LighthouseKit

/// The inside of the Mac with every part in its place: green up to the temperature that is expected of it, over yellow and
/// orange to red when it is much too hot. Drawn like the one in PharOS.
struct HeatMapView: View {
    var faces: [HeatFace]
    var parts: [HeatPart: HeatSensors.Reading]
    /// A drawing without the real places: every part carries its name.
    var labelled = false
    /// The part that is pointed at in the list or at its name.
    @Binding var named: HeatPart?
    @ViewState private var over: Over?

    private struct Over: Equatable { var face: Int; var spot: Int }
    private struct Shown { var spot: HeatSpot; var box: CGRect; var part: HeatPart; var now: Double; var heat: Double; var whole: Bool; var radius: CGFloat }
    /// A name beside the map, with a line to its part.
    private struct Name { var part: HeatPart; var left: Bool; var y: CGFloat; var end: CGPoint }
    private static let caseRadius: CGFloat = 11, spacing: CGFloat = 22, nameWidth: CGFloat = 176, nameHeight: CGFloat = 19, away: CGFloat = 26

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { g in
                let tall = height(g.size), edges = lefts(g.size.width, tall)
                ZStack(alignment: .topLeading) {
                    ForEach(faces.indices, id: \.self) { i in
                        VStack(spacing: 6) {
                            face(i, tall)
                            Text(faces[i].side.title).font(.caption).foregroundStyle(.secondary)
                        }
                        .offset(x: edges[i])
                    }
                    if !labelled { names(tall, edges) }
                }
            }
            .frame(height: 270)
            Text(words).font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity)
        }
    }

    /// The room the names take at each side.
    private var side: CGFloat { labelled ? 0 : Self.nameWidth + Self.away }

    private func height(_ room: CGSize) -> CGFloat {
        let wide = faces.reduce(0) { $0 + $1.frame.width / $1.frame.height }
        return max(40, min(room.height - 24, (room.width - 2 * side - Self.spacing * CGFloat(faces.count - 1)) / wide))
    }

    private func lefts(_ room: CGFloat, _ tall: CGFloat) -> [CGFloat] {
        let widths = faces.map { $0.frame.width * tall / $0.frame.height }
        var x = (room - widths.reduce(0, +) - Self.spacing * CGFloat(max(0, faces.count - 1))) / 2
        return widths.map { w in defer { x += w + Self.spacing }; return x }
    }

    private var words: String {
        guard let over, faces.indices.contains(over.face), faces[over.face].spots.indices.contains(over.spot),
              let at = state(faces[over.face].spots[over.spot]) else {
            if let named, let now = parts[named]?.now { return words(named, now) }
            return String(localized: "Point at a part to see what it is and how warm it is.")
        }
        return words(at.part, at.now)
    }

    private func words(_ part: HeatPart, _ now: Double) -> String {
        "\(part.title)  ·  \(Int(now))°  ·  " + String(localized: "Expected: up to \(part.most)°")
    }

    private func state(_ spot: HeatSpot) -> (part: HeatPart, now: Double)? {
        parts[spot.part].flatMap(spot.reads).map { (spot.part, $0) }
    }

    // MARK: Names

    /// With one side of the Mac half of the names stand left and half right; with two each side has its own.
    private func placed(_ tall: CGFloat, _ edges: [CGFloat]) -> [Name] {
        var boxes: [HeatPart: [(box: CGRect, whole: Bool, face: Int)]] = [:]
        for (i, face) in faces.enumerated() {
            for (_, s) in shown(face, tall / face.frame.height) { boxes[s.part, default: []].append((s.box.offsetBy(dx: edges[i], dy: 0), s.whole, i)) }
        }
        let middle = { (p: HeatPart) in boxes[p]!.map(\.box.midX).reduce(0, +) / CGFloat(boxes[p]!.count) }
        let order = HeatPart.allCases.filter { boxes[$0] != nil }.sorted { middle($0) < middle($1) }
        let halved = HeatMaps.halved(faces)   // the line to one half must not cross the other
        var names = order.enumerated().map { i, part in
            let own = boxes[part]!, left = faces.count > 1 ? own[0].face == 0 : i < order.count / 2 || part == .processor && halved
            let near = own.min { left ? $0.box.midX < $1.box.midX : $0.box.midX > $1.box.midX }!
            // the case itself is meant at its edge
            let end = near.whole ? CGPoint(x: left ? near.box.minX : near.box.maxX, y: near.box.maxY - 16) : CGPoint(x: near.box.midX, y: near.box.midY)
            return Name(part: part, left: left, y: end.y, end: end)
        }.sorted { $0.y < $1.y }
        for left in [true, false] {
            let own = names.indices.filter { names[$0].left == left }
            var lowest = Self.nameHeight / 2
            for i in own { names[i].y = max(names[i].y, lowest); lowest = names[i].y + Self.nameHeight }
            var highest = max(tall, CGFloat(own.count) * Self.nameHeight) - Self.nameHeight / 2
            for i in own.reversed() { names[i].y = min(names[i].y, highest); highest = names[i].y - Self.nameHeight }
        }
        return names
    }

    private func names(_ tall: CGFloat, _ edges: [CGFloat]) -> some View {
        let all = placed(tall, edges), lit = pointed
        let first = (edges.first ?? 0) - Self.away
        let last = (edges.last ?? 0) + (faces.last.map { $0.frame.width * tall / $0.frame.height } ?? 0) + Self.away
        return ZStack(alignment: .topLeading) {
            Canvas { c, _ in
                for n in all {
                    let on = lit == n.part, start = CGPoint(x: n.left ? first + 4 : last - 4, y: n.y)
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: CGPoint(x: start.x + (n.left ? 10 : -10), y: n.y))
                    line.addLine(to: n.end)
                    c.stroke(line, with: .color(.black.opacity(0.35)), lineWidth: on ? 3.5 : 2.5)
                    c.stroke(line, with: .color(.white.opacity(on ? 1 : 0.6)), lineWidth: on ? 1.5 : 0.8)
                    let dot = Path(ellipseIn: CGRect(x: n.end.x - 2.5, y: n.end.y - 2.5, width: 5, height: 5))
                    c.fill(dot, with: .color(.white))
                    c.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 0.8)
                }
            }
            .allowsHitTesting(false)
            ForEach(all, id: \.part) { n in
                let now = parts[n.part]?.now ?? 0
                HStack(spacing: 6) {
                    Text(n.part.title).lineLimit(1).minimumScaleFactor(0.8)
                    Text("\(Int(now))°").fontWeight(.semibold).monospacedDigit().foregroundStyle(n.part.excess(now) > 0.5 ? Color.red : .primary)
                }
                .font(.caption)
                .foregroundStyle(lit == nil || lit == n.part ? .primary : .secondary)
                .frame(width: Self.nameWidth, height: Self.nameHeight, alignment: n.left ? .trailing : .leading)
                .contentShape(Rectangle())
                .onHover { if $0 { named = n.part } else if named == n.part { named = nil } }
                .offset(x: n.left ? first - Self.nameWidth : last, y: n.y - Self.nameHeight / 2)
            }
        }
        .accessibilityHidden(true)   // the map says the same
    }

    /// The part that is pointed at, wherever.
    private var pointed: HeatPart? {
        if let over, faces.indices.contains(over.face), faces[over.face].spots.indices.contains(over.spot) { return faces[over.face].spots[over.spot].part }
        return named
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
        let spots = shown(face, k), lit = over?.face == n ? over?.spot : nil, one = over == nil ? named : nil
        return Canvas { c, _ in
            let body = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: Self.caseRadius)
            c.clip(to: body)
            c.fill(body, with: Self.fade(size.height, Color(red: 0.29, green: 0.26, blue: 0.36), Color(red: 0.15, green: 0.13, blue: 0.2)))
            for (_, s) in spots where s.whole { c.fill(body, with: .color(HeatColour.of(s.heat).opacity(0.16 + 0.4 * s.heat))) }
            for shape in face.plain { Self.draw(shape.kind, scaled(shape.box, face, k), in: c) }
            for (_, s) in spots where !s.whole && s.heat > 0 { Self.glow(s.box, s.heat, in: c) }
            for (i, s) in spots where !s.whole {
                Self.part(s.box, s.radius, s.heat, lit: lit == i || one == s.part, in: c)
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
