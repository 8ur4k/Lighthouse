import SwiftUI
import LighthouseReplayKit
import Charts
import AppKit
import Quartz

extension Color {
    static let wtAccent = Color(red: 0.24, green: 0.86, blue: 0.90)
    /// The purple of PharOS.
    static let pharos = Color(red: 0.52, green: 0.42, blue: 1)
    static let wtDown = Color(red: 0.25, green: 0.62, blue: 1.0)
    static let wtUp = Color(red: 1.0, green: 0.55, blue: 0.25)
    static let cardFill = Color.white.opacity(0.045)
    static let cardStroke = Color.white.opacity(0.07)
}

// MARK: - Containers

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.cardStroke))
    }
}

struct CardHeader<Trailing: View>: View {
    var title: String
    var symbol: String
    var tint: Color = .wtAccent
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).font(.headline)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(title: String, symbol: String, tint: Color = .wtAccent, subtitle: String? = nil) {
        self.init(title: title, symbol: symbol, tint: tint, subtitle: subtitle) { EmptyView() }
    }
}

struct ScreenHeader<Trailing: View>: View {
    var title: String
    var subtitle: String
    var symbol: String
    var tint: Color
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.gradient).frame(width: 40, height: 40)
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            trailing
        }
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String, symbol: String, tint: Color) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, tint: tint) { EmptyView() }
    }
}

/// Apple-style pill tab strip used for sub-sections of each screen.
struct TabStrip<T: Hashable & Identifiable>: View {
    let items: [T]
    @Binding var selection: T
    let title: (T) -> String
    var badge: (T) -> Int? = { _ in nil }
    @Namespace private var ns
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items) { item in
                    let on = item == selection
                    Button {
                        selection = item
                    } label: {
                        HStack(spacing: 5) {
                            Text(title(item)).font(.callout.weight(on ? .semibold : .regular))
                            if let b = badge(item), b > 0 {
                                Text("\(b)").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.orange.opacity(0.85))).foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .background {
                            if on { Capsule().fill(Color.white.opacity(0.12)).matchedGeometryEffect(id: "tab", in: ns) }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            // Only the strip animates (the pill slides); the page below switches at once, the way Apple's
            // segmented tabs do, instead of cross-fading two full layouts over each other.
            .animation(.snappy(duration: 0.25), value: selection)
            .padding(3)
            .background(Capsule().fill(Color.white.opacity(0.04)))
            .overlay(Capsule().strokeBorder(Color.cardStroke))
        }
        .scrollClipDisabled()
    }
}

/// Segmented choice with equal-width segments that always stays inside its frame. The system segmented picker sizes
/// segments to their text and ignored a fixed width: longer labels ("Highest") overflowed the row and pushed it out
/// of line. Labels here shrink a little or truncate instead.
struct SegPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, title: String)]

    init(_ selection: Binding<T>, _ options: [(T, String)]) {
        _selection = selection
        self.options = options.map { (value: $0.0, title: $0.1) }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let on = o.value == selection
                Button {
                    selection = o.value
                } label: {
                    Text(o.title)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .foregroundStyle(on ? Color.black : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.wtAccent : Color.clear))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(o.title)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.06)))
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Stats & charts

