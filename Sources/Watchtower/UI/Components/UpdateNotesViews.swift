import SwiftUI
import AppKit

/// What an update brings, in the interface language, and where its changes are best read (GitHub).
struct UpdateNotes {
    var title: String
    var items: [String]
    var link: URL?
}

/// A small "What's new?" link on an update card: opens the notes in a popover, with a button to the full changes.
struct WhatsNewLink: View {
    var notes: UpdateNotes
    var tint: Color = .accentColor
    @ViewState private var open = false
    @ViewState private var hover = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
                Text("What's new?").font(.caption2.weight(.semibold)).underline(hover)
            }
            .foregroundStyle(tint == .yellow ? Color.orange : tint)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
        .popover(isPresented: $open, arrowEdge: .trailing) { UpdateNotesPopover(notes: notes) }
    }
}

struct UpdateNotesPopover: View {
    var notes: UpdateNotes
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(notes.title).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(notes.items.enumerated()), id: \.offset) { _, n in
                        Label { Text(n).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "sparkle").foregroundStyle(.orange) }
                            .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            if let link = notes.link {
                Divider()
                OpenChangesButton(url: link)
            }
        }
        .padding(16)
        .frame(width: 360)
        .liveLanguage()
    }
}

/// Opens the page where the changes are listed in full (the GitHub release with its changelog, or the commits).
struct OpenChangesButton: View {
    var url: URL
    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            Label("See all changes on GitHub", systemImage: "arrow.up.right.square")
        }
        .help(url.absoluteString)
    }
}

/// Shown once the modules strip has installed module updates: what each one brings.
struct ModulesUpdatedView: View {
    @Environment(\.dismiss) private var dismiss
    var modules: [ModuleUpdates.Module]
    private var app: AppModel { AppModel.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.circle.fill").font(.system(size: 46)).foregroundStyle(.orange)
                VStack(alignment: .leading) {
                    Text(modules.count == 1 ? String(localized: "Module updated") : String(localized: "Modules updated"))
                        .font(.title2.weight(.bold))
                    Text(modules.map(\.title).joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text("What's New").font(.headline)
            ForEach(modules) { m in
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).font(.callout.weight(.semibold))
                    Label { Text(m.notes).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "sparkle") }
                        .font(.callout)
                }
            }
            HStack {
                OpenChangesButton(url: app.updater.currentPageURL)
                Spacer()
                Button("Great") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

/// Identifiable wrapper for the sheet shown after a module update.
struct UpdatedModules: Identifiable {
    let id = UUID()
    var modules: [ModuleUpdates.Module]
}

/// Carries the module "what's new" sheet.
struct ModulesUpdatedHost: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var mu = app.modules
        Color.clear.sheet(item: $mu.justUpdated) { u in ModulesUpdatedView(modules: u.modules) }
    }
}
