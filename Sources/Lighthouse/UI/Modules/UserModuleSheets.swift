import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Card of a script module in the Modules window.
struct UserModuleCard: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule
    @Environment(\.openWindow) private var openWindow
    @ViewState private var confirmRemove = false
    @ViewState private var deleteData = false
    @ViewState private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                UserModuleIcon(module: module, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(module.name).font(.headline)
                    HStack(spacing: 5) {
                        if module.isDev { Pill(text: String(localized: "Development"), color: .orange, symbol: "hammer.fill") }
                        else { Pill(text: String(localized: "Community"), color: .purple, symbol: "person.2.fill") }
                        if let v = module.manifest?.version { Pill(text: "v" + v, color: .secondary) }
                        statusPill
                    }
                }
                Spacer(minLength: 0)
            }
            if let p = module.problem {
                Text(p).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let d = module.manifest?.description {
                Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let a = module.manifest?.author, !a.isEmpty {
                Label(a, systemImage: "person.fill").font(.caption).foregroundStyle(.secondary)
            }
            if let m = module.manifest { ModulePermissionTags(perms: m.perms) }
            Spacer(minLength: 0)
            HStack {
                Button("Open") {
                    app.userModuleID = module.id
                    app.section = .custom
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Remove", role: .destructive) { confirmRemove = true }
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.cardFill.opacity(hover ? 1.6 : 1)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder((module.manifest?.tint ?? .wtAccent).opacity(0.35)))
        .onHover { hover = $0 }
        .sheet(isPresented: $confirmRemove) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    UserModuleIcon(module: module, size: 40)
                    Text(String(localized: "Remove \(module.name)?")).font(.title2.weight(.bold))
                }
                Text(module.isDev
                     ? String(localized: "It stops and leaves the sidebar. Your folder is not touched: link it again any time.")
                     : String(localized: "It stops and its installed copy goes to the Trash."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("Also move its saved data to the Trash", isOn: $deleteData)
                HStack {
                    Spacer()
                    Button("Cancel") { confirmRemove = false }.keyboardShortcut(.cancelAction)
                    Button("Remove", role: .destructive) {
                        confirmRemove = false
                        app.userModules.remove(module, deleteData: deleteData)
                    }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
    }

    @ViewBuilder private var statusPill: some View {
        switch module.status {
        case .running: Pill(text: String(localized: "Running"), color: .green)
        case .starting: Pill(text: String(localized: "Starting"), color: .secondary)
        case .failed: Pill(text: String(localized: "Error"), color: .orange, symbol: "exclamationmark.triangle.fill")
        case .stopped: Pill(text: String(localized: "Stopped"), color: .secondary)
        }
    }
}

// MARK: - Create

struct CreateModuleSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @ViewState private var name = ""
    @ViewState private var parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Lighthouse Modules", isDirectory: true)
    @ViewState private var created: UserModule?
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let m = created { done(m) } else { form }
        }
        .padding(24)
        .frame(width: 560)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.gradient).frame(width: 40, height: 40)
                    Image(systemName: "hammer.fill").foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create a Module").font(.title2.weight(.bold))
                    Text("A folder with a working example and its guide. Write it yourself or let an AI agent write it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("Module name, e.g. Battery Guard", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(parent.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") { choose() }.controlSize(.small)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func done(_ m: UserModule) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                UserModuleIcon(module: m, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "\(m.name) is ready")).font(.title2.weight(.bold))
                    Text(m.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            Text("It already runs in the sidebar. Every time a file in its folder is saved, Lighthouse reloads it.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                step("1", String(localized: "Open the folder in your editor, or start Claude Code in it (`cd` into the folder, then `claude`)."))
                step("2", String(localized: "Say what the module should do. The folder's CLAUDE.md tells the AI every rule; lighthouse.d.ts lists the whole API."))
                step("3", String(localized: "Watch it change in Lighthouse as files are saved. Errors appear in the module's Console."))
            }
            HStack(spacing: 8) {
                ForEach(ModuleFolderMenu.editors, id: \.0) { e in
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: e.0) {
                        Button(String(localized: "Open in \(e.1)")) {
                            NSWorkspace.shared.open([m.folder], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([m.folder]) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(m.folder.path, forType: .string)
                }
            }
            .controlSize(.small)
            HStack {
                Spacer()
                Button("Open the Module") {
                    app.userModuleID = m.id
                    app.section = .custom
                    openWindow(id: "main")
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func step(_ n: String, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(n).font(.caption.weight(.bold)).frame(width: 20, height: 20).background(Circle().fill(Color.orange.opacity(0.25)))
            Text(.init(t)).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = String(localized: "Choose")
        if p.runModal() == .OK, let u = p.url { parent = u }
    }

    private func create() {
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            created = try app.userModules.create(name: name.trimmingCharacters(in: .whitespaces), in: parent)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Install / update review

struct InstallReviewSheet: View {
    private var app: AppModel { AppModel.shared }
    let candidate: UserModuleStore.Candidate
    @Environment(\.dismiss) private var dismiss
    @ViewState private var error: String?

    var body: some View {
        let m = candidate.manifest
        let old = candidate.installed
        let oldTags = Set(old?.perms.tags ?? [])
        let added = old == nil ? Set<ModulePermissionTag>() : Set(m.perms.tags.filter { !oldTags.contains($0) })
        let undeclared = candidate.codeHosts.filter { !m.perms.allowsHost($0) }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(m.tint.gradient).frame(width: 44, height: 44)
                    Image(systemName: m.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name).font(.title2.weight(.bold))
                    Text([m.author, "v" + m.version, m.id].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let d = m.description { Text(d).font(.callout).fixedSize(horizontal: false, vertical: true) }
            if let old {
                let cmp = ModuleManifest.compare(m.version, old.version)
                Label(cmp == .orderedDescending ? String(localized: "Update: \(old.version) → \(m.version)")
                      : cmp == .orderedSame ? String(localized: "The same version (\(m.version)) is installed; it is replaced.")
                      : String(localized: "Older than the installed \(old.version)."),
                      systemImage: cmp == .orderedAscending ? "exclamationmark.triangle.fill" : "arrow.up.circle.fill")
                    .foregroundStyle(cmp == .orderedAscending ? .orange : .green)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("What it may use").font(.headline)
                ModulePermissionTags(perms: m.perms, highlight: added)
                if !added.isEmpty {
                    Text("This version asks for more than the installed one (marked NEW).").font(.caption).foregroundStyle(.orange)
                }
                Text("Lighthouse enforces these: anything not listed does not exist for the module.").font(.caption).foregroundStyle(.secondary)
            }
            if !candidate.codeHosts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Addresses in its code").font(.headline)
                    ForEach(candidate.codeHosts.prefix(8), id: \.self) { h in
                        Label(h, systemImage: m.perms.allowsHost(h) ? "checkmark.circle" : "nosign")
                            .font(.callout.monospaced())
                            .foregroundStyle(m.perms.allowsHost(h) ? Color.secondary : Color.orange)
                    }
                    if !undeclared.isEmpty {
                        Text("The addresses in orange are not in its permissions: Lighthouse blocks them.").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            Text(String(localized: "\(candidate.files) files · \(Fmt.bytes(candidate.size))")).font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if !candidate.isArchive {
                    Button("Link Folder for Development") {
                        if app.userModules.link(folder: candidate.folder) != nil { dismiss() } else { error = String(localized: "The folder could not be linked.") }
                    }
                    .help("The module runs from this folder and reloads when a file is saved.")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(old == nil ? String(localized: "Install") : String(localized: "Update")) {
                    do { try app.userModules.install(candidate); dismiss() } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}

enum ModuleInstallPicker {
    /// A folder, `.lhmodule` or `.zip`.
    @MainActor
    static func pick() -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = false
        p.allowedContentTypes = [UTType(filenameExtension: "lhmodule") ?? .zip, .zip, .folder]
        p.prompt = String(localized: "Review")
        p.message = String(localized: "Choose a module folder or a .lhmodule file. Nothing is installed before you review it.")
        return p.runModal() == .OK ? p.url : nil
    }
}