/// A small trend line with a soft fill. Drawn as plain shapes: Swift Charts built two marks per sample (≈240 views
/// for a two‑minute history), and re-laying those out every second kept the main thread busy on every dashboard.
struct Sparkline: View {
    var values: [Double]
    var tint: Color = .wtAccent
    var maxValue: Double? = nil
    var secondary: [Double]? = nil
    var secondaryTint: Color = .wtUp
    var body: some View {
        let peak = (values + (secondary ?? [])).filter(\.isFinite).max() ?? 1
        let top = max(maxValue ?? 0, peak, 0.0001) * 1.08
        let count = max(values.count, secondary?.count ?? 0)
        ZStack {
            SparkPath(values: values, top: top, count: count, closed: true)
                .fill(LinearGradient(colors: [tint.opacity(0.45), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            SparkPath(values: values, top: top, count: count, closed: false)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if let secondary {
                SparkPath(values: secondary, top: top, count: count, closed: false)
                    .stroke(secondaryTint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Monotone cubic curve through the samples (Steffen's method, as Charts' `.monotone`): smooth and never overshooting,
/// so a quiet line doesn't dip below zero or bulge above a peak.
struct SparkPath: Shape {
    var values: [Double]
    var top: Double
    var count: Int
    var closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !values.isEmpty, rect.width > 0, rect.height > 0, top > 0 else { return path }
        func y(_ v: Double) -> CGFloat {
            let c = v.isFinite ? min(max(v, 0), top) : 0
            return rect.maxY - CGFloat(c / top) * rect.height
        }
        let pts: [CGPoint]
        if values.count == 1 {
            pts = [CGPoint(x: rect.minX, y: y(values[0])), CGPoint(x: rect.maxX, y: y(values[0]))]
        } else {
            let step = rect.width / CGFloat(max(count, values.count) - 1)
            pts = values.indices.map { CGPoint(x: rect.minX + CGFloat($0) * step, y: y(values[$0])) }
        }
        let m = pts.count
        var t = [CGFloat](repeating: 0, count: m)
        func sign(_ v: CGFloat) -> CGFloat { v > 0 ? 1 : (v < 0 ? -1 : 0) }
        if m > 2 {
            for k in 1..<(m - 1) {
                let h0 = pts[k].x - pts[k - 1].x, h1 = pts[k + 1].x - pts[k].x
                let s0 = (pts[k].y - pts[k - 1].y) / h0, s1 = (pts[k + 1].y - pts[k].y) / h1
                let p = (s0 * h1 + s1 * h0) / (h0 + h1)
                t[k] = (sign(s0) + sign(s1)) * min(abs(s0), abs(s1), 0.5 * abs(p))
            }
            t[0] = (3 * (pts[1].y - pts[0].y) / (pts[1].x - pts[0].x) - t[1]) / 2
            t[m - 1] = (3 * (pts[m - 1].y - pts[m - 2].y) / (pts[m - 1].x - pts[m - 2].x) - t[m - 2]) / 2
        } else {
            let s = (pts[1].y - pts[0].y) / (pts[1].x - pts[0].x)
            t[0] = s; t[1] = s
        }
        path.move(to: pts[0])
        for k in 0..<(m - 1) {
            let dx = (pts[k + 1].x - pts[k].x) / 3
            path.addCurve(to: pts[k + 1],
                          control1: CGPoint(x: pts[k].x + dx, y: min(rect.maxY, max(rect.minY, pts[k].y + dx * t[k]))),
                          control2: CGPoint(x: pts[k + 1].x - dx, y: min(rect.maxY, max(rect.minY, pts[k + 1].y - dx * t[k + 1]))))
        }
        if closed {
            path.addLine(to: CGPoint(x: pts[m - 1].x, y: rect.maxY))
            path.addLine(to: CGPoint(x: pts[0].x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

struct StatTile: View {
    var title: String
    var value: String
    var subtitle: String? = nil
    var symbol: String
    var tint: Color
    var history: [Double]? = nil
    var historyMax: Double? = nil
    var secondary: [Double]? = nil
    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).foregroundStyle(tint).font(.subheadline.weight(.semibold))
                    Text(title).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                }
                Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let history, history.count > 1 {
                    Sparkline(values: history, tint: tint, maxValue: historyMax, secondary: secondary).frame(height: 34)
                }
            }
        }
    }
}

struct RingGauge: View {
    var value: Double          // 0...1
    var tint: Color
    var lineWidth: CGFloat = 8
    var label: String? = nil
    var caption: String? = nil
    /// Animate changes. Off for live values: an animation each second means redrawing the window every frame.
    var animated = false
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            Circle().trim(from: 0, to: max(0.001, min(1, value)))
                .stroke(AngularGradient(colors: [tint.opacity(0.6), tint], center: .center), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(animated ? .smooth(duration: 0.6) : nil, value: value)
            VStack(spacing: 0) {
                if let label { Text(label).font(.system(.headline, design: .rounded)).monospacedDigit() }
                if let caption { Text(caption).font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A slow radar sweep — Lighthouse's signature motif. The rings and the sweep are drawn once into layer images and
/// the sweep is turned by Core Animation, so the app does no work per frame. Pauses while the window is in the
/// background and stays still when "Reduce Motion" is on.
struct RadarSweep: NSViewRepresentable {
    var tint: Color = .wtAccent
    var rings: Int = 4
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RadarSweepView { RadarSweepView() }
    func updateNSView(_ v: RadarSweepView, context: Context) {
        v.configure(tint: NSColor(tint), rings: max(1, rings), animating: appearsActive && !reduceMotion)
    }
}

final class RadarSweepView: NSView {
    private let grid = CALayer()
    private let sweep = CALayer()
    private var tint = NSColor.systemTeal
    private var rings = 4
    private var animating = true
    private var renderedKey = ""
    private static let period: CFTimeInterval = 6
    private static let trail: CGFloat = 0.9

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(grid)
        layer?.addSublayer(sweep)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { false }
    /// Purely decorative: clicks go to whatever is behind it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(tint: NSColor, rings: Int, animating: Bool) {
        if tint != self.tint || rings != self.rings {
            self.tint = tint
            self.rings = rings
            needsLayout = true
        }
        setAnimating(animating)
    }

    override func layout() {
        super.layout()
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        renderedKey = ""
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderedKey = ""
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { ensureSpin() }
    }

    private func render() {
        let size = bounds.size
        guard size.width >= 4, size.height >= 4 else { return }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        grid.frame = bounds
        sweep.bounds = CGRect(origin: .zero, size: size)
        sweep.position = CGPoint(x: bounds.midX, y: bounds.midY)
        grid.contentsScale = scale
        sweep.contentsScale = scale
        let key = "\(size.width)x\(size.height)@\(scale)|\(rings)|\(tint)"
        if key != renderedKey {
            renderedKey = key
            var gridImage: CGImage?
            var sweepImage: CGImage?
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let ringColor = tint.withAlphaComponent(0.10).cgColor
                let crossColor = tint.withAlphaComponent(0.07).cgColor
                let rings = rings
                gridImage = Self.image(size: size, scale: scale) { ctx, c, r in
                    ctx.setLineWidth(1)
                    ctx.setStrokeColor(ringColor)
                    for i in 1...rings {
                        let rr = r * CGFloat(i) / CGFloat(rings) - 0.5
                        ctx.strokeEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
                    }
                    ctx.setStrokeColor(crossColor)
                    ctx.move(to: CGPoint(x: c.x - r, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + r, y: c.y))
                    ctx.move(to: CGPoint(x: c.x, y: c.y - r)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + r))
                    ctx.strokePath()
                }
                // The beam points right (angle 0). The layer turns clockwise, so the fading trail lies on the
                // counter-clockwise side, which is positive angles in this y-up bitmap.
                let tint = tint
                sweepImage = Self.image(size: size, scale: scale) { ctx, c, r in
                    let steps = 90
                    for k in 0..<steps {
                        let a0 = Self.trail * CGFloat(k) / CGFloat(steps)
                        let a1 = Self.trail * CGFloat(k + 1) / CGFloat(steps)
                        let alpha = 0.22 * (1 - (CGFloat(k) + 0.5) / CGFloat(steps))
                        ctx.setFillColor(tint.withAlphaComponent(alpha).cgColor)
                        ctx.move(to: c)
                        ctx.addArc(center: c, radius: r, startAngle: a0, endAngle: a1, clockwise: false)
                        ctx.closePath()
                        ctx.fillPath()
                    }
                    ctx.setStrokeColor(tint.withAlphaComponent(0.55).cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.move(to: c)
                    ctx.addLine(to: CGPoint(x: c.x + r, y: c.y))
                    ctx.strokePath()
                }
            }
            grid.contents = gridImage
            sweep.contents = sweepImage
        }
        CATransaction.commit()
        ensureSpin()
    }

    private static func image(size: CGSize, scale: CGFloat, draw: (CGContext, CGPoint, CGFloat) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setShouldAntialias(true)
        draw(ctx, CGPoint(x: size.width / 2, y: size.height / 2), min(size.width, size.height) / 2)
        return ctx.makeImage()
    }

    private func ensureSpin() {
        guard sweep.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = -2 * Double.pi          // negative = clockwise in this y-up layer
        a.duration = Self.period
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        sweep.add(a, forKey: "spin")
        if !animating { freeze() }
    }

    private func setAnimating(_ on: Bool) {
        guard on != animating else { return }
        animating = on
        if on {
            let paused = sweep.timeOffset
            sweep.speed = 1
            sweep.timeOffset = 0
            sweep.beginTime = 0
            sweep.beginTime = sweep.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else {
            freeze()
        }
    }

    private func freeze() {
        let now = sweep.convertTime(CACurrentMediaTime(), from: nil)
        sweep.speed = 0
        sweep.timeOffset = now
    }
}

struct UsageBar: View {
    var fraction: Double
    var tint: Color
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.07))
                // Not animated: these bars follow live values, and a width animation re-lays out the window every frame.
                Capsule().fill(tint.gradient).frame(width: max(height, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}

struct SegmentedBar: View {
    struct Segment: Identifiable { let id = UUID(); var value: Double; var color: Color; var label: String }
    var segments: [Segment]
    var height: CGFloat = 12
    var showLegend = true
    var format: (Double) -> String = { Fmt.bytes($0) }
    var body: some View {
        let total = max(segments.reduce(0) { $0 + $1.value }, 1)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(segments) { s in
                        RoundedRectangle(cornerRadius: 3).fill(s.color.gradient)
                            .frame(width: max(0, (g.size.width - CGFloat(segments.count - 1) * 2) * s.value / total))
                    }
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: height / 2))
            if showLegend {
                HStack(spacing: 14) {
                    ForEach(segments) { s in
                        HStack(spacing: 5) {
                            Circle().fill(s.color).frame(width: 8, height: 8)
                            Text(s.label).font(.caption).foregroundStyle(.secondary)
                            Text(format(s.value)).font(.caption.weight(.medium)).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Small pieces

struct AppIconView: View {
    var path: String?
    var size: CGFloat = 22
    var body: some View {
        Image(nsImage: IconCache.shared.icon(forPath: path)).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

struct Pill: View {
    var text: String
    var color: Color = .secondary
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)) }
            Text(text).font(.caption2.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.16)))
    }
}

struct RateLabel: View {
    var down: Double
    var up: Double
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
            Label(Fmt.rate(down), systemImage: "arrow.down").foregroundStyle(Color.wtDown)
            Label(Fmt.rate(up), systemImage: "arrow.up").foregroundStyle(Color.wtUp)
        }
        .labelStyle(TightLabelStyle())
        .font(compact ? .caption.monospacedDigit() : .callout.monospacedDigit())
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) { configuration.icon.font(.caption2.weight(.bold)); configuration.title }
    }
}

/// Pulsing "live" dot. The pulse is a Core Animation layer animation: a SwiftUI `repeatForever` animation re-rendered
/// the whole window every frame (the DPI screen used ~29% CPU for this dot alone).
struct LiveDot: NSViewRepresentable {
    var color: Color = .green
    func makeNSView(context: Context) -> LiveDotView { LiveDotView() }
    func updateNSView(_ v: LiveDotView, context: Context) { v.setColor(NSColor(color)) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveDotView, context: Context) -> CGSize? { CGSize(width: 7, height: 7) }
}

final class LiveDotView: NSView {
    private let dot = CALayer()
    private let ring = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
        wantsLayer = true
        layer?.masksToBounds = false
        dot.frame = bounds
        dot.cornerRadius = 3.5
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds, transform: nil)
        ring.fillColor = nil
        ring.lineWidth = 6
        layer?.addSublayer(ring)
        layer?.addSublayer(dot)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.6
        scale.toValue = 1.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8
        fade.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [scale, fade]
        g.duration = 1.4
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        g.repeatCount = .infinity
        g.isRemovedOnCompletion = false
        ring.opacity = 0
        pulse = g
        ensurePulse()
    }

    private var pulse: CAAnimation?

    required init?(coder: NSCoder) { fatalError() }

    /// AppKit drops layer animations when the view leaves its window (screen switches): add it back.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensurePulse()
    }

    private func ensurePulse() {
        guard let pulse, ring.animation(forKey: "pulse") == nil else { return }
        ring.add(pulse, forKey: "pulse")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 7, height: 7) }

    func setColor(_ c: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.backgroundColor = c.cgColor
        ring.strokeColor = c.withAlphaComponent(0.5).cgColor
        CATransaction.commit()
    }
}

struct EmptyStateView<Actions: View>: View {
    var symbol: String
    var title: String
    var message: String
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 42, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            actions.padding(.top, 4)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

struct KV: View {
    var key: String
    var value: String
    var mono = false
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // The key gets its room first: in a narrow panel a long value wraps, the key never breaks per letter.
            Text(key).foregroundStyle(.secondary).lineLimit(2).layoutPriority(1)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
                .font(mono ? .callout.monospaced() : .callout)
        }
        .font(.callout)
    }
}

struct SignatureBadge: View {
    var info: SigningInfo?
    var body: some View {
        if let info {
            switch info.kind {
            case .apple: Pill(text: "Apple", color: .secondary, symbol: "apple.logo")
            case .appStore: Pill(text: "App Store", color: .blue, symbol: "checkmark.seal.fill")
            case .developerID: Pill(text: info.notarized == true ? String(localized: "Verified developer") : String(localized: "Developer signed"), color: .green, symbol: "checkmark.seal.fill")
            case .adhoc: Pill(text: String(localized: "Ad-hoc signature"), color: .orange, symbol: "seal")
            case .unsigned: Pill(text: String(localized: "Unsigned"), color: .red, symbol: "exclamationmark.triangle.fill")
            case .invalid: Pill(text: String(localized: "Broken signature"), color: .red, symbol: "xmark.seal.fill")
            default: Pill(text: info.label, color: .secondary)
            }
        }
    }
}

struct SeverityIcon: View {
    var severity: Insight.Severity
    var body: some View {
        Image(systemName: severity.symbol).foregroundStyle(severity.color).font(.body)
    }
}

/// Inline note shown where a feature needs the privileged helper.
struct HelperRequiredNote: View {
    private var app: AppModel { AppModel.shared }
    var feature: String
    var body: some View {
        if !app.helper.isConnected {
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal.fill").foregroundStyle(.yellow).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("The helper service is needed for \(feature)").font(.callout.weight(.semibold))
                    Text("The helper service runs with administrator rights; your Mac password is asked once during installation.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(app.helper.status == .installing ? String(localized: "Installing…") : (app.helper.status == .outdated ? String(localized: "Update") : String(localized: "Install"))) {
                    Task { _ = await app.helper.install() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.helper.status == .installing)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.yellow.opacity(0.25)))
        }
    }
}

/// Pulsing outline shown when an AI agent points at an item ("show_in_app").
struct AgentHighlight: ViewModifier {
    private var app: AppModel { AppModel.shared }
    var id: String
    @ViewState private var pulse = false
    func body(content: Content) -> some View {
        let on = app.agent.highlightTarget == id
        content.overlay {
            if on {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(LinearGradient(colors: [.pink, .purple, .wtAccent], startPoint: .leading, endPoint: .trailing), lineWidth: 2)
                    .opacity(pulse ? 1 : 0.35)
                    .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever()) { pulse = true } }
                    .onDisappear { pulse = false }
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func agentHighlight(_ id: String) -> some View { modifier(AgentHighlight(id: id)) }
}

/// Apple-Intelligence-style glow around the whole window while an AI is working.
struct AIGlowOverlay: View {
    var active: Bool
    @ViewState private var start = Date()
    var body: some View {
        if active {
            TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
                let t = tl.date.timeIntervalSince(start)
                let colors: [Color] = [.pink, .purple, .blue, .wtAccent, .orange, .pink]
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AngularGradient(colors: colors, center: .center, angle: .degrees(t * 60)), lineWidth: 3)
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AngularGradient(colors: colors, center: .center, angle: .degrees(t * 60)), lineWidth: 10)
                        .blur(radius: 14).opacity(0.55)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

// MARK: - Quick Look

struct QuickLookPreview: NSViewRepresentable {
    var url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .compact)!
        v.autostarts = true
        v.shouldCloseWithWindow = false
        v.previewItem = url as NSURL
        return v
    }
    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) { v.close() }
}

