import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - State

/// State of the Modules screen (in the main window; it owns the sidebar while open) and the sheets it, the sidebar
/// and the sections open: adding from a file or the library, removing, creating, the Studio.
@MainActor
@Observable
final class ModulesUI {
    enum Page: Hashable { case discover, installed, category(ModuleKind), create, permissions }
    var page: Page = .discover
    /// A module's own page over the current page.
    var detail: StoreItem?
    var query = ""
    var removal: RemovalRequest?
    /// The sidebar's open right-click menu ("h:<category>" or "i:<item key>").
    var sidebarMenu: String?
    var creating = false
    var studio = false
    var candidate: UserModuleStore.Candidate?
    var notice: String?

    var pageTitle: String {
        switch page {
        case .discover: return String(localized: "Discover")
        case .installed: return String(localized: "Installed")
        case .category(let k): return k.title
        case .create: return String(localized: "Make Your Own")
        case .permissions: return String(localized: "Permissions")
        }
    }

    /// Right click → Remove Module in the sidebar (official modules: the removal sheet with what goes with them).
    func requestRemoval(_ key: String) {
        if key.hasPrefix("module:") {
            removal = RemovalRequest(scripts: [String(key.dropFirst(7))])
        } else if let s = AppSection(rawValue: key), let m = LHModule(section: s) {
            removal = RemovalRequest(official: [m])
        }
    }

    /// Installed › Remove All Modules.
    func requestRemoveAll() {
        let app = AppModel.shared
        removal = RemovalRequest(official: app.registry.installedOrdered, scripts: app.userModules.modules.map(\.id), all: true)
    }

    func pickInstall() {
        if let url = ModuleInstallPicker.pick() { review(url) }
    }

    func review(_ url: URL, source: String? = nil, expected: LibraryEntry? = nil) {
        switch AppModel.shared.userModules.inspect(url) {
        case .success(var c):
            if let e = expected, c.manifest.id != e.id || c.manifest.version != e.version {
                notice = String(localized: "The library file is not the module it claims to be; it was not used.")
                return
            }
            c.source = source
            notice = nil
            candidate = c
        case .failure(let p): notice = p.message
        }
    }

