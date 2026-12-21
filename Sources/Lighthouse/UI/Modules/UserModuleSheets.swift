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
                        else if module.source == "library" { Pill(text: String(localized: "Library"), color: .purple, symbol: "books.vertical.fill") }
                        else { Pill(text: String(localized: "From a file"), color: .purple, symbol: "doc.fill") }
                        if let u = app.userModules.library.update(for: module) { Pill(text: String(localized: "v\(u.version) available"), color: .orange, symbol: "arrow.down.circle.fill") }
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
        case .building: Pill(text: String(localized: "Building"), color: .secondary, symbol: "hammer")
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
    @ViewState private var review: ModuleReview?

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
            if m.perms.native == true { NativeWarning(candidate: candidate) }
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
            ModuleReviewBox(target: ReviewTarget(candidate: candidate), review: review ?? app.userModules.pendingReviewResult,
                            currentHash: ModuleCode.collect(candidate.folder).hash) { review = $0 }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.pink.opacity(0.06)))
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
                    do {
                        try app.userModules.install(candidate)
                        // A review of exactly this code stays with the installed module.
                        if let r = review ?? app.userModules.pendingReviewResult, let m = app.userModules.module(candidate.manifest.id) {
                            m.review = r
                            if !WT.isDemo { r.save(m.id) }
                        }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { app.userModules.pendingReview = candidate; app.userModules.pendingReviewResult = nil }
        .onDisappear { app.userModules.pendingReview = nil; app.userModules.pendingReviewResult = nil }
    }
}

/// The review's box for a module with its own program: what that means, what Lighthouse currently holds (the program
/// gets it too), and whether it is built here from its source.
private struct NativeWarning: View {
    private var app: AppModel { AppModel.shared }
    let candidate: UserModuleStore.Candidate

