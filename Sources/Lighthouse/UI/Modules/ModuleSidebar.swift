import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One row of the sidebar: icon, title, marks on the right, a soft rounded highlight when selected or hovered.
struct SidebarItemRow<Trailing: View>: View {
    var symbol: String
    var tint: Color
    var title: String
    var selected = false
    var badge = 0
    @ViewBuilder var trailing: () -> Trailing
    @ViewState private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 20, alignment: .center)
            Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            trailing()
            if badge > 0 {
                Text(String(badge)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.11) : hover ? Color.primary.opacity(0.05) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

extension SidebarItemRow where Trailing == EmptyView {
    init(symbol: String, tint: Color, title: String, selected: Bool = false, badge: Int = 0) {
        self.init(symbol: symbol, tint: tint, title: title, selected: selected, badge: badge) { EmptyView() }
    }
}

// MARK: - The menu: the app itself, then the user's categories of modules

private enum SidebarDrag: Equatable { case item(String), category(String) }

/// Where a drop would land: a module at `index` of category `category`, or a category at `index` (category nil).
private struct SidebarDropMark: Equatable {
    var category: String?
    var index: Int
    var y: CGFloat
}

private struct SidebarFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private extension View {
    func sidebarFrame(_ id: String) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: SidebarFrames.self, value: [id: g.frame(in: .named(SidebarMenuList.space))])
        })
    }
}

/// The sidebar's menu: Overview, Self Control and the Assistant, then the installed modules in the user's categories.
/// Like voice-channel categories: a small chevron folds one, a right click renames or deletes it (its modules move to
/// "Other"), categories and modules are dragged into a new order or another category, and a right click on a module
/// removes it from the Mac.
struct SidebarMenuList: View {
    static let space = "lh.sidebar"
    private var app: AppModel { AppModel.shared }
    var onMoreBelow: (Bool) -> Void
    @ViewState private var frames: [String: CGRect] = [:]
    @ViewState private var dragging: SidebarDrag?
    @ViewState private var mark: SidebarDropMark?
    @ViewState private var renaming: String?
    @ViewState private var draft = ""
    @ViewState private var clickWatch = SidebarClickWatch()
    @FocusState private var nameFocused: Bool

