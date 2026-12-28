import Foundation
import SwiftUI

/// The category every module declares (official ones here, script modules in `module.json` → `category`). It decides
/// where a newly added module lands in the sidebar and where it is listed in the Modules screen.
enum ModuleKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case security, network, tools, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .security: return String(localized: "Security")
        case .network: return String(localized: "Network")
        case .tools: return String(localized: "Tools")
        case .other: return String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .security: return "lock.shield.fill"
        case .network: return "network"
        case .tools: return "wrench.and.screwdriver.fill"
        case .other: return "square.grid.2x2.fill"
        }
    }

    var tint: Color {
        switch self {
        case .security: return .red
        case .network: return .blue
        case .tools: return .orange
        case .other: return .gray
        }
    }

    var blurb: String {
        switch self {
        case .security: return String(localized: "Watch what gets onto the Mac and what starts by itself.")
        case .network: return String(localized: "See, block and open the Mac's connections.")
        case .tools: return String(localized: "Everyday helpers for speed, disk, sound and devices.")
        case .other: return String(localized: "Everything that fits nowhere else.")
        }
    }
}

extension LHModule {
    var kind: ModuleKind {
        switch self {
        case .security, .installs, .lab: return .security
        case .network, .rules, .dpi: return .network
        case .performance, .storage, .devices, .sound, .wheel, .heat, .replay, .connect: return .tools
        }
    }
}

/// A category of the sidebar, like a category of voice channels: it can be renamed, deleted, moved and folded.
/// `kind` says it is still the automatic category of that kind (new modules of that kind join it); renaming makes it
/// the user's own (kind = nil), and the next module of that kind gets a fresh automatic category.
struct SidebarCategory: Codable, Identifiable, Equatable {
    var id: String
    var kind: ModuleKind?
    /// Own name; nil = the kind's title (follows the interface language).
    var name: String?
    /// Sidebar keys: a section's raw value (official module) or "module:<id>" (script module).
    var items: [String]
    var collapsed = false

    var title: String { name ?? kind?.title ?? String(localized: "New Category") }
}

/// The sidebar's categories, stored in UserDefaults (`moduleSidebar`; demo copies keep them in memory only).
@MainActor
@Observable
final class ModuleSidebarLayout {
    private(set) var categories: [SidebarCategory] = []
    @ObservationIgnored private let key = "moduleSidebar"
    @ObservationIgnored private var loaded = false
    /// Off for self-tests: they must never touch the user's stored layout.
    @ObservationIgnored private let persist: Bool

    init(persist: Bool = true) { self.persist = persist && !WT.isDemo }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard persist, let d = UserDefaults.standard.data(forKey: key),
              let c = try? JSONDecoder().decode([SidebarCategory].self, from: d) else { return }
        categories = c
    }

    private func save() {
        guard persist, let d = try? JSONEncoder().encode(categories) else { return }
        UserDefaults.standard.set(d, forKey: key)
    }

    func category(of item: String) -> SidebarCategory? { categories.first { $0.items.contains(item) } }

    /// Removes what is no longer installed and puts each new module into the automatic category of its kind,
    /// creating that category when there is none (before a trailing "Other", so Other stays last).
    func sync(_ installed: [(key: String, kind: ModuleKind)]) {
        load()
        var c = categories
        let keys = Set(installed.map(\.key))
        for i in c.indices { c[i].items.removeAll { !keys.contains($0) } }
        let placed = Set(c.flatMap(\.items))
        let order = ModuleKind.allCases
        for m in installed.sorted(by: { order.firstIndex(of: $0.kind)! < order.firstIndex(of: $1.kind)! }) where !placed.contains(m.key) {
            if let i = c.firstIndex(where: { $0.kind == m.kind }) {
                c[i].items.append(m.key)
            } else {
                let new = SidebarCategory(id: UUID().uuidString, kind: m.kind, items: [m.key])
                if m.kind != .other, let last = c.last, last.kind == .other { c.insert(new, at: c.count - 1) } else { c.append(new) }
            }
        }
        if c != categories { categories = c; save() }
    }

    /// A new, empty category of the user's own; returns its id (the sidebar starts renaming it).
    @discardableResult
    func create(after id: String? = nil) -> String {
        let new = SidebarCategory(id: UUID().uuidString, kind: nil, name: String(localized: "New Category"), items: [])
        if let id, let i = categories.firstIndex(where: { $0.id == id }) { categories.insert(new, at: i + 1) } else { categories.append(new) }
        save()
        return new.id
    }

    /// A new name makes the category the user's own: modules of its old kind no longer join it.
    func rename(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = categories.firstIndex(where: { $0.id == id }), n != categories[i].title else { return }
        categories[i].name = n
        categories[i].kind = nil
        save()
    }

    /// Deleting a category never deletes its modules: they move to "Other" (made when there is none).
    func delete(_ id: String) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        let items = categories[i].items
        categories.remove(at: i)
        if !items.isEmpty {
            if let o = categories.firstIndex(where: { $0.kind == .other }) {
                categories[o].items += items
            } else {
                categories.insert(SidebarCategory(id: UUID().uuidString, kind: .other, items: items), at: min(i, categories.count))
            }
        }
        save()
    }

    /// Deleting it would only put its modules into a new "Other": the menu offers it only while it is empty.
    func canDelete(_ c: SidebarCategory) -> Bool {
        !(c.kind == .other && !c.items.isEmpty && !categories.contains { $0.id != c.id && $0.kind == .other })
    }

    func toggle(_ id: String) {
        guard let i = categories.firstIndex(where: { $0.id == id }) else { return }
        categories[i].collapsed.toggle()
        save()
    }

    /// Moves a module to `index` of the category `to` (index counted before the module was taken out).
    func move(item: String, to: String, at index: Int) {
        guard let t = categories.firstIndex(where: { $0.id == to }) else { return }
        var at = index
        if let s = categories.firstIndex(where: { $0.items.contains(item) }), let j = categories[s].items.firstIndex(of: item) {
            if s == t && j < at { at -= 1 }
            categories[s].items.remove(at: j)
        }
        categories[t].items.insert(item, at: max(0, min(at, categories[t].items.count)))
        save()
    }

    /// Moves a category to `index` (counted before it was taken out).
    func moveCategory(_ id: String, to index: Int) {
        guard let s = categories.firstIndex(where: { $0.id == id }) else { return }
        var at = index
        if s < at { at -= 1 }
        let c = categories.remove(at: s)
        categories.insert(c, at: max(0, min(at, categories.count)))
        save()
    }
}

extension AppModel {
    /// Every installed module as a sidebar key with its category.
    var sidebarModules: [(key: String, kind: ModuleKind)] {
        registry.installedOrdered.map { (key: $0.section.rawValue, kind: $0.kind) }
            + userModules.modules.map { (key: "module:" + $0.id, kind: $0.kind) }
    }

    /// Opens the Modules screen (in the main window) on one of its pages.
    func openModules(_ page: ModulesUI.Page? = nil) {
        if let page { modulesUI.page = page }
        modulesUI.detail = nil
        section = .modules
    }
}

extension UserModule {
    var kind: ModuleKind { manifest?.kind ?? .other }
}
