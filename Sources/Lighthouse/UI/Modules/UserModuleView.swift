import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The screen of a script module: its header (name, version, permissions), what its `render()` draws, and for
/// development folders a console with its log and errors.
struct UserModuleView: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule
    @ViewState private var showConsole = false
    @ViewState private var showTrust = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    UserModuleHeader(module: module, showConsole: $showConsole, showTrust: $showTrust)
                    StudioStrip(module: module)
                    if showTrust { ModuleTrustCard(module: module) }
                    Color.clear.frame(height: 0)
                        .onChange(of: DemoCaption.shared.trustCard) { _, _ in showTrust = true }
                        .onAppear { if WT.isDemo && DemoCaption.shared.trustCard > 0 { showTrust = true } }
                    content
                }
                .padding(24)
            }
            .scrollContentBackground(.hidden)
            if showConsole {
                ModuleConsole(module: module)
                    .frame(height: 230)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: showConsole)
        .onAppear { if module.isDev && module.errorCount > 0 { showConsole = true } }
    }

    @ViewBuilder private var content: some View {
        switch module.status {
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 10) {
                ModuleErrorBox(text: msg)
                HStack {
                    Button("Show Console") { showConsole = true }
                    Button("Reload") { app.userModules.reload(module) }
                }
                .controlSize(.small)
            }
        case .building:
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Building the native part…").foregroundStyle(.secondary) }
        case .starting where module.node == nil:
            HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Starting…").foregroundStyle(.secondary) }
        case .stopped where module.node == nil:
            Text("Stopped").foregroundStyle(.secondary)
        default:
            if let n = module.node {
                ModuleNodeView(node: n, runtime: module.runtime)
            } else {
                Text("The module drew nothing.").foregroundStyle(.secondary)
            }
        }
    }
}

private struct UserModuleHeader: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule
    @Binding var showConsole: Bool
    @Binding var showTrust: Bool

    var body: some View {
        let man = module.manifest
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                UserModuleIcon(module: module, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(module.name).font(.title2.weight(.bold))
                        if let v = man?.version { Text("v\(v)").font(.callout.monospaced()).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 6) {
                        if module.isDev { Pill(text: String(localized: "Development"), color: .orange, symbol: "hammer.fill") }
                        else { Pill(text: String(localized: "Community"), color: .purple, symbol: "person.2.fill") }
                        if man?.perms.native == true {
                            Pill(text: module.prebuilt ? String(localized: "Prebuilt program") : String(localized: "Own program"),
                                 color: .orange, symbol: "cpu")
                                .help(module.prebuilt ? String(localized: "Its program came built with the module; this Mac has no Command Line Tools to build it from its code.")
                                      : String(localized: "Its native part runs as its own program, built on this Mac from its Swift code."))
                        }
                        if let a = man?.author, !a.isEmpty { Text(a).font(.caption).foregroundStyle(.secondary) }
                        if let d = man?.description { Text("· \(d)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                Spacer(minLength: 10)
                HStack(spacing: 8) {
                    Button { showConsole.toggle() } label: {
                        Label(module.errorCount > 0 ? String(localized: "Console (\(module.errorCount))") : String(localized: "Console"),
                              systemImage: "terminal")
                    }
                    .tint(module.errorCount > 0 ? .orange : nil)
                    Button { showTrust.toggle() } label: {
                        Label("Trust Card", systemImage: module.review.map { $0.risk == .low ? "checkmark.shield.fill" : "exclamationmark.shield.fill" } ?? "shield")
                    }
                    .tint(module.review.map { $0.risk == .low ? Color.green : $0.risk == .medium ? .orange : .red })
                    Button { app.userModules.reload(module) } label: { Label("Reload", systemImage: "arrow.clockwise") }
                    ModuleFolderMenu(module: module)
                }
                .controlSize(.small)
            }
            if let man { ModulePermissionTags(perms: man.perms) }
        }
    }
}

struct UserModuleIcon: View {
    let module: UserModule
    var size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill((module.manifest?.tint ?? .wtAccent).gradient)
                .frame(width: size, height: size)
            Image(systemName: module.symbol).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
        }
    }
}