// MARK: - Formatting helpers

enum TR {
    static var relative: RelativeDateTimeFormatter {   // per call: the language can change while running
        let f = RelativeDateTimeFormatter()
        f.locale = LiveLanguage.locale
        f.unitsStyle = .short
        return f
    }
    static func ago(_ d: Date?) -> String {
        guard let d else { return "—" }
        if abs(d.timeIntervalSinceNow) < 60 { return String(localized: "just now") }
        return relative.localizedString(for: d, relativeTo: Date())
    }
    static func date(_ d: Date?) -> String {
        guard let d else { return "—" }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(LiveLanguage.locale))
    }
    static func day(_ d: Date?) -> String {
        guard let d else { return "—" }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(LiveLanguage.locale))
    }
    static func time(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .standard).locale(LiveLanguage.locale))
    }
    static func percent(_ v: Double) -> String { String(localized: "\((v < 10 ? (v * 10).rounded() / 10 : v.rounded()).formatted(.number.precision(.fractionLength(0...1))))%") }
    /// A process / app / feature CPU figure as shown everywhere: share of the whole Mac (see `CPUScale`).
    static func cpu(_ percentOfCore: Double) -> String { percent(CPUScale.share(percentOfCore)) }
}

/// One CPU scale on every screen: 100 % = every core of this Mac busy, the same scale as the Performance total.
/// Samplers measure "% of one core" (Activity Monitor's scale: 130 % = 1.3 cores), which let a single app show more
/// than the whole Mac's total and Self Control show more than Performance. Convert with `share` before showing,
/// comparing with the total or handing a figure to the user or the AI.
enum CPUScale {
    static let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    static func share(_ percentOfCore: Double) -> Double { percentOfCore / cores }
    /// Back to the sampler's scale (for thresholds the user gives in whole-Mac percent).
    static func perCore(_ share: Double) -> Double { share * cores }
}