    var body: some View {
        let layout = app.moduleSidebar
        let installed = app.sidebarModules
        let keys = Set(installed.map(\.key))
        let signature = installed.map { $0.key + "=" + $0.kind.rawValue }.joined(separator: ",")
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                coreRows
                Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5)
                    .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 6)
                addRow
                ForEach(layout.categories) { c in
                    categoryBlock(c, keys: keys)
                }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 12)
            .coordinateSpace(.named(Self.space))
            .onPreferenceChange(SidebarFrames.self) { f in MainActor.assumeIsolated { frames = f } }
            .overlay(alignment: .topLeading) { indicator }
            .onDrop(of: [.plainText], delegate: SidebarDropDelegate(
                target: { target($0) },
                setMark: { m in if m != mark { withAnimation(.easeOut(duration: 0.12)) { mark = m } } },
                perform: { apply($0) }))
            .animation(.snappy(duration: 0.25), value: layout.categories)
        }
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: Bool.self, of: Sidebar.continues) { _, v in onMoreBelow(v) }
        .task(id: signature) { layout.sync(installed) }
        // Renaming ends with any click outside the name field (another category, a module, empty space): it is saved.
        .onChange(of: renaming) { _, r in
            if r == nil { clickWatch.stop() } else { clickWatch.start { commitRename() } }
        }
        .onChange(of: nameFocused) { _, f in if !f && renaming != nil { commitRename() } }
        .onDisappear { clickWatch.stop() }
    }

    // MARK: Rows

    private var selectedKey: String {
        app.section == .custom ? "module:" + (app.userModuleID ?? "") : app.section.rawValue
    }

    @ViewBuilder private var coreRows: some View {
        sectionRow(.overview, badge: app.insights.filter { $0.severity >= .warning }.count)
        sectionRow(.selfControl, badge: app.selfControl.alarm ? 1 : 0)
        if app.ai.isAvailable {
            sectionRow(.assistant, badge: app.agent.assistantApprovals.count)
        }
    }

    private func sectionRow(_ s: AppSection, badge: Int = 0) -> some View {
        let m = app.modules.module(for: s)
        let needs = app.attention(for: s)
        return SidebarItemRow(symbol: s.symbol, tint: s.tint, title: s.title, selected: selectedKey == s.rawValue,
                              badge: m == nil && needs.isEmpty ? badge : 0) {
            if !needs.isEmpty { SidebarAttentionMark(items: needs) }
            if let m {
                SidebarUpdateMark(module: m, busy: app.modules.running && app.modules.current == m, required: app.modules.isRequired(m))
            }
        }
        .onTapGesture { app.section = s }
    }

    @ViewBuilder private func categoryBlock(_ c: SidebarCategory, keys: Set<String>) -> some View {
        let items = c.items.filter { keys.contains($0) }
        header(c)
        // A folded category still shows the module that is open (as voice channels do).
        let shown = c.collapsed ? items.filter { $0 == selectedKey } : items
        ForEach(shown, id: \.self) { k in
            itemRow(k, in: c)
                .opacity(dragging == .item(k) && mark != nil ? 0.4 : 1)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
        if !c.collapsed && items.isEmpty {
            Text("Drag modules here")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .padding(.leading, 36).frame(height: 22)
        }
    }

    private func header(_ c: SidebarCategory) -> some View {
        let l = app.moduleSidebar
        return HStack(spacing: 6) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .rotationEffect(.degrees(c.collapsed ? -90 : 0))
                .frame(width: 10)
            if renaming == c.id {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.10)))
                    .foregroundStyle(.primary)
            } else {
                Text(c.title).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 14).padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture { if renaming != c.id { withAnimation(.snappy(duration: 0.22)) { l.toggle(c.id) } } }
        .onDrag {
            dragging = .category(c.id)
            return NSItemProvider(object: ("lighthouse-category:" + c.id) as NSString)
        }
        .background(SidebarRightClick { app.modulesUI.sidebarMenu = "h:" + c.id })
        .popover(isPresented: menuBinding("h:" + c.id), arrowEdge: .trailing) {
            SidebarMenu {
                SidebarMenuRow(title: String(localized: "Rename"), symbol: "pencil", tint: .orange) { app.modulesUI.sidebarMenu = nil; startRename(c) }
                SidebarMenuRow(title: String(localized: "New Category"), symbol: "folder.fill.badge.plus", tint: .blue) {
                    app.modulesUI.sidebarMenu = nil; startRename(id: l.create(after: c.id))
                }
                Divider().padding(.vertical, 3).padding(.horizontal, 6)
                SidebarMenuRow(title: String(localized: "Delete Category"), symbol: "trash.fill", tint: .red, danger: true,
                               enabled: l.canDelete(c)) {
                    app.modulesUI.sidebarMenu = nil; withAnimation(.snappy) { l.delete(c.id) }
                }
            }
        }
        .help(c.items.isEmpty ? "" : String(localized: "Deleting a category keeps its modules: they move to Other."))
        .sidebarFrame("h:" + c.id)
    }

    @ViewBuilder private func itemRow(_ key: String, in c: SidebarCategory) -> some View {
        Group {
            if key.hasPrefix("module:") {
                if let m = app.userModules.module(String(key.dropFirst(7))) {
                    SidebarItemRow(symbol: m.symbol, tint: m.manifest?.tint ?? .wtAccent, title: m.name, selected: selectedKey == key) {
                        if m.isDev { Image(systemName: "hammer.fill").font(.system(size: 9)).foregroundStyle(.orange).help("Development folder") }
                        if case .failed = m.status {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                        }
                    }
                    .onTapGesture { app.userModuleID = m.id; app.section = .custom }
                }
            } else if let s = AppSection(rawValue: key) {
                sectionRow(s, badge: LHModule(section: s).map(badge) ?? 0)
            }
        }
        .onDrag {
            dragging = .item(key)
            return NSItemProvider(object: ("lighthouse-module:" + key) as NSString)
        }
        .background(SidebarRightClick { app.modulesUI.sidebarMenu = "i:" + key })
        .popover(isPresented: menuBinding("i:" + key), arrowEdge: .trailing) { itemMenu(key, in: c) }
        .sidebarFrame("i:" + key)
    }

    private func itemMenu(_ key: String, in c: SidebarCategory) -> some View {
        SidebarMenu {
            SidebarMenuRow(title: String(localized: "New Category"), symbol: "folder.fill.badge.plus", tint: .blue) {
                app.modulesUI.sidebarMenu = nil; startRename(id: app.moduleSidebar.create(after: c.id))
            }
            Divider().padding(.vertical, 3).padding(.horizontal, 6)
            SidebarMenuRow(title: String(localized: "Remove Module…"), symbol: "trash.fill", tint: .red, danger: true) {
                app.modulesUI.sidebarMenu = nil; app.modulesUI.requestRemoval(key)
            }
        }
    }

    private func menuBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { app.modulesUI.sidebarMenu == id }, set: { if !$0 && app.modulesUI.sidebarMenu == id { app.modulesUI.sidebarMenu = nil } })
    }

    /// Add Module and a new category, at the top of the modules part.
    private var addRow: some View {
        HStack(spacing: 4) {
            SidebarItemRow(symbol: "plus.circle.fill", tint: .wtAccent,
                           title: app.sidebarModules.isEmpty ? String(localized: "Add your first module") : String(localized: "Add Module"))
                .onTapGesture { app.openModules() }
            Button { startRename(id: app.moduleSidebar.create()) } label: {
                Image(systemName: "folder.fill.badge.plus").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Category")
        }
    }

    // MARK: Actions

    private func badge(_ m: LHModule) -> Int {
        switch m {
        case .security: return app.security.launchItems.filter { $0.riskLevel == 2 && !$0.disabled }.count + app.security.posture.filter { $0.status == .bad }.count
        case .installs: return app.installs.isRecording ? 1 : 0
        case .lab: return app.lab.labRunning ? 1 : 0
        case .dpi: return app.dpi.status.safeMode || app.dpi.state == .outdated ? 1 : 0
        case .replay: return app.replay.needsAttention ? 1 : 0
        default: return 0
        }
    }

    private func startRename(_ c: SidebarCategory) {
        draft = c.title
        renaming = c.id
        DispatchQueue.main.async { nameFocused = true }
    }

    private func startRename(id: String) {
        if let c = app.moduleSidebar.categories.first(where: { $0.id == id }) { startRename(c) }
    }

    private func commitRename() {
        guard let id = renaming else { return }
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty name keeps the old one.
        if !name.isEmpty { app.moduleSidebar.rename(id, to: name) }
        renaming = nil
        nameFocused = false
    }

    // MARK: Drag and drop

    /// The categories as drawn: header frame and the frames of the rows shown under it.
    private func blocks() -> [(c: SidebarCategory, header: CGRect, rows: [CGRect], items: [String])] {
        let keys = Set(app.sidebarModules.map(\.key))
        return app.moduleSidebar.categories.compactMap { c in
            guard let h = frames["h:" + c.id] else { return nil }
            let items = c.items.filter { keys.contains($0) }
            let shown = c.collapsed ? [] : items
            return (c, h, shown.compactMap { frames["i:" + $0] }, items)
        }
    }

    private func target(_ p: CGPoint) -> SidebarDropMark? {
        guard let d = dragging else { return nil }
        let bs = blocks()
        guard !bs.isEmpty else { return nil }
        switch d {
        case .item:
            // The category whose header is the last one above the pointer (the first one above all categories).
            let b = bs.last(where: { $0.header.minY <= p.y }) ?? bs[0]
            if b.c.collapsed || b.rows.isEmpty {
                return SidebarDropMark(category: b.c.id, index: b.c.collapsed ? b.items.count : 0, y: b.header.maxY)
            }
            let i = b.rows.filter { $0.midY < p.y }.count
            let y = i < b.rows.count ? b.rows[i].minY : b.rows[b.rows.count - 1].maxY
            // Rows are drawn for every listed item, so a row's position is its place in the category.
            let index = i < b.items.count ? (b.c.items.firstIndex(of: b.items[i]) ?? b.c.items.count) : b.c.items.count
            return SidebarDropMark(category: b.c.id, index: index, y: y)
        case .category:
            let spans = bs.map { b in (top: b.header.minY + 10, bottom: b.rows.last?.maxY ?? b.header.maxY) }
            let i = spans.filter { ($0.top + $0.bottom) / 2 < p.y }.count
            let y = i < spans.count ? spans[i].top : spans[spans.count - 1].bottom + 2
            // Blocks are drawn for every category, in order.
            return SidebarDropMark(category: nil, index: i, y: y)
        }
    }

    private func apply(_ m: SidebarDropMark) {
        let l = app.moduleSidebar
        withAnimation(.snappy(duration: 0.25)) {
            switch dragging {
            case .item(let key): if let c = m.category { l.move(item: key, to: c, at: m.index) }
            case .category(let id): l.moveCategory(id, to: m.index)
            case nil: break
            }
        }
        dragging = nil
    }

    @ViewBuilder private var indicator: some View {
        if let mark {
            GeometryReader { g in
                let inset: CGFloat = mark.category == nil ? 4 : 30
                HStack(spacing: 0) {
                    Circle().strokeBorder(Color.accentColor, lineWidth: 2).frame(width: 8, height: 8)
                    Capsule().fill(Color.accentColor).frame(height: 2)
                }
                .frame(width: max(0, g.size.width - inset - 14))
                .offset(x: inset, y: mark.y - 4)
            }
            .allowsHitTesting(false)
        }
    }
}

