import SwiftUI
import AppKit

/// A Settings tab's toolbar item; with `marked`, the icon turns orange and carries a dot (an update waits inside).
/// The toolbar draws tab images as templates, so the marked one is a non-template image of our own.
struct SettingsTabIcon: View {
    let title: LocalizedStringKey
    let symbol: String
    let marked: Bool

    var body: some View {
        if marked, let img = Self.markedImage(symbol) {
            Label { Text(title) } icon: { Image(nsImage: img) }
        } else {
            Label(title, systemImage: symbol)
        }
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func markedImage(_ symbol: String) -> NSImage? {
        if let c = cache[symbol] { return c }
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
            .applying(.init(paletteColors: [.systemOrange]))
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
        let size = NSSize(width: base.size.width + 6, height: base.size.height + 4)
        let img = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(x: 3, y: 2, width: base.size.width, height: base.size.height))
            let d: CGFloat = 8
            let dot = NSRect(x: size.width - d, y: size.height - d, width: d, height: d)
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        img.isTemplate = false
        cache[symbol] = img
        return img
    }
}

/// The orange background of an update card.
struct UpdateHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.orange.opacity(0.14))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.55), lineWidth: 1))
    }
}

/// Top of Settings › Updates: the app update that is ready, with its notes and the install button.
struct AppUpdateBanner: View {
    private var app: AppModel { AppModel.shared }
    let release: UpdateManager.Release

    var body: some View {
        let u = app.updater
        HStack(alignment: .top, spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 30)).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(release.isTest ? String(localized: "Test build \(String(release.build)) is ready")
                                        : String(localized: "Watchtower \(release.version) is ready"))
                        .font(.title3.weight(.semibold))
                    Text("You have \(UpdateManager.currentVersion) (\(String(UpdateManager.currentBuild))). Watchtower restarts to install it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(release.shownNotes, id: \.self) { n in
                        Text("• " + n).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    OpenChangesButton(url: release.pageURL).buttonStyle(.link).font(.caption).padding(.top, 2)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    switch u.state {
                    case .downloading(let p):
                        ProgressView(value: p).frame(width: 120)
                        Text("Downloading \(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
                    case .verifying, .installing:
                        ProgressView().controlSize(.small)
                    default:
                        Button("Update and Restart") { u.install() }
                            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.large)
                            .disabled(app.modules.anyBusy)
                    }
                }
            }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UpdateHighlight())
    }
}

/// Top of Settings › Updates and › Modules: module updates waiting, installed together with one button.
struct ModuleUpdatesBanner: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let mu = app.modules
        let mods = mu.pending
        HStack(alignment: .top, spacing: 14) {
                Image(systemName: "shippingbox.circle.fill")
                    .font(.system(size: 30)).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mods.count == 1 ? String(localized: "A module update is ready")
                                         : String(localized: "\(mods.count) module updates are ready"))
                        .font(.title3.weight(.semibold))
                    ForEach(mods) { m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.title).font(.callout.weight(.semibold))
                            Text(m.notes).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if mods.contains(where: { $0 != .replay }) {
                        Text("Your Mac password is asked once.").font(.caption).foregroundStyle(.secondary)
                    }
                    OpenChangesButton(url: app.updater.currentPageURL).buttonStyle(.link).font(.caption).padding(.top, 2)
                }
                Spacer(minLength: 8)
                if mu.running {
                    ProgressView().controlSize(.small)
                } else {
                    Button(mods.count == 1 ? "Update" : "Update All") { mu.installAll() }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.large)
                        .disabled(mu.anyBusy || mu.appUpdateBusy)
                }
            }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UpdateHighlight())
    }
}

/// The update cards above a Settings tab's form, so they are the first thing seen (a form row cannot be coloured).
struct SettingsUpdateCards: View {
    private var app: AppModel { AppModel.shared }
    var showsAppUpdate = true

    var body: some View {
        let rel = showsAppUpdate ? app.updater.available : nil
        let mods = !app.modules.pending.isEmpty
        if rel != nil || mods {
            VStack(spacing: 10) {
                if let rel { AppUpdateBanner(release: rel) }
                if mods { ModuleUpdatesBanner() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
    }
}