    var body: some View {
        let held = ModuleCapability.allCases.filter { $0.kind == .permission && !$0.belongsToService && app.capabilityState($0) == .granted }
        VStack(alignment: .leading, spacing: 8) {
            Label("This module runs its own program", systemImage: "cpu").font(.headline).foregroundStyle(.orange)
            Text("Its native part is a real program on your Mac. Lighthouse does not confine it the way it confines the JavaScript: it can read and change your files, reach any address and use what Lighthouse is allowed to use. Install it only if you trust its author or have read its code.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if !held.isEmpty {
                Text(String(localized: "Lighthouse holds now: \(held.map(\.title).formatted(.list(type: .and))). The program can use these too."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if candidate.canBuild {
                Label("It is built on this Mac from the Swift code in its native folder, so what runs is exactly that code.", systemImage: "hammer")
                    .font(.caption).foregroundStyle(.secondary)
            } else if candidate.hasBinary {
                Label("This Mac has no Command Line Tools, so the program that came with the module is used as it is; it cannot be checked against its code.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Label("It needs Apple's Command Line Tools to be built (Terminal: xcode-select --install); until then the module does not start.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !candidate.nativeHosts.isEmpty {
                Text(String(localized: "Addresses in its native code (not limited): \(candidate.nativeHosts.prefix(8).joined(separator: ", "))"))
                    .font(.caption.monospaced()).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35)))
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

// MARK: - Connect an AI (Studio)

struct StudioSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @ViewState private var choice = ""
    @ViewState private var newName = ""
    @ViewState private var claudeResult: String?
    @ViewState private var error: String?

    private static let newTag = "__new__"
    private var bridge: String { Bundle.main.bundlePath + "/Contents/Helpers/lighthouse-mcp" }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.pink.gradient).frame(width: 40, height: 40)
                    Image(systemName: "sparkles").foregroundStyle(.white).font(.system(size: 18, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect an AI").font(.title2.weight(.bold))
                    Text("Claude builds your module inside Lighthouse: it writes the files, sees the screen and tries the buttons.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let st = app.userModules.studio, let m = app.userModules.module(st.moduleID) {
                activeStudio(st, m)
            } else {
                step("1", String(localized: "Connect Claude to Lighthouse")) { connection }
                step("2", String(localized: "Choose the module it may work on")) { picker }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
            }
            HStack {
                Text("Only the chosen module's folder is opened to the AI, until you stop the Studio.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                if app.userModules.studio == nil {
                    Button("Open the Studio") { start() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(choice.isEmpty || (choice == Self.newTag && newName.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear {
            if choice.isEmpty { choice = app.userModules.modules.first(where: \.isDev)?.id ?? Self.newTag }
        }
    }

    private func step<C: View>(_ n: String, _ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(n).font(.callout.weight(.bold)).frame(width: 24, height: 24).background(Circle().fill(Color.pink.opacity(0.25)))
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
        }
    }

    @ViewBuilder private var connection: some View {
        let on = app.agentServer != nil
        let clients = app.agentServer?.clientCount ?? 0
        HStack(spacing: 8) {
            Circle().fill(clients > 0 ? Color.green : on ? Color.orange : Color.secondary).frame(width: 8, height: 8)
            Text(clients > 0 ? String(localized: "\(clients) assistants connected") : on ? String(localized: "Lighthouse is waiting for an assistant") : String(localized: "MCP connections are off"))
                .font(.callout)
            if !on {
                Button("Turn On") { app.prefs.mcpEnabled = true; app.startAgentServer() }.controlSize(.small)
            }
        }
        Text("Claude Code (terminal, VS Code):").font(.caption.weight(.semibold))
        CopyField(text: "claude mcp add --scope user lighthouse -- \"\(bridge)\"")
        HStack {
            Button("Add to Claude Desktop") { claudeResult = ClaudeDesktopConfig.add(bridgePath: bridge) }.controlSize(.small)
            if let claudeResult { Text(claudeResult).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var picker: some View {
        let dev = app.userModules.modules.filter(\.isDev)
        Picker("", selection: $choice) {
            ForEach(dev) { m in Text(m.name).tag(m.id) }
            Text("A new module…").tag(Self.newTag)
        }
        .labelsHidden()
        .frame(maxWidth: 320)
        if choice == Self.newTag {
            TextField("Module name, e.g. Battery Guard", text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
        }
        if dev.isEmpty == false || choice == Self.newTag {
            Text("Then tell Claude what the module should do, e.g.:").font(.caption).foregroundStyle(.secondary)
            CopyField(text: String(localized: "With Lighthouse's Studio, build my module \(moduleName): it should …"))
        }
    }

    private var moduleName: String {
        choice == Self.newTag ? newName.trimmingCharacters(in: .whitespaces).ifEmpty(String(localized: "the new module"))
            : app.userModules.module(choice)?.name ?? ""
    }

    private func activeStudio(_ st: ModuleStudio, _ m: UserModule) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                UserModuleIcon(module: m, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "The Studio is open on \(m.name)")).font(.headline)
                    Text(String(localized: "\(st.agent ?? String(localized: "Any connected assistant")) · \(st.writes) file changes"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Stop the Studio", role: .destructive) { app.userModules.stopStudio() }
            }
            Text("Tell Claude what to change; it sees the result right away. Its steps appear in Lighthouse's AI panel and in the module's Console.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            CopyField(text: String(localized: "With Lighthouse's Studio, build my module \(m.name): it should …"))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.pink.opacity(0.08)))
    }

    private func start() {
        do {
            var m = app.userModules.module(choice)
            if choice == Self.newTag {
                let parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Lighthouse Modules", isDirectory: true)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                m = try app.userModules.create(name: newName.trimmingCharacters(in: .whitespaces), in: parent)
                choice = m?.id ?? ""
            }
            guard let m else { return }
            app.userModules.startStudio(m, agent: nil)
            app.userModuleID = m.id
            app.section = .custom
            openWindow(id: "main")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Shown on top of a module's screen while an AI works on it.
struct StudioStrip: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule

    var body: some View {
        if let st = app.userModules.studio, st.moduleID == module.id {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(.pink)
                    .symbolEffect(.pulse, options: .repeating)
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(localized: "\(st.agent ?? String(localized: "An AI assistant")) may change this module")).font(.callout.weight(.semibold))
                    Text(String(localized: "Studio open · \(st.writes) file changes")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Stop the Studio") { app.userModules.stopStudio() }.controlSize(.small)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.pink.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.pink.opacity(0.35)))
        }
    }
}