    /// Downloads a library module (checksum checked) and opens the usual review sheet.
    func addFromLibrary(_ e: LibraryEntry) {
        if WT.isDemo { notice = String(localized: "Demo mode downloads nothing."); return }
        Task {
            do {
                let url = try await AppModel.shared.userModules.library.download(e)
                review(url, source: "library", expected: e)
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

/// A module listed in the Modules screen: official, or a script module (from the library, a file or a folder).
enum StoreItem: Hashable {
    case official(LHModule)
    case script(String)
}

struct StoreEntry: Identifiable {
    enum Origin { case official, community, file, development }
    var item: StoreItem
    var id: String
    var name: String
    var summary: String
    var symbol: String
    var tint: Color
    var kind: ModuleKind
    var origin: Origin
    var author: String?
    /// GitHub username of a community module's publisher (clicking it opens the profile).
    var publisher: String?
    var version: String?
    var size: Int64?
    var official: LHModule?
    var library: LibraryEntry?
    var module: UserModule?
    var installed: Bool
    var update: Bool

    var originTitle: String {
        switch origin {
        case .official: return "Lighthouse"
        case .community: return publisher.map { String(localized: "Community · \($0)") } ?? String(localized: "Community")
        case .file: return author ?? String(localized: "From a file")
        case .development: return String(localized: "Your development folder")
        }
    }

    var originSymbol: String {
        switch origin {
        case .official: return "checkmark.seal.fill"
        case .community: return "person.2.fill"
        case .file: return "doc.fill"
        case .development: return "hammer.fill"
        }
    }

    var publisherURL: URL? { origin == .community ? publisher.flatMap(ModuleLibrary.profileURL) : nil }

    /// What "Made by" says: Lighthouse, the GitHub publisher, or the name a file gives.
    var maker: String {
        switch origin {
        case .official: return "Lighthouse"
        case .community: return publisher ?? "—"
        default: return author ?? "—"
        }
    }

    func matches(_ q: String) -> Bool {
        q.isEmpty || [name, summary, author ?? "", publisher ?? "", kind.title].contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

extension AppModel {
    /// Every module the Modules screen knows: the official ones, the library's, and script modules added otherwise.
    var storeEntries: [StoreEntry] {
        var out: [StoreEntry] = LHModule.ordered.map { m in
            StoreEntry(item: .official(m), id: m.rawValue, name: m.title, summary: m.summary, symbol: m.symbol, tint: m.tint,
                       kind: m.kind, origin: .official, official: m, installed: isInstalled(m), update: false)
        }
        let lib = userModules.library
        var seen = Set<String>()
        for e in lib.entries {
            let m = userModules.module(e.id)
            let newer = m?.manifest.map { ModuleManifest.compare(e.version, $0.version) == .orderedDescending } ?? false
            seen.insert(e.id)
            out.append(StoreEntry(item: .script(e.id), id: e.id, name: e.name, summary: e.description ?? "",
                                  symbol: Self.symbol(e.icon), tint: ModuleColor.named(e.color), kind: m?.kind ?? e.kind,
                                  origin: m?.isDev == true ? .development : .community,
                                  author: ModuleManifest.claimsLighthouse(e.author) ? nil : e.author,
                                  publisher: e.githubUser, version: m?.manifest?.version ?? e.version,
                                  size: e.size, library: e, module: m, installed: m != nil, update: newer && m?.isDev == false))
        }
        for m in userModules.modules where !seen.contains(m.id) {
            out.append(StoreEntry(item: .script(m.id), id: m.id, name: m.name, summary: m.manifest?.description ?? m.problem ?? "",
                                  symbol: m.symbol, tint: m.manifest?.tint ?? .wtAccent, kind: m.kind,
                                  origin: m.isDev ? .development : (m.source == "library" ? .community : .file),
                                  author: ModuleManifest.claimsLighthouse(m.manifest?.author) ? nil : m.manifest?.author,
                                  publisher: m.source == "library" ? ModuleLibrary.githubUser(fromID: m.id) : nil,
                                  version: m.manifest?.version, module: m, installed: true, update: false))
        }
        return out
    }

    func storeEntry(_ item: StoreItem) -> StoreEntry? {
        storeEntries.first { $0.item == item }
    }

    private static func symbol(_ icon: String?) -> String {
        icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "puzzlepiece.fill"
    }
}

// MARK: - The screen

struct ModulesStoreView: View {
    private var app: AppModel { AppModel.shared }
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        @Bindable var ui = app.modulesUI
        ZStack {
            if let d = ui.detail, let e = app.storeEntry(d) {
                ModuleDetailPage(entry: e)
                    .id(e.id)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                StorePage()
                    .id(ui.query.isEmpty ? String(describing: ui.page) : "search")
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .animation(.smooth(duration: 0.3), value: ui.detail)
        .animation(.smooth(duration: 0.25), value: ui.page)
        .searchable(text: $ui.query, placement: .toolbar, prompt: Text("Search modules"))
        .onChange(of: ui.query) { _, q in if !q.isEmpty { ui.detail = nil } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { AppModel.shared.modulesUI.review(url) } }
            }
            return true
        }
        .onAppear {
            app.permissions.refresh()
            Task { await app.userModules.library.refresh() }
        }
        .onReceive(timer) { _ in if !WT.isDemo && ui.page == .permissions { app.permissions.refresh() } }
    }
}

/// One page of the screen, or search results.
private struct StorePage: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let ui = app.modulesUI
        let all = app.storeEntries
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let n = ui.notice { NoticeLine(text: n) }
                if !ui.query.isEmpty {
                    let found = all.filter { $0.matches(ui.query) }
                    PageTitle(title: String(localized: "Results for “\(ui.query)”"),
                              subtitle: found.isEmpty ? String(localized: "No module matches.") : String(localized: "\(found.count) modules"))
                    EntryGrid(entries: found)
                } else {
                    switch ui.page {
                    case .discover: discover(all)
                    case .installed: installed(all)
                    case .category(let k): category(k, all)
                    case .create: CreatePage(entries: all.filter { $0.origin == .development || $0.origin == .file })
                    case .permissions: PermissionsPage()
                    }
                }
            }
            .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 40)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private func discover(_ all: [StoreEntry]) -> some View {
        DiscoverHero(entries: all)
        ForEach(ModuleKind.allCases) { k in
            let list = all.filter { $0.kind == k }.sorted { !$0.installed && $1.installed }
            if !list.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLine(title: k.title, subtitle: k.blurb, more: list.count > 6 ? String(localized: "See All") : nil) {
                        app.modulesUI.page = .category(k)
                    }
                    EntryGrid(entries: Array(list.prefix(6)))
                }
            }
        }
        LibraryFooter()
    }