private struct SidebarDropDelegate: DropDelegate {
    let target: @MainActor (CGPoint) -> SidebarDropMark?
    let setMark: @MainActor (SidebarDropMark?) -> Void
    let perform: @MainActor (SidebarDropMark) -> Void

    func validateDrop(info: DropInfo) -> Bool { MainActor.assumeIsolated { target(info.location) != nil } }
    func dropEntered(info: DropInfo) { MainActor.assumeIsolated { setMark(target(info.location)) } }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated {
            let m = target(info.location)
            setMark(m)
            return DropProposal(operation: m == nil ? .forbidden : .move)
        }
    }
    func dropExited(info: DropInfo) { MainActor.assumeIsolated { setMark(nil) } }
    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            defer { setMark(nil) }
            guard let m = target(info.location) else { return false }
            perform(m)
            return true
        }
    }
}

// MARK: - Right-click menu (our own: coloured icons, delete in red; the system menu shows neither)

/// Catches a right click (or Ctrl+click) on the view it sits behind.
struct SidebarRightClick: NSViewRepresentable {
    var action: () -> Void

    final class CatcherView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] e in
                guard let self, let w = self.window, e.window === w else { return e }
                if e.type == .leftMouseDown && !e.modifierFlags.contains(.control) { return e }
                guard self.bounds.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
                let a = self.action
                DispatchQueue.main.async { a?() }
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }

    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.action = action; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }
}

