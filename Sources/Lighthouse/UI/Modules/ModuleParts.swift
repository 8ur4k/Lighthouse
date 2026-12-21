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

/// What the user asked to remove: official modules (by id) and script modules (by id); `all` = every module.
struct RemovalRequest: Identifiable {
    let id = UUID()
    var official: [LHModule] = []
    var scripts: [String] = []
    var all = false
}

/// Removing one module, several or all of them. Everything they left goes (services no other module needs,
/// permissions, settings, caches, logs). Only what they recorded or saved (their vault) is asked about, each place
/// ticked by default; a module that saved nothing is removed after a plain confirmation.
struct RemoveModulesSheet: View {
    private var app: AppModel { AppModel.shared }
    let request: RemovalRequest
    @Environment(\.dismiss) private var dismiss
    @ViewState private var vault: [ModuleVaultItem]?
    @ViewState private var keep: Set<String> = []

    var body: some View {
        let plan = app.removalPlan(request.official)
        let scripts = request.scripts.compactMap { app.userModules.module($0) }
        let total = plan.modules.count + scripts.count
        VStack(alignment: .leading, spacing: 16) {
            header(plan, scripts, total)
            VStack(alignment: .leading, spacing: 9) {
                let extra = plan.modules.filter { !request.official.contains($0) }
                if !extra.isEmpty && !request.all {
                    info("link", .orange, String(localized: "These need it and are removed with it: \(extra.map(\.title).joined(separator: ", "))."))
                }
                info("stop.circle.fill", .secondary, total == 1
                     ? String(localized: "It stops at once and disappears from the sidebar, Overview and the Assistant's tools.")
                     : String(localized: "They stop at once and disappear from the sidebar, Overview and the Assistant's tools."))
                ForEach(plan.released.filter { $0.kind == .service }, id: \.self) { c in info(c.symbol, .orange, releaseText(c)) }
                let perms = plan.released.filter { $0.kind == .permission && !$0.belongsToService && $0 != .fullDiskAccess }
                if !perms.isEmpty {
                    info("hand.raised.fill", .orange, String(localized: "No module uses these any more, so they are taken back from Lighthouse (asked again if a module needs them later): \(perms.map(\.title).joined(separator: ", "))."))
                }
                if plan.released.contains(.fullDiskAccess) {
                    info("externaldrive.fill.badge.checkmark", .secondary, String(localized: "Full Disk Access stays with Lighthouse: macOS does not let an app ask for it again, so a module added later can use it at once. You can turn it off in Modules › Permissions."))
                }
                let withService = plan.released.filter(\.belongsToService)
                if !withService.isEmpty {
                    info("person.badge.minus", .secondary, String(localized: "These go away with their service: \(withService.map(\.title).joined(separator: ", "))."))
                }
                info("trash.fill", .secondary, total == 1
                     ? String(localized: "Its settings, caches and logs are deleted too: nothing is left behind.")
                     : String(localized: "Their settings, caches and logs are deleted too: nothing is left behind."))
                ForEach(scripts.filter(\.isDev)) { m in
                    info("hammer.fill", .orange, String(localized: "The development folder of \(m.name) is yours and is not touched."))
                }
                ForEach(scripts.filter { $0.manifest?.perms.native == true }) { m in
                    info("cpu", .orange, String(localized: "\(m.name) has its own program: Lighthouse only knows what it wrote into its data folder."))
                }
            }
            vaultPart
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(total == 1 ? String(localized: "Remove") : String(localized: "Remove \(total) Modules"), role: .destructive) {
                    let k = keep, s = scripts
                    dismiss()
                    Task { await app.removeModules(plan, scripts: s, keep: k) }
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .keyboardShortcut(.defaultAction)
                .disabled(vault == nil || total == 0)
            }
        }
        .padding(24)
        .frame(width: 580)
        .task {
            let keys = plan.modules.map(\.section.rawValue) + scripts.map { "module:" + $0.id }
            let v = await app.vault(of: keys)
            withAnimation(.snappy) { vault = v }
        }
    }