/// Open the folder in an editor / Finder, copy its path (for Claude Code), export a `.lhmodule`.
struct ModuleFolderMenu: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule

    var body: some View {
        Menu {
            ForEach(Self.editors, id: \.0) { e in
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: e.0) {
                    Button(String(localized: "Open in \(e.1)")) {
                        NSWorkspace.shared.open([module.folder], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([module.folder]) }
            Button("Copy Folder Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(module.folder.path, forType: .string)
                app.flash(String(localized: "Folder path copied"))
            }
            Divider()
            Button("Export as .lhmodule…") { export() }
        } label: {
            Label("Folder", systemImage: "folder")
        }
        .menuStyle(.button)
        .fixedSize()
    }

    static let editors: [(String, String)] = [
        ("com.microsoft.VSCode", "VS Code"), ("com.todesktop.230313mzl4w4u92", "Cursor"), ("com.exafunction.windsurf", "Windsurf"),
        ("com.apple.dt.Xcode", "Xcode"), ("dev.zed.Zed", "Zed"),
    ]

    private func export() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(module.name) \(module.manifest?.version ?? "").lhmodule"
        p.allowedContentTypes = [UTType(filenameExtension: "lhmodule") ?? .zip]
        guard p.runModal() == .OK, let url = p.url else { return }
        if let err = app.userModules.export(module, to: url) { app.flash(String(localized: "Export failed: \(err)"), ok: false) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

/// A module's permissions as tags; sending data out is orange.
struct ModulePermissionTags: View {
    var perms: ModulePermissions
    var highlight: Set<ModulePermissionTag> = []

    var body: some View {
        let tags = perms.tags
        if tags.isEmpty {
            Label("Needs no permission", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green)
        } else {
            FlowLayout(spacing: 6) {
                ForEach(tags) { t in
                    let c: Color = t.isRisk ? .orange : .blue
                    HStack(spacing: 3) {
                        Text("#").fontWeight(.bold).opacity(0.7)
                        Text(t.title)
                        if highlight.contains(t) { Text("NEW").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 3).background(Capsule().fill(c.opacity(0.3))) }
                    }
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                    .foregroundStyle(c)
                    .background(Capsule().fill(c.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(c.opacity(highlight.contains(t) ? 0.7 : 0)))
                    .help(t.explanation)
                }
            }
        }
    }
}

/// The module's log: console.log output, warnings, errors with their line.
struct ModuleConsole: View {
    let module: UserModule

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Console", systemImage: "terminal").font(.callout.weight(.semibold))
                Text(module.isDev ? String(localized: "Saving a file in the folder reloads the module.") : "")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if module.counters.workerPID != nil {
                    Text(String(localized: "Program: \(Fmt.bytes(Int64(module.counters.workerMemory))) · \(String(format: "%.1f", Double(module.counters.workerCPUNanos) / 1e9)) s CPU"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if module.counters.requests > 0 || module.counters.blocked > 0 {
                    Text(String(localized: "\(module.counters.requests) requests · \(module.counters.blocked) blocked"))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button("Clear") { module.logs.removeAll() }.controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            Divider().opacity(0.5)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if module.logs.isEmpty {
                            Text("Nothing logged yet. console.log() writes here.").font(.caption).foregroundStyle(.tertiary).padding(.top, 6)
                        }
                        ForEach(module.logs) { l in
                            HStack(alignment: .top, spacing: 8) {
                                Text(l.time, format: .dateTime.hour().minute().second()).foregroundStyle(.tertiary)
                                Text(l.text).foregroundStyle(color(l.level)).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .id(l.id)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: module.logs.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .background(Color.black.opacity(0.25))
    }

    private func color(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .orange
        case "info": return .blue
        case "debug": return .secondary
        default: return .primary
        }
    }
}