struct SidebarMenu<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 1) { content() }
            .padding(5)
            .frame(width: 210)
    }
}

struct SidebarMenuRow: View {
    var title: String
    var symbol: String
    var tint: Color
    var danger = false
    var enabled = true
    var action: () -> Void
    @ViewState private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.gradient))
                Text(title)
                    .font(.system(size: 13, weight: danger ? .semibold : .regular))
                    .foregroundStyle(danger ? Color.red : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hover && enabled ? (danger ? Color.red.opacity(0.16) : Color.primary.opacity(0.08)) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hover = $0 }
    }
}

/// While a category name is edited: any click that does not land in a text field ends the editing (the click itself
/// still does what it does).
@MainActor
final class SidebarClickWatch {
    private var monitor: Any?

    func start(_ end: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { e in
            if let w = e.window, let hit = w.contentView?.hitTest(w.contentView!.convert(e.locationInWindow, from: nil)),
               hit is NSText || hit is NSTextField || hit.superview is NSTextField {
                return e
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { end() } }
            return e
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// MARK: - The Modules screen's own sidebar

/// While the Modules screen is open it owns the sidebar (like the Assistant): back to the menu, its pages and the
/// categories.
struct ModulesStoreSidebar: View {
    private var app: AppModel { AppModel.shared }
    var back: () -> Void
    var onMoreBelow: (Bool) -> Void

    var body: some View {
        let ui = app.modulesUI
        let updates = app.userModules.modules.filter { app.userModules.library.update(for: $0) != nil }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                SidebarItemRow(symbol: "chevron.left", tint: .secondary, title: String(localized: "Back to menu"))
                    .onTapGesture(perform: back)
                    .padding(.bottom, 10)
                page(.discover, "sparkles", .wtAccent, String(localized: "Discover"))
                page(.installed, "checkmark.circle.fill", .green, String(localized: "Installed"), badge: updates)
                title(String(localized: "Categories"))
                ForEach(ModuleKind.allCases) { k in page(.category(k), k.symbol, k.tint, k.title) }
                title(String(localized: "Make Your Own"))
                page(.create, "hammer.fill", .orange, String(localized: "Create a Module"))
                page(.permissions, "hand.raised.fill", .teal, String(localized: "Permissions"))
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 12)
            .animation(.snappy(duration: 0.2), value: ui.page)
        }
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: Bool.self, of: Sidebar.continues) { _, v in onMoreBelow(v) }
    }

    private func page(_ p: ModulesUI.Page, _ symbol: String, _ tint: Color, _ text: String, badge: Int = 0) -> some View {
        let ui = app.modulesUI
        return SidebarItemRow(symbol: symbol, tint: tint, title: text, selected: ui.page == p && ui.query.isEmpty, badge: badge)
            .onTapGesture { ui.query = ""; ui.page = p; ui.detail = nil }
    }

    private func title(_ t: String) -> some View {
        Text(t).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 4)
    }
}
