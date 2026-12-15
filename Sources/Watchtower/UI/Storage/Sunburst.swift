import SwiftUI

/// Precomputed ring segments for the disk map. Rebuilt only when the focus, tree revision or filters change.
/// Each item in the focused folder gets its own clearly different colour; everything inside it stays in that colour
/// and gets lighter towards the edge. The file list beside the map uses the same colours.
final class SunburstLayout {
    struct Seg {
        var idx: Int32          // tree index, -1 for "small items"
        var depth: Int          // 1 = innermost ring
        var a0: Double
        var a1: Double
        var hue: Double
        var isDir: Bool
        var otherSize: Int64 = 0
        var otherCount: Int = 0

        func contains(_ s: Seg) -> Bool {
            s.depth >= depth && s.a0 >= a0 - 1e-9 && s.a1 <= a1 + 1e-9
        }
    }
    private(set) var segs: [Seg] = []
    private(set) var rings: [[Int]] = []
    private(set) var hueOf: [Int32: Double] = [:]
    private var key = ""
    let maxDepth = 4
    static let holeRatio: CGFloat = 0.36

    /// Ordered so neighbours never look alike.
    static let hues: [Double] = [0.58, 0.07, 0.78, 0.36, 0.95, 0.14, 0.49, 0.68, 0.01, 0.26]

    static func color(hue: Double, depth: Int, isDir: Bool) -> Color {
        if !isDir { return Color(hue: hue, saturation: 0.16, brightness: 0.62) }
        let d = Double(depth - 1)
        return Color(hue: hue, saturation: max(0.30, 0.74 - d * 0.13), brightness: min(0.98, 0.86 + d * 0.04))
    }

    /// Colour of a direct child of the focused folder (as shown in the list), gray when it is too small to get a slice.
    func listColor(_ idx: Int32, isDir: Bool) -> Color {
        guard let h = hueOf[idx] else { return Color.white.opacity(0.22) }
        return SunburstLayout.color(hue: h, depth: 1, isDir: isDir)
    }

    func update(tree: FileTree, focus: Int32, revision: Int, showHidden: Bool) {
        let k = "\(ObjectIdentifier(tree).hashValue)-\(focus)-\(revision)-\(showHidden)"
        guard k != key else { return }
        key = k
        segs = []
        hueOf = [:]
        rings = Array(repeating: [], count: maxDepth + 1)
        let start = -Double.pi / 2
        build(tree: tree, node: focus, depth: 1, a0: start, a1: start + 2 * .pi, hue: nil, showHidden: showHidden)
        for (i, s) in segs.enumerated() { rings[s.depth].append(i) }
    }

    private func build(tree: FileTree, node: Int32, depth: Int, a0: Double, a1: Double, hue: Double?, showHidden: Bool) {
        let total = Double(max(1, tree.size[Int(node)]))
        var kids = tree.children(node).filter { !tree.isDeleted($0) && tree.size[Int($0)] > 0 }
        if !showHidden { kids = kids.filter { tree.flags[Int($0)] & FileTree.fHidden == 0 } }
        kids.sort { tree.size[Int($0)] > tree.size[Int($1)] }
        let span = a1 - a0
        let minAngle = 0.014
        var a = a0
        var otherSize: Int64 = 0, otherCount = 0
        var n = 0
        for c in kids {
            let s = tree.size[Int(c)]
            let w = span * Double(s) / total
            if w < minAngle { otherSize += s; otherCount += 1; continue }
            let h = hue ?? SunburstLayout.hues[n % SunburstLayout.hues.count]
            n += 1
            let dir = tree.isDir(c) && !tree.isPackage(c)
            segs.append(Seg(idx: c, depth: depth, a0: a, a1: a + w, hue: h, isDir: dir))
            if depth == 1 { hueOf[c] = h }
            if dir && depth < maxDepth && w > minAngle * 1.5 {
                build(tree: tree, node: c, depth: depth + 1, a0: a, a1: a + w, hue: h, showHidden: showHidden)
            }
            a += w
        }
        if otherCount > 0 {
            let w = span * Double(otherSize) / total
            if w > 0.006 {
                segs.append(Seg(idx: -1, depth: depth, a0: a, a1: min(a1, a + w), hue: hue ?? 0, isDir: false, otherSize: otherSize, otherCount: otherCount))
            }
        }
    }

    static func geometry(_ size: CGSize) -> (c: CGPoint, r0: CGFloat, ringW: CGFloat, R: CGFloat) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let R = min(size.width, size.height) / 2 - 4
        let r0 = R * holeRatio
        return (c, r0, (R - r0) / 4, R)
    }

    func hit(_ p: CGPoint, in size: CGSize) -> (center: Bool, seg: Seg?) {
        let g = SunburstLayout.geometry(size)
        let dx = p.x - g.c.x, dy = p.y - g.c.y
        let r = (dx * dx + dy * dy).squareRoot()
        if r < g.r0 { return (true, nil) }
        let ring = Int((r - g.r0) / g.ringW) + 1
        guard ring >= 1, ring <= maxDepth else { return (false, nil) }
        var ang = atan2(Double(dy), Double(dx))
        if ang < -Double.pi / 2 { ang += 2 * .pi }
        for i in rings[ring] where segs[i].a0 <= ang && ang < segs[i].a1 { return (false, segs[i]) }
        return (false, nil)
    }

    func seg(for idx: Int32) -> Seg? { segs.first { $0.depth == 1 && $0.idx == idx } }
}