    @ViewBuilder private func installed(_ all: [StoreEntry]) -> some View {
        let list = all.filter(\.installed)
        HStack(alignment: .top, spacing: 16) {
            PageTitle(title: String(localized: "Installed"),
                      subtitle: list.isEmpty ? String(localized: "Nothing yet. Lighthouse does only what you add.")
                      : String(localized: "Arrange them in the sidebar: drag a module or a category, right-click to rename or delete a category."))
            Spacer(minLength: 10)
            if !list.isEmpty {
                Button(role: .destructive) { app.modulesUI.requestRemoveAll() } label: {
                    Label("Remove All Modules", systemImage: "trash")
                }
                .buttonBorderShape(.capsule).controlSize(.large).tint(.red)
                .padding(.top, 4)
            }
        }
        let updates = list.filter(\.update)
        if !updates.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLine(title: String(localized: "Updates"), subtitle: String(localized: "Newer versions in the community library."))
                EntryGrid(entries: updates)
            }
        }
        ForEach(ModuleKind.allCases) { k in
            let part = list.filter { $0.kind == k && !$0.update }
            if !part.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLine(title: k.title)
                    EntryGrid(entries: part)
                }
            }
        }
    }

    @ViewBuilder private func category(_ k: ModuleKind, _ all: [StoreEntry]) -> some View {
        let list = all.filter { $0.kind == k }
        HStack(spacing: 16) {
            ModuleGlyph(symbol: k.symbol, tint: k.tint, size: 56)
            PageTitle(title: k.title, subtitle: k.blurb)
        }
        let official = list.filter { $0.origin == .official }
        let others = list.filter { $0.origin != .official }
        if !official.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLine(title: String(localized: "By Lighthouse"), subtitle: String(localized: "Made and kept up to date with the app."))
                EntryGrid(entries: official)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            SectionLine(title: String(localized: "From the Community"), subtitle: String(localized: "Open source, checked before it is added."))
            if others.isEmpty {
                Text("No community module in this category yet.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                EntryGrid(entries: others)
            }
        }
    }
}

// MARK: - Building blocks

private struct PageTitle: View {
    var title: String
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 28, weight: .bold)).tracking(-0.3)
            if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct SectionLine: View {
    var title: String
    var subtitle: String? = nil
    var more: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 19, weight: .bold))
                if let subtitle { Text(subtitle).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                if let more, let action {
                    Button(more, action: action).buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

private struct NoticeLine: View {
    var text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout)
            Spacer()
            Button { AppModel.shared.modulesUI.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Capsule().fill(Color.orange.opacity(0.12)))
    }
}

/// Two columns of rows, App Store style: icon, name, one line, maker, and the action on the right.
private struct EntryGrid: View {
    var entries: [StoreEntry]
    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 36, alignment: .top), GridItem(.flexible(), spacing: 36, alignment: .top)],
                  alignment: .leading, spacing: 0) {
            ForEach(entries) { e in StoreRow(entry: e) }
        }
    }
}

