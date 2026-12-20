import SwiftUI
import LighthouseKit

/// Draws what a script module's `render()` returned with Lighthouse's own components, so every module looks like a
/// part of the app. Controls send their callbacks back to the module's runtime.
struct ModuleNodeView: View {
    let node: ModuleNode
    let runtime: ModuleRuntime?

    var body: some View { content }

    private func color(_ key: String = "color", _ fallback: Color = .wtAccent) -> Color {
        guard let n = node.string(key) else { return fallback }
        return ModuleColor.named(n)
    }

    private var kids: some View {
        ForEach(node.children) { ModuleNodeView(node: $0, runtime: runtime) }
    }

    private func send(_ arg: JSONValue = .null) {
        if let a = node.string("action") { runtime?.invoke(a, arg) }
    }

    @ViewBuilder private var content: some View {
        switch node.type {
        case "vstack":
            VStack(alignment: align, spacing: spacing(10)) { kids }
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: align, vertical: .center))
        case "hstack":
            HStack(alignment: .center, spacing: spacing(10)) { kids }
        case "grid":
            let n = max(1, min(6, Int(node.number("columns") ?? 2)))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing(14), alignment: .top), count: n),
                      alignment: .leading, spacing: spacing(14)) { kids }
        case "section":
            VStack(alignment: .leading, spacing: 8) {
                if let t = node.string("title") { Text(t).font(.headline) }
                kids
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case "card":
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    if let t = node.string("title") {
                        CardHeader(title: t, symbol: node.string("icon") ?? "square.grid.2x2", tint: color(), subtitle: node.string("subtitle"))
                    }
                    kids
                }
            }
        case "text":
            Text(node.string("text") ?? "")
                .font(font)
                .fontWeight(node.bool("bold") == true ? .semibold : nil)
                .foregroundStyle(node.string("color").map { ModuleColor.named($0) } ?? .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case "icon":
            Image(systemName: node.string("symbol") ?? "questionmark")
                .font(.system(size: node.number("size") ?? 15, weight: .semibold))
                .foregroundStyle(color())
        case "badge":
            Pill(text: node.string("text") ?? "", color: color("color", .secondary), symbol: node.string("icon"))
        case "stat":
            StatTile(title: node.string("title") ?? "", value: node.string("value") ?? "", subtitle: node.string("subtitle"),
                     symbol: node.string("icon") ?? "number", tint: color(),
                     history: numbers("history"))
        case "chart":
            Sparkline(values: numbers("values") ?? [], tint: color(), maxValue: node.number("max"))
                .frame(height: node.number("height") ?? 60)
        case "progress":
            VStack(alignment: .leading, spacing: 4) {
                if let l = node.string("label") { Text(l).font(.caption).foregroundStyle(.secondary) }
                UsageBar(fraction: max(0, min(1, node.number("value") ?? 0)), tint: color(), height: 8)
            }
        case "divider":
            Divider().opacity(0.5)
        case "spacer":
            Spacer(minLength: 0)
        case "empty":
            HStack(spacing: 10) {
                Image(systemName: node.string("icon") ?? "tray").foregroundStyle(.tertiary)
                Text(node.string("text") ?? "").foregroundStyle(.secondary)
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
        case "button":
            moduleButton
        case "toggle":
            ModuleToggle(label: node.string("label") ?? "", value: node.bool("value") ?? false) { send(.bool($0)) }
        case "slider":
            ModuleSlider(label: node.string("label"), value: node.number("value") ?? 0, min: node.number("min") ?? 0,
                         max: node.number("max") ?? 1, step: node.number("step"), tint: color()) { send(.number($0)) }
        case "picker":
            ModulePicker(options: pickerOptions, value: node.string("value") ?? "") { send(.string($0)) }
        case "textField":
            ModuleTextField(label: node.string("label"), placeholder: node.string("placeholder") ?? "", value: node.string("value") ?? "") { send(.string($0)) }
        case "list":
            ModuleList(items: listItems, runtime: runtime)
        case "error":
            ModuleErrorBox(text: node.string("text") ?? "")
        default:
            Text("Unknown element: \(node.type)").font(.caption.monospaced()).foregroundStyle(.orange)
        }
    }

    private var align: HorizontalAlignment {
        switch node.string("align") {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }

    private func spacing(_ d: CGFloat) -> CGFloat { node.number("spacing").map { CGFloat($0) } ?? d }

    private var font: Font {
        switch node.string("style") {
        case "largeTitle": return .largeTitle.weight(.bold)
        case "title": return .title2.weight(.bold)
        case "headline": return .headline
        case "callout": return .callout
        case "caption": return .caption
        case "mono": return .callout.monospaced()
        default: return .body
        }
    }

    private func numbers(_ k: String) -> [Double]? {
        guard case .array(let a)? = node.props[k] else { return nil }
        return a.compactMap(\.doubleValue)
    }

    @ViewBuilder private var moduleButton: some View {
        let label = node.string("label") ?? ""
        let b = Button { send() } label: {
            if let i = node.string("icon") { Label(label, systemImage: i) } else { Text(label) }
        }
        switch node.string("style") {
        case "primary": b.buttonStyle(.borderedProminent)
        case "destructive": b.buttonStyle(.bordered).tint(.red)
        default: b.buttonStyle(.bordered)
        }
    }

    private var pickerOptions: [(String, String)] {
        guard case .array(let a)? = node.props["options"] else { return [] }
        return a.compactMap { o in o["value"]?.stringValue.map { ($0, o["label"]?.stringValue ?? $0) } }
    }

    private var listItems: [ModuleList.Item] {
        guard case .array(let a)? = node.props["items"] else { return [] }
        return a.enumerated().map { i, o in
            ModuleList.Item(id: i, title: o["title"]?.stringValue ?? "", subtitle: o["subtitle"]?.stringValue, icon: o["icon"]?.stringValue,
                            color: o["color"]?.stringValue, trailing: o["trailing"]?.stringValue, action: o["action"]?.stringValue)
        }
    }
}

