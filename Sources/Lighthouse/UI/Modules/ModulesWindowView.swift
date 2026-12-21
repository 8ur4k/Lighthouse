import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Modules window: create / install area, the permission wallet (what Lighthouse holds and which modules use it),
/// installed modules, official modules and the community library.
struct ModulesWindowView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var removal: ModuleRemovalPlan?
    @ViewState private var creating = false
    @ViewState private var studio = false
    @ViewState private var candidate: UserModuleStore.Candidate?
    @ViewState private var installError: String?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                CreateModuleStrip(create: { creating = true }, install: pickInstall, connect: { studio = true })
                if let installError {
                    Label(installError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
                PermissionWallet()
                if !app.userModules.modules.isEmpty {
                    section(String(localized: "Your Modules"), symbol: "person.crop.square.fill", tint: .orange,
                            subtitle: String(localized: "Made by you or installed from a file.")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                            ForEach(app.userModules.modules) { m in UserModuleCard(module: m) }
                        }
                    }
                }
                if !app.registry.installed.isEmpty {
                    section(String(localized: "Installed"), symbol: "checkmark.seal.fill", tint: .green,
                            subtitle: String(localized: "Running now. Removing one gives back what only it used.")) {
                        grid(app.registry.installedOrdered)
                    }
                }
                section(String(localized: "Official Modules"), symbol: "seal.fill", tint: .wtAccent,
                        subtitle: String(localized: "Made and kept up to date by Lighthouse.")) {
                    if app.registry.notInstalled.isEmpty {
                        Text("Every official module is installed.").font(.callout).foregroundStyle(.secondary)
                    } else {
                        grid(app.registry.notInstalled)
                    }
                }
                section(String(localized: "Community Modules"), symbol: "person.3.fill", tint: .purple,
                        subtitle: String(localized: "Shared by other people, open source.")) {
                    CommunityLibraryView(add: addFromLibrary)
                }
                .id("community")
            }
            .padding(28)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: DemoCaption.shared.modulesScroll) { _, a in if let a { proxy.scrollTo(a, anchor: .top) } }
        }
        .scrollContentBackground(.hidden)
        .background(ModulesBackdrop())
        .frame(minWidth: 760, minHeight: 560)
        .sheet(item: $removal) { plan in RemoveModuleSheet(plan: plan) }
        .sheet(isPresented: $creating) { CreateModuleSheet() }
        .sheet(isPresented: $studio) { StudioSheet() }
        .onChange(of: DemoCaption.shared.studioRequest) { _, _ in studio = true }
        .sheet(item: $candidate) { c in InstallReviewSheet(candidate: c) }
        .onChange(of: DemoCaption.shared.moduleInstall) { _, p in if let p { review(URL(fileURLWithPath: p)) } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { review(url) } }
            }
            return true
        }
        .onAppear {
            app.permissions.refresh()
            Task { await app.userModules.library.refresh() }
        }
        .onReceive(timer) { _ in if !WT.isDemo { app.permissions.refresh() } }
        .environment(\.removeModule) { m in removal = app.removalPlan(m) }
    }

    private func pickInstall() {
        if let url = ModuleInstallPicker.pick() { review(url) }
    }

    private func review(_ url: URL, source: String? = nil, expected: LibraryEntry? = nil) {
        switch app.userModules.inspect(url) {
        case .success(var c):
            if let e = expected, c.manifest.id != e.id || c.manifest.version != e.version {
                installError = String(localized: "The library file is not the module it claims to be; it was not used.")
                return
            }
            c.source = source
            installError = nil
            candidate = c
        case .failure(let p): installError = p.message
        }
    }

    /// Downloads a library module (checksum checked) and opens the usual review sheet.
    private func addFromLibrary(_ e: LibraryEntry) {
        if WT.isDemo { installError = String(localized: "Demo mode downloads nothing."); return }
        Task {
            do {
                let url = try await app.userModules.library.download(e)
                review(url, source: "library", expected: e)
            } catch {
                installError = error.localizedDescription
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.wtAccent.gradient).frame(width: 52, height: 52)
                Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Modules").font(.largeTitle.weight(.bold))
                Text("Lighthouse does only what you add. Permissions are given to Lighthouse once and shared by every module that needs them.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func grid(_ modules: [LHModule]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
            ForEach(modules) { m in ModuleCard(module: m) }
        }
    }

    private func section<C: View>(_ title: String, symbol: String, tint: Color, subtitle: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.title2.weight(.bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            content()
        }
    }
}