private struct StoreRow: View {
    let entry: StoreEntry
    @ViewState private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            ModuleGlyph(symbol: entry.symbol, tint: entry.tint, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(entry.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                PublisherLink(entry: entry) {
                    Label(entry.originTitle, systemImage: entry.originSymbol)
                        .labelStyle(OriginLabelStyle())
                        .font(.system(size: 11, weight: entry.origin == .official ? .semibold : .regular))
                        .foregroundStyle(entry.origin == .official ? AnyShapeStyle(Color.wtAccent) : AnyShapeStyle(.tertiary))
                        .lineLimit(1)
                }
                .padding(.top, 1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                StoreActionButton(entry: entry)
                if entry.installed { StoreRemoveButton(entry: entry) }
            }
        }
        .padding(.vertical, 11).padding(.horizontal, 8)
        .frame(minHeight: 82)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.045 : 0)))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5).padding(.leading, 74)
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { AppModel.shared.modulesUI.detail = entry.item }
        .contextMenu { StoreEntryMenu(entry: entry) }
    }
}

private struct OriginLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.font(.system(size: 9)); configuration.title }
    }
}

private struct StoreEntryMenu: View {
    private var app: AppModel { AppModel.shared }
    let entry: StoreEntry
    var body: some View {
        Button("Details") { app.modulesUI.detail = entry.item }
        if entry.installed {
            Button("Open") { StoreActions.open(entry) }
            Divider()
            Button("Remove Module…", role: .destructive) { StoreActions.remove(entry) }
        }
    }
}

@MainActor
enum StoreActions {
    static func open(_ e: StoreEntry) {
        let app = AppModel.shared
        if let m = e.official { app.section = m.section }
        else if let m = e.module { app.userModuleID = m.id; app.section = .custom }
    }

    static func add(_ e: StoreEntry) {
        let app = AppModel.shared
        if let m = e.official { withAnimation(.snappy) { app.addModule(m) } }
        else if let l = e.library { app.modulesUI.addFromLibrary(l) }
    }

    static func remove(_ e: StoreEntry) {
        let app = AppModel.shared
        if let m = e.official { app.modulesUI.removal = RemovalRequest(official: [m]) }
        else if let m = e.module { app.modulesUI.removal = RemovalRequest(scripts: [m.id]) }
    }
}