/// The macOS 27 SDK declares `@State` as a macro whose plugin ships only with Xcode. This alias selects the
/// classic property wrapper so the app builds with the Command Line Tools alone. Use `@ViewState` in views.
typealias ViewState = SwiftUI.State

// MARK: - Positional table rows

/// A table row identified by its place in the list, not by the item it shows. The live tables (processes, apps,
/// network apps) re-sort every second; keyed by the item's own id, NSTableView removed and re-inserted every row that
/// moved and measured each one's height again (most of the app's CPU on Performance › All Processes). Keyed by position,
/// only the cells' contents change. Keep every row of such a table the same height.
struct Slot<Item>: Identifiable {
    let id: Int
    let item: Item
}

extension Array {
    /// Sorts with the table's comparators and numbers the rows by position.
    func slots(sortedBy sort: [KeyPathComparator<Slot<Element>>]) -> [Slot<Element>] {
        var s = enumerated().map { Slot(id: $0.offset, item: $0.element) }
        s.sort(using: sort)
        for i in s.indices { s[i] = Slot(id: i, item: s[i].item) }
        return s
    }
}

extension Binding where Value == Int? {
    /// Selection of a positional table, stored as the item's own key so it follows the item when it moves.
    static func slotSelection<Item, Key: Hashable>(_ rows: [Slot<Item>], key: KeyPath<Item, Key>,
                                                    get: @escaping () -> Key?, set: @escaping (Key?) -> Void) -> Binding<Int?> {
        Binding(get: {
            guard let k = get() else { return nil }
            return rows.first { $0.item[keyPath: key] == k }?.id
        }, set: { i in
            set(i.flatMap { $0 < rows.count ? rows[$0].item[keyPath: key] : nil })
        })
    }
}