private struct ModulesBackdrop: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [Color.wtAccent.opacity(0.10), .clear], center: .topLeading, startRadius: 10, endRadius: 800)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Removal through the environment (cards open the window's sheet)

private struct RemoveModuleKey: EnvironmentKey {
    static let defaultValue: @MainActor (LHModule) -> Void = { _ in }
}

extension EnvironmentValues {
    var removeModule: @MainActor (LHModule) -> Void {
        get { self[RemoveModuleKey.self] }
        set { self[RemoveModuleKey.self] = newValue }
    }
}

// MARK: - Create / install

private struct CreateModuleStrip: View {
    var create: () -> Void
    var install: () -> Void
    var connect: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            CreateTile(symbol: "hammer.fill", tint: .orange, title: String(localized: "Create a Module"),
                       text: String(localized: "From a ready template with its guide, by hand or with an AI agent."), action: create)
            CreateTile(symbol: "square.and.arrow.down.fill", tint: .blue, title: String(localized: "Install from a File"),
                       text: String(localized: "A .lhmodule file or a module folder; you see what it may use before it is added. You can also drop it here."), action: install)
            CreateTile(symbol: "sparkles", tint: .pink, title: String(localized: "Connect an AI"),
                       text: String(localized: "Claude writes, tests and looks at your module through Lighthouse's MCP."), action: connect)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CreateTile: View {
    var symbol: String
    var tint: Color
    var title: String
    var text: String
    var action: (() -> Void)? = nil
    @ViewState private var hover = false
    var body: some View {
        Button { action?() } label: { tile }
            .buttonStyle(.plain)
            .disabled(action == nil)
            .onHover { hover = $0 && action != nil }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.gradient).frame(width: 32, height: 32)
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                }
                Spacer()
                if action == nil { Pill(text: String(localized: "Coming soon"), color: .secondary) }
                else { Image(systemName: "arrow.right.circle.fill").foregroundStyle(tint).font(.title3) }
            }
            Text(title).font(.headline)
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(hover ? tint.opacity(0.6) : Color.cardStroke))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(action == nil ? 0.75 : 1)
    }
}

struct ComingSoonCard: View {
    var symbol: String
    var tint: Color
    var title: String
    var text: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title).foregroundStyle(tint).frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.cardStroke, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

// MARK: - Permission wallet

/// Everything Lighthouse holds for its modules, each with the modules that use it; and what it still holds although
/// no module needs it any more, with a way to give it back.
private struct PermissionWallet: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var releasing: Set<ModuleCapability> = []

    var body: some View {
        let used = ModuleCapability.allCases.filter { $0.kind != .info && !app.modulesUsing($0).isEmpty }
        let unused = app.unusedCapabilities
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Permission Wallet"), symbol: "wallet.bifold.fill", tint: .green,
                           subtitle: String(localized: "Given to Lighthouse once, shared by the modules that need it."))
                if used.isEmpty && unused.isEmpty {
                    Text("Nothing is given yet. A module asks for what it needs when you add it.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    FlowLayout(spacing: 8) {
                        ForEach(used) { c in WalletChip(capability: c) }
                    }
                }
                if !unused.isEmpty {
                    Divider().opacity(0.4)
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Held but not used by any module", systemImage: "exclamationmark.circle.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                        ForEach(unused) { c in
                            HStack(spacing: 10) {
                                Image(systemName: c.symbol).foregroundStyle(.orange).frame(width: 20)
                                Text(c.title).font(.callout)
                                Spacer()
                                if c.kind == .permission {
                                    Button("Open Settings") { app.openPermissionSettings(c) }.controlSize(.small)
                                }
                                Button(releasing.contains(c) ? String(localized: "Giving back…") : String(localized: "Give Back")) {
                                    releasing.insert(c)
                                    Task {
                                        await app.releasePermission(c)
                                        releasing.remove(c)
                                    }
                                }
                                .controlSize(.small)
                                .disabled(releasing.contains(c))
                            }
                        }
                        Text("macOS may not let an app give back Full Disk Access by itself; then turn it off in System Settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct WalletChip: View {
    private var app: AppModel { AppModel.shared }
    var capability: ModuleCapability
    @ViewState private var hover = false

    var body: some View {
        let state = app.capabilityState(capability)
        let users = app.modulesUsing(capability)
        let color: Color = state == .granted ? .green : .secondary
        Button { if state == .missing { app.grant(capability) } } label: {
            HStack(spacing: 8) {
                Image(systemName: capability.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(capability.title).font(.callout.weight(.semibold))
                    Text(users.map(\.title).joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if state == .missing {
                    Text("Grant").font(.caption.weight(.semibold)).foregroundStyle(Color.wtAccent)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(hover ? 0.20 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(color.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(capability.explanation)
    }
}

// MARK: - Cards and tags

struct ModuleCard: View {
    private var app: AppModel { AppModel.shared }
    var module: LHModule
    @Environment(\.removeModule) private var removeModule
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hover = false

    var body: some View {
        let installed = app.isInstalled(module)
        let removing = app.registry.removing.contains(module)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ModuleIcon(module: module, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(module.title).font(.headline)
                    HStack(spacing: 5) {
                        Pill(text: String(localized: "Official"), color: .wtAccent, symbol: "checkmark.seal.fill")
                        if installed { Pill(text: String(localized: "Installed"), color: .green) }
                    }
                }
                Spacer(minLength: 0)
            }
            Text(module.summary).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !module.requires.isEmpty {
                Label(String(localized: "Needs: \(module.requires.map(\.title).joined(separator: ", "))"), systemImage: "link")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ModuleTags(module: module, interactive: installed)
            Spacer(minLength: 0)
            HStack {
                if installed {
                    Button("Open") {
                        app.section = module.section
                        openWindow(id: "main")
                        NSApp.activate()
                    }
                    Spacer()
                    if removing {
                        ProgressView().controlSize(.small)
                        Text("Removing…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("Remove", role: .destructive) { removeModule(module) }
                    }
                } else {
                    Spacer()
                    Button {
                        app.addModule(module)
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.cardFill.opacity(hover ? 1.6 : 1)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(installed ? module.tint.opacity(0.35) : Color.cardStroke))
        .onHover { hover = $0 }
    }
}

struct ModuleIcon: View {
    var module: LHModule
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(module.tint.gradient).frame(width: size, height: size)
            Image(systemName: module.symbol).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
        }
    }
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
