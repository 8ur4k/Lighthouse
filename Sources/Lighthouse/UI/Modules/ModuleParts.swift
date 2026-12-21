import SwiftUI
import AppKit

/// Pieces shared by the Modules screen, the sidebar and the sections: icons, permission tags, the removal sheet and
/// the page of a section whose module is not installed.

/// A module's icon: its symbol on a rounded, gradient tile (official, community and own modules alike).
struct ModuleGlyph: View {
    var symbol: String
    var tint: Color
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.12), tint.mix(with: .black, by: 0.18)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
        }
        .frame(width: size, height: size)
        .shadow(color: tint.opacity(0.28), radius: size * 0.12, y: size * 0.05)
    }
}

struct ModuleIcon: View {
    var module: LHModule
    var size: CGFloat
    var body: some View { ModuleGlyph(symbol: module.symbol, tint: module.tint, size: size) }
}

/// The module's needs as tags: green = Lighthouse already has it (nothing is asked again), grey = asked when the
/// module is added, blue = only information.
struct ModuleTags: View {
    private var app: AppModel { AppModel.shared }
    var module: LHModule
    /// On an installed module a grey tag asks for the permission.
    var interactive: Bool

    var body: some View {
        if module.needs.isEmpty {
            Label("Needs no permission", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(module.needs, id: \.self) { n in
                    CapabilityTag(need: n, state: app.capabilityState(n.capability), interactive: interactive)
                }
            }
        }
    }
}

struct CapabilityTag: View {
    private var app: AppModel { AppModel.shared }
    var need: ModuleNeed
    var state: CapabilityState
    var interactive: Bool
    @ViewState private var hover = false

    var body: some View {
        let c = need.capability
        let color: Color = switch state {
        case .granted: .green
        case .missing: .secondary
        case .info: .blue
        }
        let clickable = interactive && state == .missing
        Button { if clickable { app.grant(c) } } label: {
            HStack(spacing: 3) {
                Text("#").fontWeight(.bold).opacity(0.7)
                Text(c.title)
                if need.optional { Text("(optional)").opacity(0.7) }
                if clickable { Image(systemName: "arrow.right.circle.fill").font(.system(size: 9)) }
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 3.5)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(hover && clickable ? 0.26 : 0.14)))
            .overlay(Capsule().strokeBorder(color.opacity(state == .missing ? 0.35 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tooltip)
    }

    private var tooltip: String {
        let c = need.capability
        var t = c.explanation
        switch state {
        case .granted: t += "\n" + String(localized: "Lighthouse already has it: nothing is asked again.")
        case .missing: t += "\n" + (interactive ? String(localized: "Not given yet: click to give it.") : String(localized: "Asked when you add this module."))
        case .info: break
        }
        let users = app.modulesUsing(c).filter { $0.needs.contains(need) || $0.needs.contains { $0.capability == c } }
        if !users.isEmpty { t += "\n" + String(localized: "Used by: \(users.map(\.title).joined(separator: ", "))") }
        return t
    }
}

// MARK: - Removal

struct RemoveModuleSheet: View {
    private var app: AppModel { AppModel.shared }
    var plan: ModuleRemovalPlan
    @Environment(\.dismiss) private var dismiss
    @ViewState private var removeHelper = true
    @ViewState private var trashClips = false

    var body: some View {
        let first = plan.modules.first
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let first { ModuleIcon(module: first, size: 40) }
                Text(plan.modules.count == 1 ? String(localized: "Remove \(first?.title ?? "")?")
                     : String(localized: "Remove \(plan.modules.count) modules?"))
                    .font(.title2.weight(.bold))
            }
            if plan.modules.count > 1 {
                info("link", .orange, String(localized: "These need it and are removed with it: \(plan.modules.dropFirst().map(\.title).joined(separator: ", "))."))
            }
            info("stop.circle.fill", .secondary, String(localized: "It stops at once and disappears from the sidebar, Overview and the Assistant's tools."))
            ForEach(plan.released, id: \.self) { c in
                info(c.symbol, .orange, releaseText(c))
            }
            if plan.removesHelper && app.helper.isInstalled {
                Toggle("Also remove the helper service (asks for your Mac password)", isOn: $removeHelper)
            }
            if plan.removesReplay {
                Toggle("Move the saved clips to the Trash", isOn: $trashClips)
            }
            info("tray.full.fill", .secondary, String(localized: "Its settings and data are kept: added back, it continues where it left off."))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive) {
                    let p = plan, h = removeHelper, t = trashClips
                    dismiss()
                    Task { await app.removeModules(p, removeHelper: h, trashClips: t) }
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func releaseText(_ c: ModuleCapability) -> String {
        switch c.kind {
        case .service: return String(localized: "\(c.title) is no longer used by any module and is removed.")
        default:
            return c.belongsToService
                ? String(localized: "\(c.title) goes away with its service.")
                : String(localized: "No module uses \(c.title) any more: it is taken back from Lighthouse too, and asked again if a module needs it later.")
        }
    }

    private func info(_ symbol: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - A section whose module is not installed

/// Shown when a removed module's section is opened (a notification, a menu, an old link).
struct ModuleMissingView: View {
    private var app: AppModel { AppModel.shared }
    var module: LHModule

    var body: some View {
        VStack(spacing: 16) {
            ModuleIcon(module: module, size: 72)
            Text(String(localized: "\(module.title) is not installed")).font(.title.weight(.bold))
            Text(module.summary).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
            ModuleTags(module: module, interactive: false).frame(maxWidth: 420)
            Button {
                app.addModule(module)
            } label: {
                Label("Add Module", systemImage: "plus").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
