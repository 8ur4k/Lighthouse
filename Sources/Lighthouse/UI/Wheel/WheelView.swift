import SwiftUI
import AppKit

/// Mouse Wheel: where one notch counts as one whole step, how far it moves, and a place to try it.
struct WheelView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let w = app.wheel
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: String(localized: "Mouse Wheel"), subtitle: String(localized: "Every notch of the wheel counts as one whole step, slow or fast."),
                             symbol: AppSection.wheel.symbol, tint: AppSection.wheel.tint) {
                    Toggle("On", isOn: Binding(get: { w.config.enabled }, set: { v in w.update { $0.enabled = v } }))
                        .toggleStyle(.switch).controlSize(.small)
                }
                Group {
                    scopeCard
                    stepCard
                }
                .disabled(!w.config.enabled)
                .opacity(w.config.enabled ? 1 : 0.5)
                tryCard
                infoCard
            }
            .padding(24)
        }
        .onAppear { w.viewAppeared() }
        .onDisappear { w.viewDisappeared() }
    }

    private var scopeCard: some View {
        let w = app.wheel
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Where"), symbol: "macwindow.on.rectangle", tint: .blue)
                SegPicker(Binding(get: { w.config.scope }, set: { v in w.update { $0.scope = v } }), [
                    (.everywhere, String(localized: "Whole Mac")),
                    (.except, String(localized: "All but these apps")),
                    (.only, String(localized: "Only these apps")),
                ])
                if w.config.scope == .everywhere {
                    Text("The wheel is corrected in every app.").font(.callout).foregroundStyle(.secondary)
                } else {
                    appList
                }
            }
        }
    }

    @ViewBuilder private var appList: some View {
        let w = app.wheel
        if w.list.isEmpty {
            Text(w.config.scope == .except
                 ? String(localized: "The list is empty, so the wheel is corrected in every app. Add the apps that should keep macOS's own scrolling.")
                 : String(localized: "The list is empty, so nothing is corrected yet. Add the apps where the wheel should be corrected."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(w.list) { a in
            HStack(spacing: 10) {
                AppIconView(path: a.key, size: 26)
                Text(a.name).lineLimit(1)
                Spacer()
                Button { w.remove(a) } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove from list")
            }
        }
        Menu {
            ForEach(w.addable()) { a in
                Button { w.add(a) } label: {
                    Label { Text(a.name) } icon: { Image(nsImage: Self.menuIcon(a.key)) }
                }
            }
            Divider()
            Button("Choose Another App…") { w.chooseFromDisk() }
        } label: { Label("Add app", systemImage: "plus.circle.fill") }
            .menuStyle(.borderlessButton).fixedSize()
    }

    private static func menuIcon(_ path: String) -> NSImage {
        let i = IconCache.shared.icon(forPath: path).copy() as? NSImage ?? NSImage()
        i.size = NSSize(width: 16, height: 16)
        return i
    }

    private var stepCard: some View {
        let w = app.wheel
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "One notch moves"), symbol: "arrow.up.and.down", tint: .orange)
                SegPicker(Binding(get: { w.config.step }, set: { v in w.update { $0.step = v } }),
                          [1, 2, 3, 5, 8].map { n in (n, n == 1 ? String(localized: "1 line") : String(localized: "\(n) lines")) })
                Text("Games need 1: one notch, one item. On long web pages 1 line is slow; choose more, or leave your browser out above.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tryCard: some View {
        let w = app.wheel
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Try it"), symbol: "hand.draw.fill", tint: .green,
                           subtitle: String(localized: "Turn the wheel slowly over this window")) {
                    if w.seen > 0 {
                        Text("\(w.seen) notches").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if !w.active {
                    Text(w.config.enabled ? String(localized: "Not working yet: the permission is missing.") : String(localized: "Off: macOS's own scrolling is used."))
                        .font(.callout).foregroundStyle(.secondary)
                } else if let n = w.last {
                    HStack(spacing: 16) {
                        value(String(localized: "macOS made of it"), n.received, .secondary)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        value(String(localized: "The app got"), n.sent, n.corrected ? .green : .secondary)
                        Spacer()
                        if !n.corrected { Text("Lighthouse is left alone by your choice above.").font(.caption).foregroundStyle(.secondary) }
                    }
                } else {
                    Text("Waiting for the wheel. A trackpad or Magic Mouse is never changed, so nothing shows for them.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func value(_ title: String, _ v: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("\(abs(v).formatted(.number.precision(.fractionLength(0...1)))) lines").font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(color)
        }
    }

    private var infoCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "How does it work?"), symbol: "info.circle.fill", tint: .gray)
                Text("macOS speeds the wheel up and slows it down: one slow notch reaches an app as a tenth of a line, a fast one as several lines. Games such as Minecraft wait for a whole line, so a slow notch does nothing and a fast one skips items. This module sends every notch as the same whole step.")
                Text("It needs macOS's Accessibility permission to change scrolling. Lighthouse receives only wheel movements this way: no keys, clicks or pointer movement. When Lighthouse quits, macOS's own scrolling is back.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