/// "Remove" next to Open on an installed module's row.
private struct StoreRemoveButton: View {
    private var app: AppModel { AppModel.shared }
    let entry: StoreEntry
    @ViewState private var hover = false
    var body: some View {
        if let m = entry.official, app.registry.removing.contains(m) {
            EmptyView()
        } else {
            Button { StoreActions.remove(entry) } label: {
                Text("Remove")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.red)
                    .padding(.horizontal, 12).padding(.vertical, 4.5)
                    .background(Capsule().fill(Color.red.opacity(hover ? 0.20 : 0.11)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
        }
    }
}

/// The capsule on the right of a row: Add, Open or Update (like the App Store's Get button).
private struct StoreActionButton: View {
    private var app: AppModel { AppModel.shared }
    let entry: StoreEntry
    var large = false
    @ViewState private var hover = false

    var body: some View {
        if busy {
            ProgressView().controlSize(.small).frame(width: large ? 96 : 64)
        } else {
            Button(action: act) {
                Text(label)
                    .font(.system(size: large ? 14 : 12.5, weight: .bold))
                    .foregroundStyle(prominent ? Color.white : Color.accentColor)
                    .frame(minWidth: large ? 72 : 44)
                    .padding(.horizontal, large ? 18 : 13).padding(.vertical, large ? 7 : 4.5)
                    .background(Capsule().fill(prominent ? AnyShapeStyle(entry.update ? Color.orange : Color.accentColor)
                                                         : AnyShapeStyle(Color.primary.opacity(hover ? 0.14 : 0.09))))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
        }
    }

    private var busy: Bool {
        if let m = entry.official { return app.registry.removing.contains(m) }
        return app.userModules.library.downloading == entry.id
    }

    private var prominent: Bool { entry.update || (large && !entry.installed) }

    private var label: String {
        if entry.update { return String(localized: "Update") }
        return entry.installed ? String(localized: "Open") : String(localized: "Add")
    }

    private func act() {
        if entry.update || !entry.installed { StoreActions.add(entry) } else { StoreActions.open(entry) }
    }
}

// MARK: - Discover

private struct DiscoverHero: View {
    private var app: AppModel { AppModel.shared }
    var entries: [StoreEntry]

    var body: some View {
        let installed = entries.filter(\.installed).count
        let featured = Array(entries.filter { !$0.installed }.prefix(5)) + Array(entries.filter(\.installed).prefix(max(0, 5 - entries.filter { !$0.installed }.count)))
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.10, green: 0.32, blue: 0.78), Color(red: 0.36, green: 0.20, blue: 0.70), Color(red: 0.62, green: 0.20, blue: 0.52)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(RadialGradient(colors: [.white.opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: 420))
            // A loose fan of module icons on the right.
            HStack(spacing: -14) {
                ForEach(Array(featured.enumerated()), id: \.element.id) { i, e in
                    ModuleGlyph(symbol: e.symbol, tint: e.tint, size: i % 2 == 0 ? 66 : 58)
                        .rotationEffect(.degrees(Double(i - featured.count / 2) * 7))
                        .offset(y: i % 2 == 0 ? -10 : 12)
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 44)
            VStack(alignment: .leading, spacing: 10) {
                Text("MODULES").font(.system(size: 11, weight: .bold)).tracking(2).opacity(0.75)
                Text("Make Lighthouse yours").font(.system(size: 32, weight: .bold)).tracking(-0.4)
                Text("Add only what you need. A module asks for its permissions once and gives them back when it goes.")
                    .font(.system(size: 14)).opacity(0.85).frame(maxWidth: 400, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button { app.modulesUI.page = .installed } label: {
                        Text(String(localized: "\(installed) installed")).font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Capsule().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                    Button { app.modulesUI.page = .create } label: {
                        Label("Make your own", systemImage: "hammer.fill").font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Capsule().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 32)
        }
        .frame(height: 210)
    }
}

/// The library's state and how to share a module, at the bottom of Discover.
private struct LibraryFooter: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let lib = app.userModules.library
        HStack(spacing: 14) {
            Image(systemName: "books.vertical.fill").font(.system(size: 22)).foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("The community library").font(.system(size: 14, weight: .semibold))
                Group {
                    switch lib.state {
                    case .loading: Text("Checking the library…")
                    case .failed(let m): Text(m)
                    default: Text("Anyone can share a module through GitHub. Before you add one you see what it may use, and an AI can read its code.")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Button("Share Yours") { NSWorkspace.shared.open(ModuleLibrary.shareURL) }
            Button { NSWorkspace.shared.open(ModuleLibrary.pageURL) } label: { Image(systemName: "arrow.up.right") }.help("Library on GitHub")
            Button { Task { await lib.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise") }.help("Check the library again")
        }
        .controlSize(.regular)
        .buttonBorderShape(.capsule)
        .padding(.top, 6)
    }
}

// MARK: - Create

private struct CreatePage: View {
    private var app: AppModel { AppModel.shared }
    var entries: [StoreEntry]

    var body: some View {
        let ui = app.modulesUI
        PageTitle(title: String(localized: "Make Your Own"),
                  subtitle: String(localized: "A module is a small folder: a description of what it may use and a script. Lighthouse draws it with its own controls."))
        GroupedRows {
            ActionRow(symbol: "hammer.fill", tint: .orange, title: String(localized: "Create a Module"),
                      text: String(localized: "From a ready template with its guide, by hand or with an AI agent.")) { ui.creating = true }
            ActionRow(symbol: "sparkles", tint: .pink, title: String(localized: "Connect an AI"),
                      text: String(localized: "Claude writes, tests and looks at your module through Lighthouse's MCP.")) { ui.studio = true }
            ActionRow(symbol: "square.and.arrow.down.fill", tint: .blue, title: String(localized: "Install from a File"),
                      text: String(localized: "A .lhmodule file or a module folder; you see what it may use before it is added. You can also drop it on this screen."),
                      last: true) { ui.pickInstall() }
        }
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLine(title: String(localized: "Yours"), subtitle: String(localized: "Made by you or added from a file."))
                EntryGrid(entries: entries)
            }
        }
    }
}

/// Rows on one soft, rounded background with hairlines between them (like System Settings), no borders.
private struct GroupedRows<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ActionRow: View {
    var symbol: String
    var tint: Color
    var title: String
    var text: String
    var last = false
    var action: () -> Void
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ModuleGlyph(symbol: symbol, tint: tint, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.primary.opacity(hover ? 0.04 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 66) }
        }
    }
}

// MARK: - Permissions

/// What Lighthouse holds for its modules, each with the modules that use it, and what it still holds although no
/// module needs it any more, with a way to give it back.
private struct PermissionsPage: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var releasing: Set<ModuleCapability> = []

    var body: some View {
        let used = ModuleCapability.allCases.filter { $0.kind != .info && !app.modulesUsing($0).isEmpty }
        let unused = app.unusedCapabilities
        PageTitle(title: String(localized: "Permissions"),
                  subtitle: String(localized: "Given to Lighthouse once and shared by the modules that need it. When no module needs one any more, it is given back."))
        if used.isEmpty && unused.isEmpty {
            Text("Nothing is given yet. A module asks for what it needs when you add it.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if !used.isEmpty {
            GroupedRows {
                ForEach(Array(used.enumerated()), id: \.element) { i, c in
                    usedRow(c, last: i == used.count - 1)
                }
            }
        }
        if !unused.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLine(title: String(localized: "Held but not used"), subtitle: String(localized: "No module needs these any more."))
                GroupedRows {
                    ForEach(Array(unused.enumerated()), id: \.element) { i, c in
                        unusedRow(c, last: i == unused.count - 1)
                    }
                }
                Text("macOS may not let an app give back Full Disk Access by itself; then turn it off in System Settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func usedRow(_ c: ModuleCapability, last: Bool) -> some View {
        let state = app.capabilityState(c)
        let users = app.modulesUsing(c)
        return HStack(spacing: 14) {
            ModuleGlyph(symbol: c.symbol, tint: state == .granted ? .green : .gray, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.system(size: 13.5, weight: .semibold))
                Text(String(localized: "Used by: \(users.map(\.title).joined(separator: ", "))"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            .help(c.explanation)
            Spacer(minLength: 10)
            if state == .missing {
                Button("Grant") { app.grant(c) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
            } else {
                Label("Given", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 60) }
        }
    }

    private func unusedRow(_ c: ModuleCapability, last: Bool) -> some View {
        HStack(spacing: 14) {
            ModuleGlyph(symbol: c.symbol, tint: .orange, size: 30)
            Text(c.title).font(.system(size: 13.5, weight: .semibold))
            Spacer(minLength: 10)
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
        .buttonBorderShape(.capsule)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 60) }
        }
    }
}

// MARK: - A module's page

private struct ModuleDetailPage: View {
    private var app: AppModel { AppModel.shared }
    let entry: StoreEntry

    var body: some View {
        let ui = app.modulesUI
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Button { ui.detail = nil } label: {
                    Label(ui.query.isEmpty ? ui.pageTitle : String(localized: "Results"), systemImage: "chevron.left")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)

                HStack(alignment: .center, spacing: 24) {
                    ModuleGlyph(symbol: entry.symbol, tint: entry.tint, size: 116)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.name).font(.system(size: 30, weight: .bold)).tracking(-0.3)
                        PublisherLink(entry: entry) {
                            Label(entry.originTitle, systemImage: entry.originSymbol)
                                .font(.system(size: 13, weight: entry.origin == .official ? .semibold : .regular))
                                .foregroundStyle(entry.origin == .official ? AnyShapeStyle(Color.wtAccent) : AnyShapeStyle(.secondary))
                        }
                        HStack(spacing: 10) {
                            StoreActionButton(entry: entry, large: true)
                            if entry.installed {
                                Button("Remove…", role: .destructive) { StoreActions.remove(entry) }
                                    .buttonBorderShape(.capsule).controlSize(.large)
                            }
                            if let s = entry.library?.source, let u = URL(string: s), u.scheme == "https" {
                                Button { NSWorkspace.shared.open(u) } label: { Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                                    .buttonBorderShape(.capsule).controlSize(.large)
                            }
                        }
                        .padding(.top, 8)
                    }
                    Spacer(minLength: 0)
                }

                InfoStrip(entry: entry)

                if !entry.summary.isEmpty {
                    Text(entry.summary).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 720, alignment: .leading)
                }
                if let p = entry.module?.problem {
                    NoticeLine(text: p)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SectionLine(title: String(localized: "What it may use"),
                                subtitle: entry.official != nil ? String(localized: "Green: Lighthouse already has it. Grey: asked when added.")
                                : String(localized: "Lighthouse enforces these: anything not listed does not exist for the module."))
                    if let m = entry.official {
                        ModuleTags(module: m, interactive: entry.installed)
                        if !m.requires.isEmpty {
                            Label(String(localized: "Needs: \(m.requires.map(\.title).joined(separator: ", "))"), systemImage: "link")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } else if let p = entry.module?.manifest?.perms ?? entry.library?.perms {
                        ModulePermissionTags(perms: p)
                    }
                }

                if entry.installed {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionLine(title: String(localized: "Vault"), subtitle: String(localized: "What it recorded or saved on this Mac."))
                        ModuleVaultSection(key: entry.official.map(\.section.rawValue) ?? "module:" + entry.id)
                    }
                }

                if let m = entry.module, m.manifest != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionLine(title: String(localized: "Trust"), subtitle: String(localized: "What Lighthouse itself saw it do."))
                        ModuleTrustCard(module: m)
                    }
                }
            }
            .padding(.horizontal, 40).padding(.top, 22).padding(.bottom, 40)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

/// The row of facts under a module's name (as on an App Store page): category, maker, version, size, permissions.
private struct InfoStrip: View {
    let entry: StoreEntry

    var body: some View {
        let perms = entry.official.map { $0.needs.count } ?? (entry.module?.manifest?.perms ?? entry.library?.perms)?.tags.count ?? 0
        HStack(spacing: 0) {
            cell(String(localized: "CATEGORY"), entry.kind.title, symbol: entry.kind.symbol)
            divider
            PublisherLink(entry: entry) {
                cell(String(localized: "MADE BY"), entry.maker, symbol: entry.originSymbol)
            }
            divider
            cell(String(localized: "VERSION"), entry.version ?? (entry.official != nil ? UpdateManager.currentVersion : "—"), symbol: "number")
            divider
            cell(String(localized: "PERMISSIONS"), perms == 0 ? String(localized: "None") : String(perms), symbol: "hand.raised.fill")
            if let s = entry.size {
                divider
                cell(String(localized: "SIZE"), Fmt.bytes(s), symbol: "shippingbox.fill")
            }
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5) }
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 0.5, height: 44)
    }

    private func cell(_ title: String, _ value: String, symbol: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.tertiary)
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A community module's publisher: clicking it opens their GitHub profile (other origins are plain text).
struct PublisherLink<Content: View>: View {
    let entry: StoreEntry
    @ViewBuilder var content: () -> Content
    @ViewState private var hover = false

    var body: some View {
        if let url = entry.publisherURL {
            Button {
                if !WT.isDemo { NSWorkspace.shared.open(url) }
            } label: {
                content()
                    .underline(hover, color: .secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in
                hover = h
                if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .help(String(localized: "Open \(entry.publisher ?? "") on GitHub"))
        } else {
            content()
        }
    }
}

// MARK: - Sheets

/// The sheets of the Modules screen and the sidebar's menus, on the main window.
struct ModuleSheetsHost: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var ui = app.modulesUI
        Color.clear
            .sheet(item: $ui.removal) { r in RemoveModulesSheet(request: r) }
            .background { Color.clear.sheet(isPresented: $ui.creating) { CreateModuleSheet() } }
            .background { Color.clear.sheet(isPresented: $ui.studio) { StudioSheet() } }
            .background { Color.clear.sheet(item: $ui.candidate) { c in InstallReviewSheet(candidate: c) } }
            .onChange(of: DemoCaption.shared.studioRequest) { _, _ in ui.studio = true }
            .onChange(of: DemoCaption.shared.moduleInstall) { _, p in if let p { ui.review(URL(fileURLWithPath: p)) } }
    }
}