// MARK: - Controls that keep their own value while the user changes them

private struct ModuleToggle: View {
    var label: String
    var value: Bool
    var onChange: (Bool) -> Void
    var body: some View {
        Toggle(label, isOn: Binding(get: { value }, set: { onChange($0) }))
            .toggleStyle(.switch)
    }
}

private struct ModuleSlider: View {
    var label: String?
    var value: Double
    var min: Double
    var max: Double
    var step: Double?
    var tint: Color
    var onChange: (Double) -> Void
    @ViewState private var live: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let label { Text(label).font(.callout) }
            let b = Binding(get: { live ?? value }, set: { live = $0 })
            Group {
                if let step, step > 0 {
                    Slider(value: b, in: min...Swift.max(min + 0.0001, max), step: step) { editing in commit(editing) }
                } else {
                    Slider(value: b, in: min...Swift.max(min + 0.0001, max)) { editing in commit(editing) }
                }
            }
            .tint(tint)
        }
    }

    private func commit(_ editing: Bool) {
        guard !editing, let v = live else { return }
        onChange(v)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { live = nil }
    }
}

private struct ModulePicker: View {
    var options: [(String, String)]
    var value: String
    var onChange: (String) -> Void
    var body: some View {
        SegPicker(Binding(get: { value }, set: { onChange($0) }), options)
    }
}

private struct ModuleTextField: View {
    var label: String?
    var placeholder: String
    var value: String
    var onChange: (String) -> Void
    @ViewState private var text: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let label { Text(label).font(.callout) }
            TextField(placeholder, text: Binding(get: { text ?? value }, set: { text = $0 }))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, f in if !f { commit() } }
        }
    }

    private func commit() {
        guard let t = text else { return }
        onChange(t)
        text = nil
    }
}

struct ModuleList: View {
    struct Item: Identifiable {
        var id: Int
        var title: String
        var subtitle: String?
        var icon: String?
        var color: String?
        var trailing: String?
        var action: String?
    }
    var items: [Item]
    var runtime: ModuleRuntime?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { i in
                let row = HStack(spacing: 10) {
                    if let ic = i.icon {
                        Image(systemName: ic).foregroundStyle(ModuleColor.named(i.color)).frame(width: 22)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(i.title).font(.callout).lineLimit(1)
                        if let s = i.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                    if let t = i.trailing { Text(t).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                    if i.action != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                if let a = i.action {
                    Button { runtime?.invoke(a) } label: { row }.buttonStyle(.plain)
                } else {
                    row
                }
                if i.id != items.last?.id { Divider().opacity(0.35) }
            }
        }
    }
}

struct ModuleErrorBox: View {
    var text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.3)))
    }
}