    @ViewBuilder private func header(_ plan: ModuleRemovalPlan, _ scripts: [UserModule], _ total: Int) -> some View {
        let glyphs: [(String, Color)] = plan.modules.map { ($0.symbol, $0.tint) } + scripts.map { ($0.symbol, $0.manifest?.tint ?? .wtAccent) }
        VStack(alignment: .leading, spacing: 12) {
            if total > 1 {
                HStack(spacing: -8) {
                    ForEach(Array(glyphs.prefix(12).enumerated()), id: \.offset) { _, g in ModuleGlyph(symbol: g.0, tint: g.1, size: 34) }
                }
            }
            HStack(spacing: 12) {
                if total == 1, let g = glyphs.first { ModuleGlyph(symbol: g.0, tint: g.1, size: 42) }
                Text(request.all ? String(localized: "Remove all modules?")
                     : total == 1 ? String(localized: "Remove \(plan.modules.first?.title ?? scripts.first?.name ?? "")?")
                     : String(localized: "Remove \(total) modules?"))
                    .font(.title2.weight(.bold))
            }
        }
    }

    @ViewBuilder private var vaultPart: some View {
        if let vault {
            if vault.isEmpty {
                Label(String(localized: "Nothing recorded or saved: everything goes, there is nothing to ask."), systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What they recorded or saved").font(.headline)
                    Text("Ticked ones go to the Trash with the module. Untick what you want to keep: it stays where it is.")
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(vault.enumerated()), id: \.element.id) { i, v in
                                vaultRow(v)
                                if i < vault.count - 1 { Divider().padding(.leading, 64) }
                            }
                        }
                    }
                    .frame(maxHeight: 280)
                    .fixedSize(horizontal: false, vertical: vault.count <= 4)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking what they recorded or saved…").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func vaultRow(_ v: ModuleVaultItem) -> some View {
        let on = Binding(get: { !keep.contains(v.id) }, set: { if $0 { keep.remove(v.id) } else { keep.insert(v.id) } })
        return HStack(spacing: 12) {
            Toggle("", isOn: on).toggleStyle(.checkbox).labelsHidden()
            ModuleGlyph(symbol: v.place.symbol, tint: on.wrappedValue ? .red : .gray, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(v.place.title).font(.callout.weight(.semibold))
                Text([v.place.ownerTitle, v.countText, v.size > 0 ? Fmt.bytes(v.size) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(on.wrappedValue ? String(localized: "Goes") : String(localized: "Stays"))
                .font(.caption.weight(.semibold)).foregroundStyle(on.wrappedValue ? Color.red : Color.green)
            if let u = v.revealURL {
                Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture { on.wrappedValue.toggle() }
    }

    private func releaseText(_ c: ModuleCapability) -> String {
        switch c {
        case .helper: return String(localized: "The helper service is no longer needed and is removed with everything it changed (asks for your Mac password).")
        case .dpiService: return String(localized: "The DPI service is no longer needed and is removed (asks for your Mac password).")
        default: break
        }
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

/// A module's vault on its page: what it recorded or saved, or that it keeps nothing.
struct ModuleVaultSection: View {
    private var app: AppModel { AppModel.shared }
    let key: String
    @ViewState private var items: [ModuleVaultItem]?

    var body: some View {
        let places = ModuleFootprint.places(key: key)
        Group {
            if places.isEmpty {
                Label("It works without recording or saving anything: removing it asks nothing.", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let items {
                if items.isEmpty {
                    Label("Nothing recorded or saved yet.", systemImage: "tray").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { v in
                            HStack(spacing: 10) {
                                ModuleGlyph(symbol: v.place.symbol, tint: .gray, size: 26)
                                Text(v.place.title).font(.callout.weight(.semibold))
                                Text([v.countText, v.size > 0 ? Fmt.bytes(v.size) : nil].compactMap { $0 }.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(.secondary)
                                if let u = v.revealURL {
                                    Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Image(systemName: "magnifyingglass") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
                                }
                            }
                        }
                        Text("When the module is removed you choose which of these to keep.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: key) { items = await app.vault(of: [key]) }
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
