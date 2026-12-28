import SwiftUI
import LighthouseKit

/// Temperatures & Fans: the speed of the fans, the map of the Mac, and every part with the temperature it is kept at.
struct HeatView: View {
    private var app: AppModel { AppModel.shared }
    private var heat: HeatModel { app.heat }
    @ViewState private var named: HeatPart?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: AppSection.heat.title, subtitle: String(localized: "How warm every part of this Mac is, and how fast its fans turn."),
                             symbol: AppSection.heat.symbol, tint: AppSection.heat.tint)
                if !heat.fans.isEmpty {
                    if !heat.canSteer { HeatHelperNote() }
                    if let e = heat.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    fanCard
                }
                if heat.looked {
                    if heat.parts.isEmpty {
                        Card { Text("This Mac does not tell any temperature.").foregroundStyle(.secondary) }
                    } else {
                        mapCard
                        listCard
                    }
                }
            }
            .padding(24)
        }
        .onAppear { heat.viewAppeared() }
        .onDisappear { heat.viewDisappeared() }
    }

    // MARK: Fans

    private var fanCard: some View {
        let hand = heat.hand, value = hand.map(heat.shown) ?? heat.turning, low = hand.map { $0 < heat.usual ?? 0 } ?? false
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Fan Speed"), symbol: "fan.fill", tint: .cyan, subtitle: revolutions) {
                    Toggle("Automatic", isOn: Binding(get: { heat.automatic }, set: { if $0 { heat.setAutomatic() } else { heat.setHand(heat.level) } }))
                        .toggleStyle(.switch).controlSize(.small).disabled(!heat.canSteer)
                }
                HStack(spacing: 12) {
                    FanSlider(value: value, usual: hand == nil ? nil : heat.usual.map(heat.shown), slowest: heat.slowest) { heat.setHand(heat.level(shown: $0)) }
                        .disabled(hand == nil || !heat.canSteer)
                        .opacity(hand == nil ? 0.6 : 1)
                        .accessibilityElement().accessibilityLabel(Text("Fan Speed")).accessibilityValue(Text(percent(value)))
                        .accessibilityAdjustableAction { d in if let hand { heat.setHand(hand + (d == .increment ? 0.05 : -0.05)) } }
                    Text(percent(value)).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(low ? Color.red : .primary)
                        .frame(width: 64, alignment: .trailing)
                }
                Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var hint: String {
        if heat.hand != nil {
            return heat.usualSure
                ? String(localized: "The red line is the speed macOS usually chooses when this Mac is this warm. It is learned while macOS steers, because macOS does not tell it now. When Lighthouse quits, macOS steers the fans again.")
                : String(localized: "This Mac has not been this warm yet while macOS steered, so the red line only shows the nearest speed known. Switch to Automatic if you are not sure.")
        }
        return heat.settings.own ? String(localized: "Lighthouse steers the fans by the temperatures you set below.") : macOS
    }

    /// What macOS does with them now, in words too: a fan that never changes looks broken otherwise.
    private var macOS: String {
        if heat.turning < 0.02 { return String(localized: "macOS steers the fans by itself; Lighthouse changes nothing. They stand still now, because the Mac is cool enough.") }
        if heat.level < 0.02 { return String(localized: "macOS steers the fans by itself; Lighthouse changes nothing. They turn at the slowest speed of this Mac now, because it needs no more.") }
        return String(localized: "macOS steers the fans by itself; Lighthouse changes nothing. This is the speed it has chosen now.")
    }

    private var revolutions: String {
        heat.fans.map { String(localized: "\(Int($0.now)) rpm") }.joined(separator: "  ·  ")
    }

    private func percent(_ v: Double) -> String { (v.isFinite ? v : 0).formatted(.percent.precision(.fractionLength(0))) }

    // MARK: Map

    private var mapCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Heat Map"), symbol: "thermometer.medium", tint: .orange)
                if let faces = HeatModel.faces {
                    let missing = HeatMaps.missing(heat.parts, on: faces)
                    HeatMapView(faces: faces.filter { f in f.spots.contains { heat.parts[$0.part] != nil } }, parts: heat.parts, named: $named)
                    if HeatMaps.halved(faces), heat.parts[.graphics] != nil {
                        note(String(localized: "Processor and graphics are one chip in this Mac; on the map each has a half of it."))
                    }
                    if !missing.isEmpty {
                        note(String(localized: "Not on the map, because their exact place is not known: \(missing.map(\.title).formatted(.list(type: .and)))"))
                    }
                } else {
                    HeatMapView(faces: [HeatMaps.drawing(of: HeatPart.allCases.filter { heat.parts[$0] != nil })], parts: heat.parts, labelled: true, named: $named)
                    note(String(localized: "The inside of this model has not been measured yet, so the parts stand side by side, not in their real places."))
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Parts

    private var listCard: some View {
        let own = heat.settings.own, steered = !heat.fans.isEmpty
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: String(localized: "Temperatures"), symbol: "list.bullet", tint: .green) {
                    if steered {
                        Toggle("My Own Temperatures", isOn: Binding(get: { own }, set: { heat.setOwn($0) }))
                            .toggleStyle(.switch).controlSize(.small).disabled(!heat.canSteer)
                    }
                }
                if steered {
                    Text("With your own temperatures Lighthouse steers the fans instead of macOS: they turn faster when a part gets warmer than you set. It can be colder than usual, not warmer.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 28), GridItem(.flexible())], spacing: 14) {
                    ForEach(HeatPart.allCases.filter { heat.parts[$0] != nil }, id: \.self) { part in
                        row(part, own: own, steered: steered).contentShape(Rectangle())
                            .onHover { if $0 { named = part } else if named == part { named = nil } }
                    }
                }
            }
        }
    }

    private func row(_ part: HeatPart, own: Bool, steered: Bool) -> some View {
        let now = heat.parts[part]?.now ?? 0, goal = own ? heat.target(part) : part.most
        let room = Double(part.most - HeatPart.coldest)
        return VStack(spacing: 5) {
            HStack {
                Text(part.title).lineLimit(1)
                Spacer()
                // red here as on the map: really hot, not a degree too much
                Text("\(Int(now))°").font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(part.excess(now) > 0.5 ? Color.red : .primary)
            }
            if steered && own {
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { Double(goal - HeatPart.coldest) / room }, set: { heat.setTarget(part, HeatPart.coldest + Int(($0 * room).rounded())) }))
                        .controlSize(.small).disabled(!heat.canSteer).accessibilityLabel(Text(part.title)).accessibilityValue(Text("\(goal)°"))
                    Text("\(goal)°").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
                }
            }
        }
    }
}

