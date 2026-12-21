import SwiftUI

/// The "Community Modules" part of the Modules window: the library's modules as cards, its state, and how to share one.
struct CommunityLibraryView: View {
    private var app: AppModel { AppModel.shared }
    var add: (LibraryEntry) -> Void
    @ViewState private var query = ""

    var body: some View {
        let lib = app.userModules.library
        let shown = lib.entries.filter {
            query.isEmpty || $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || ($0.description ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if lib.entries.count > 6 {
                    TextField("Search the library", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                }
                switch lib.state {
                case .loading: ProgressView().controlSize(.small)
                case .failed(let m): Label(m, systemImage: "wifi.exclamationmark").font(.callout).foregroundStyle(.secondary)
                default: EmptyView()
                }
                Spacer()
                Button { NSWorkspace.shared.open(ModuleLibrary.shareURL) } label: { Label("Share Your Module", systemImage: "square.and.arrow.up") }
                Button { NSWorkspace.shared.open(ModuleLibrary.pageURL) } label: { Label("Library on GitHub", systemImage: "arrow.up.right.square") }
                Button { Task { await lib.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Check the library again")
            }
            .controlSize(.small)
            if lib.entries.isEmpty, lib.state != .loading {
                ComingSoonCard(symbol: "books.vertical.fill", tint: .purple,
                               title: String(localized: "No modules in the library yet"),
                               text: String(localized: "Anyone can share a module here through GitHub. Before one is added Lighthouse shows what it may use and an AI can read its code; afterwards its trust card shows what it really did."))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 16, alignment: .top)], alignment: .leading, spacing: 16) {
                    ForEach(shown) { e in LibraryCard(entry: e, add: add) }
                }
            }
        }
    }
}

struct LibraryCard: View {
    private var app: AppModel { AppModel.shared }
    let entry: LibraryEntry
    var add: (LibraryEntry) -> Void
    @ViewState private var hover = false

    var body: some View {
        let installed = app.userModules.module(entry.id)
        let tint = ModuleColor.named(entry.color)
        let newer = installed?.manifest.map { ModuleManifest.compare(entry.version, $0.version) == .orderedDescending } ?? false
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.gradient).frame(width: 44, height: 44)
                    Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name).font(.headline)
                    HStack(spacing: 5) {
                        Pill(text: "v" + entry.version, color: .secondary)
                        if entry.perms.native == true { Pill(text: String(localized: "Own program"), color: .orange, symbol: "cpu") }
                        if installed != nil { Pill(text: newer ? String(localized: "Update") : String(localized: "Added"), color: newer ? .orange : .green) }
                    }
                }
                Spacer(minLength: 0)
            }
            if let d = entry.description { Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let a = entry.author, !a.isEmpty { Label(a, systemImage: "person.fill").font(.caption).foregroundStyle(.secondary) }
            ModulePermissionTags(perms: entry.perms)
            Spacer(minLength: 0)
            HStack {
                if let s = entry.source, let u = URL(string: s), u.scheme == "https" {
                    Button("Source Code") { NSWorkspace.shared.open(u) }
                }
                Spacer()
                if app.userModules.library.downloading == entry.id {
                    ProgressView().controlSize(.small)
                } else if installed == nil {
                    Button("Add…") { add(entry) }.buttonStyle(.borderedProminent).tint(.purple)
                } else if newer {
                    Button("Update…") { add(entry) }.buttonStyle(.borderedProminent).tint(.orange)
                }
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.cardFill.opacity(hover ? 1.6 : 1)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.35)))
        .onHover { hover = $0 }
    }

    private var symbol: String {
        entry.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "puzzlepiece.fill"
    }
}
