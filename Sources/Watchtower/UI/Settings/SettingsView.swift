import SwiftUI
import AppKit
import WatchtowerKit

struct SettingsView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            HelperSettings().tabItem { Label("Helper Service", systemImage: "lock.shield") }
            AISettings().tabItem { Label("AI and MCP", systemImage: "sparkles") }
            UpdateSettings().tabItem { Label("Updates", systemImage: "arrow.down.circle") }
            DataSettings().tabItem { Label("Data", systemImage: "externaldrive") }
        }
        .frame(width: 640, height: 500)
    }
}

struct GeneralSettings: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var prefs = app.prefs
        Form {
            LanguageSection()
            Section("Startup") {
                Toggle("Start Watchtower at login", isOn: $prefs.launchAtLogin)
                Toggle("Show in menu bar", isOn: $prefs.showMenuBar)
                Toggle("Show the launch animation (control tower)", isOn: $prefs.launchAnimation)
                Text("With the menu bar on, Watchtower keeps watching even if you close the window.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Notify about smart findings (e.g. disk filling up, VPN leak)", isOn: $prefs.notifyInsights)
                Toggle("Notify when a new app connects to the internet", isOn: $prefs.notifyNewApps)
                Button("Open Notification Settings") { PermissionCenter.openSettings("notifications") }
            }
            Section("Permissions") {
                Button("Open Permissions and Setup Assistant") { app.showOnboarding = true; NSApp.activate() }
            }
        }
        .formStyle(.grouped)
    }
}