/// A slider with a red line at the speed macOS would choose, and red all the way up to it while the handle is below.
struct FanSlider: View {
    var value: Double
    var usual: Double?
    /// The handle cannot go below; a thin line shows where that is.
    var slowest: Double
    var onChange: (Double) -> Void
    @Environment(\.isEnabled) private var enabled
    private static let knob: CGFloat = 18

    var body: some View {
        GeometryReader { g in
            let r = Self.knob / 2, way = max(1, g.size.width - Self.knob), middle = g.size.height / 2
            let x = { (v: Double) in r + way * CGFloat(min(1, max(0, v))) }
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.primary.opacity(0.14)).frame(height: 6).offset(y: middle - 3)
                Capsule().fill(Color.cyan.gradient).frame(width: x(value), height: 6).offset(y: middle - 3)
                Capsule().fill(Color.primary.opacity(0.35)).frame(width: 2, height: 12).offset(x: x(slowest) - 1, y: middle - 6)
                if let usual {
                    if usual > value { Rectangle().fill(Color.red).frame(width: x(usual) - x(value), height: 6).offset(x: x(value), y: middle - 3) }
                    Capsule().fill(Color.red).frame(width: 3, height: Self.knob).offset(x: x(usual) - 1.5, y: middle - r)
                }
                Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5).frame(width: Self.knob, height: Self.knob).offset(x: x(value) - r, y: middle - r)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { if enabled { onChange(Double(($0.location.x - r) / way)) } })
        }
        .frame(height: 24)
    }
}

/// Fans can be read without the helper, not set.
private struct HeatHelperNote: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let h = app.helper, update = h.isInstalled
        HStack(spacing: 12) {
            Image(systemName: "key.horizontal.fill").foregroundStyle(.yellow).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(update ? String(localized: "Update the helper service to set the fans") : String(localized: "Install the helper service to set the fans")).font(.callout.weight(.semibold))
                Text("macOS lets only an administrator set the fans, so your Mac password is asked once. Temperatures and speeds are shown without it.").font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(h.status == .installing ? String(localized: "Installing…") : update ? String(localized: "Update") : String(localized: "Install")) { Task { _ = await h.install() } }
                .buttonStyle(.borderedProminent).disabled(h.status == .installing)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.yellow.opacity(0.25)))
    }
}

extension HeatPart {
    var title: String {
        switch self {
        case .processor: return String(localized: "Processor")
        case .graphics: return String(localized: "Graphics")
        case .heatsink: return String(localized: "Heat Sink")
        case .top: return String(localized: "Case Above the Keyboard")
        case .bottom: return String(localized: "Underside")
        case .palm: return String(localized: "Palm Rest")
        case .battery: return String(localized: "Battery")
        case .memory: return String(localized: "Memory")
        case .storage: return String(localized: "Storage")
        case .board: return String(localized: "Logic Board")
        case .power: return String(localized: "Voltage Regulators")
        case .thunderbolt: return String(localized: "Thunderbolt Ports")
        case .wireless: return "Wi‑Fi"
        case .speakers: return String(localized: "Speakers")
        }
    }
}