struct DiskMapView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var hoverSeg: SunburstLayout.Seg?
    @ViewState private var hoverCenter = false

    var body: some View {
        let storage = app.storage
        let layout = storage.sunburst
        if let tree = storage.tree {
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                ZStack {
                    canvas(layout: layout, selected: storage.selected, listHover: storage.hovered)
                    centerLabel(tree: tree)
                        .frame(width: side * SunburstLayout.holeRatio * 0.82, height: side * SunburstLayout.holeRatio * 0.82)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        let h = layout.hit(p, in: geo.size)
                        if h.seg?.idx != hoverSeg?.idx || h.seg?.depth != hoverSeg?.depth { hoverSeg = h.seg }
                        if h.center != hoverCenter { hoverCenter = h.center }
                    case .ended:
                        hoverSeg = nil; hoverCenter = false
                    }
                }
                .onTapGesture(coordinateSpace: .local) { p in
                    let h = layout.hit(p, in: geo.size)
                    if h.center { withAnimation(.snappy(duration: 0.3)) { storage.up() }; return }
                    guard let s = h.seg, s.idx >= 0 else { return }
                    if s.isDir { withAnimation(.snappy(duration: 0.3)) { storage.drill(s.idx) } } else { storage.select(s.idx) }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .id(storage.focus)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }

    private func canvas(layout: SunburstLayout, selected: Int32?, listHover: Int32?) -> some View {
        let segs = layout.segs
        // What to emphasise: the slice under the pointer, or the row hovered in the list.
        let focusSeg = hoverSeg.flatMap { $0.idx >= 0 ? $0 : nil } ?? listHover.flatMap { layout.seg(for: $0) }
        return Canvas { ctx, size in
            let g = SunburstLayout.geometry(size)
            ctx.fill(Path(ellipseIn: CGRect(x: g.c.x - g.r0 + 2, y: g.c.y - g.r0 + 2, width: (g.r0 - 2) * 2, height: (g.r0 - 2) * 2)),
                     with: .color(Color.white.opacity(0.05)))
            var paths: [Path] = []
            paths.reserveCapacity(segs.count)
            for s in segs {
                let ri = g.r0 + g.ringW * CGFloat(s.depth - 1)
                let ro = ri + g.ringW
                var p = Path()
                p.addArc(center: g.c, radius: ro, startAngle: .radians(s.a0), endAngle: .radians(s.a1), clockwise: false)
                p.addArc(center: g.c, radius: ri, startAngle: .radians(s.a1), endAngle: .radians(s.a0), clockwise: true)
                p.closeSubpath()
                paths.append(p)
                var color = s.idx < 0 ? Color.white.opacity(0.13) : SunburstLayout.color(hue: s.hue, depth: s.depth, isDir: s.isDir)
                if let f = focusSeg, !f.contains(s) { color = color.opacity(0.28) }
                ctx.fill(p, with: .color(color))
            }
            // Real gaps between slices: cut them out instead of painting a dark line.
            ctx.blendMode = .clear
            for p in paths { ctx.stroke(p, with: .color(.black), lineWidth: 2) }
            ctx.blendMode = .normal
            if let sel = selected, let i = segs.firstIndex(where: { $0.idx == sel }) {
                ctx.stroke(paths[i], with: .color(.white), lineWidth: 2.5)
            }
        }
    }

    @ViewBuilder
    private func centerLabel(tree: FileTree) -> some View {
        let storage = app.storage
        let f = storage.focus
        let parentSize = Double(max(1, tree.size[Int(f)]))
        let listSeg = hoverSeg == nil ? storage.hovered.flatMap { storage.sunburst.seg(for: $0) } : nil
        VStack(spacing: 4) {
            if let h = hoverSeg ?? listSeg {
                if h.idx >= 0 {
                    Image(nsImage: IconCache.shared.icon(forPath: storage.realPath(h.idx))).resizable().frame(width: 34, height: 34)
                    Text(tree.name(h.idx)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(Fmt.bytes(tree.size[Int(h.idx)])).font(.title3.weight(.bold).monospacedDigit())
                    Text("%" + String(Int((Double(tree.size[Int(h.idx)]) / parentSize * 100).rounded())) + String(localized: " · of this folder")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "square.grid.3x3.fill").font(.title2).foregroundStyle(.secondary)
                    Text("\(String(h.otherCount)) small items").font(.callout.weight(.semibold)).lineLimit(1)
                    Text(Fmt.bytes(h.otherSize)).font(.title3.weight(.bold).monospacedDigit())
                }
            } else {
                Image(nsImage: IconCache.shared.icon(forPath: storage.realPath(f))).resizable().frame(width: 38, height: 38)
                Text(f == 0 ? tree.rootDisplayName : tree.name(f)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(Fmt.bytes(tree.size[Int(f)])).font(.title3.weight(.bold).monospacedDigit())
                if f != 0 {
                    Label("Back", systemImage: "arrow.up").font(.caption).foregroundStyle(hoverCenter ? Color.primary : .secondary)
                }
            }
        }
        .minimumScaleFactor(0.7)
        .multilineTextAlignment(.center)
    }
}