/// Interface language: English (default) or Turkish; applied after a restart.
struct LanguageSection: View {
    @ViewState private var chosen = AppLanguage.current
    var body: some View {
        Section("Language") {
            Picker("Language", selection: $chosen) {
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .onChange(of: chosen) { _, new in AppLanguage.choose(new) }
            if chosen != AppLanguage.loaded {
                HStack {
                    Text("Watchtower needs to restart to switch the language.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restart Now") { AppLanguage.restartForLanguage() }
                }
            }
        }
    }
}

struct HelperSettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    var body: some View {
        let h = app.helper
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: h.isConnected ? "checkmark.shield.fill" : "shield.slash").font(.title).foregroundStyle(h.isConnected ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(h.status.title).font(.headline)
                        Text("The helper service is a small system component that does the jobs needing administrator rights.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("What does it make possible?") {
                Label("Per-app internet blocking and speed limits (macOS firewall)", systemImage: "network.badge.shield.half.filled")
                Label("Which app connects to which site, even behind a VPN (DNS and packet watching)", systemImage: "eye")
                Label("CPU/memory measurement and management of system processes", systemImage: "cpu")
                Label("Live file activity and disabling system startup services", systemImage: "doc.text.magnifyingglass")
            }
            .font(.callout)
            Section {
                HStack {
                    if h.isInstalled {
                        Button("Reinstall / Update") { Task { _ = await h.install() } }
                        Button("Remove…", role: .destructive) { confirmRemove = true }
                    } else {
                        Button("Install Helper Service") { Task { _ = await h.install() } }.buttonStyle(.borderedProminent)
                    }
                    Spacer()
                    if h.status == .installing { ProgressView().controlSize(.small) }
                }
                if h.helperImprovementAvailable {
                    Label("A new version of the helper service is available (\(String(h.helperBuild ?? 1)) → \(String(WT.helperBuild))). Install it with the orange button in the sidebar or with \"Reinstall / Update\".",
                          systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                }
                if let err = h.installError {
                    Label("The last installation could not be completed: \(err)", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Text("Because the helper service runs with root rights, changing it always asks for the administrator password. This keeps other programs on the Mac from quietly gaining administrator rights through Watchtower; your password is not passed to Watchtower. It is asked only when the helper service itself changes; most app updates don't ask.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove the helper service?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { _ = await h.uninstall() } }
        } message: { Text("All internet rules and domain blocks stop working.") }
    }
}

struct AISettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmClaude = false
    @ViewState private var claudeResult: String?
    var body: some View {
        @Bindable var prefs = app.prefs
        let bridge = Bundle.main.bundlePath + "/Contents/Helpers/watchtower-mcp"
        Form {
            Section("DeepSeek") {
                HStack(spacing: 10) {
                    Image(systemName: app.ai.isAvailable ? "checkmark.circle.fill" : "key.slash").foregroundStyle(app.ai.isAvailable ? .green : .secondary).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.ai.isAvailable ? String(localized: "API key found — AI features are on") : String(localized: "No API key — AI features are hidden")).font(.callout.weight(.semibold))
                        Text("Paste your key into this file; Watchtower notices it within a few seconds:").font(.caption).foregroundStyle(.secondary)
                        Text(AIPrivacy.path(WT.deepSeekKeyFile.path)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                HStack {
                    Button("Open File") { app.ai.ensureKeyFile(); NSWorkspace.shared.open(WT.deepSeekKeyFile) }
                    Button("Show in Finder") { app.ai.ensureKeyFile(); NSWorkspace.shared.activateFileViewerSelecting([WT.deepSeekKeyFile]) }
                }
                Toggle("Also send file sizes and dates (more accurate scoring)", isOn: $prefs.aiSendSizes)
                Text("What's sent: file/folder names (home folder as \"~\"), sizes, dates and measurements. File contents are never sent.").font(.caption).foregroundStyle(.secondary)
            }
            Section("MCP (Claude and other AI assistants)") {
                Toggle("Allow MCP connections", isOn: Binding(get: { prefs.mcpEnabled }, set: { on in prefs.mcpEnabled = on; if on { app.startAgentServer() } else { app.stopAgentServer() } }))
                HStack {
                    Circle().fill(app.agentServer != nil ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(app.agentServer != nil ? String(localized: "Ready · \(app.agentServer?.clientCount ?? 0) assistants connected") : String(localized: "Off")).font(.callout)
                }
                Text("A connected assistant can read Watchtower's data; but if it wants to quit, block or delete something, an approval card appears in Watchtower — nothing happens without your approval.")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Command for Claude Code:").font(.caption.weight(.semibold))
                    CopyField(text: "claude mcp add --scope user watchtower -- \"\(bridge)\"")
                    Text("For the Claude desktop app:").font(.caption.weight(.semibold))
                    HStack {
                        Button("Add to Claude Desktop…") { confirmClaude = true }
                        if let r = claudeResult { Text(r).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Add Watchtower to the Claude desktop app's MCP settings?", isPresented: $confirmClaude) {
            Button("Add") { claudeResult = ClaudeDesktopConfig.add(bridgePath: bridge) }
        } message: { Text("A \"watchtower\" entry is added to ~/Library/Application Support/Claude/claude_desktop_config.json (a backup is made first). Restart Claude for it to take effect.") }
    }
}

enum ClaudeDesktopConfig {
    static func add(bridgePath: String) -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude")
        let file = dir.appendingPathComponent("claude_desktop_config.json")
        var root: [String: Any] = [:]
        if let d = try? Data(contentsOf: file) {
            guard let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return String(localized: "The existing settings file could not be read; it was not changed.") }
            root = obj
            try? d.write(to: dir.appendingPathComponent("claude_desktop_config.backup-\(Int(Date().timeIntervalSince1970)).json"))
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        servers["watchtower"] = ["command": bridgePath, "args": [String]()]
        root["mcpServers"] = servers
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
            return String(localized: "Added. Restart Claude.")
        } catch {
            return String(localized: "Could not write: \(error.localizedDescription)")
        }
    }
}

struct CopyField: View {
    var text: String
    @ViewState private var copied = false
    var body: some View {
        HStack {
            Text(text).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
            Spacer()
            Button(copied ? String(localized: "Copied") : String(localized: "Copy")) {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))
    }
}

struct UpdateSettings: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var prefs = app.prefs
        let u = app.updater
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Watchtower \(UpdateManager.currentVersion) (\(UpdateManager.currentBuild))").font(.headline)
                        Text(stateText(u.state)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if u.available != nil {
                        Button("Update and Restart") { u.install() }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Check Now") { u.check() }
                    }
                }
                Toggle("Check for updates automatically", isOn: $prefs.autoCheckUpdates)
            }
            if !u.history.isEmpty {
                Section("Release notes") {
                    ForEach(u.history.prefix(12)) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(r.isTest ? String(localized: "Test build") : r.version) (\(String(r.build)))\(r.date.map { " · \(SettingsDates.pretty($0))" } ?? "")").font(.callout.weight(.semibold))
                            ForEach(r.notes, id: \.self) { n in Text("• " + n).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    func stateText(_ s: UpdateManager.State) -> String {
        switch s {
        case .idle: return app.updater.lastCheck.map { String(localized: "Last checked \(TR.ago($0))") } ?? String(localized: "Not checked yet")
        case .checking: return String(localized: "Checking…")
        case .upToDate: return String(localized: "Up to date")
        case .available: return String(localized: "New version ready: \(app.updater.available?.version ?? "")")
        case .downloading(let p): return String(localized: "Downloading \(Int(p * 100))%")
        case .verifying: return String(localized: "Verifying…")
        case .installing: return String(localized: "Installing…")
        case .failed(let e): return String(localized: "Error: \(e)")
        }
    }
}

struct DataSettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var newExclude = ""
    var body: some View {
        @Bindable var prefs = app.prefs
        Form {
            Section("Data folder") {
                Text("Rules, activity history, the network usage database and the DeepSeek key file are kept here. This data stays on your Mac; only when you ask the AI something are names, sizes and dates sent, never file contents.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(AIPrivacy.path(WT.userDataDir.path)).font(.caption.monospaced())
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.open(WT.userDataDir) }
                }
            }
            Section("Excluded from storage scans") {
                ForEach(prefs.excludedScanPaths, id: \.self) { p in
                    HStack {
                        Text(AIPrivacy.path(p)).font(.callout.monospaced())
                        Spacer()
                        Button { prefs.excludedScanPaths.removeAll { $0 == p }; app.storage.excluded = Set(prefs.excludedScanPaths) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Folder path", text: $newExclude).textFieldStyle(.roundedBorder)
                    Button("Choose…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                        if p.runModal() == .OK, let u = p.url { newExclude = u.path }
                    }
                    Button("Add") {
                        let v = (newExclude as NSString).expandingTildeInPath
                        guard !v.isEmpty, !prefs.excludedScanPaths.contains(v) else { return }
                        prefs.excludedScanPaths.append(v); app.storage.excluded = Set(prefs.excludedScanPaths); newExclude = ""
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

enum SettingsDates {
    /// "2026-12-10" from the update feed → "10 Ara 2026".
    static func pretty(_ iso: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: String(iso.prefix(10))) else { return iso }
        return TR.day(d)
    }
}
