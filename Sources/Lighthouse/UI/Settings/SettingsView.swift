import SwiftUI
import AppKit
import LighthouseKit

enum SettingsTab: Hashable { case general, modules, ai, updates, data }

/// Which Settings tab to show; the sidebar's gear button sets it before opening the window.
@MainActor @Observable final class SettingsNav {
    static let shared = SettingsNav()
    var tab: SettingsTab = .general
}

struct SettingsView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        @Bindable var nav = SettingsNav.shared
        TabView(selection: $nav.tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            ModulesSettings().tabItem { SettingsTabIcon(title: "Services", symbol: "shippingbox", marked: !app.modules.pending.isEmpty) }
                .tag(SettingsTab.modules)
            AISettings().tabItem { Label("AI and MCP", systemImage: "sparkles") }.tag(SettingsTab.ai)
            UpdateSettings().tabItem {
                SettingsTabIcon(title: "Updates", symbol: "arrow.down.circle", marked: app.updater.available != nil || !app.modules.pending.isEmpty)
            }
            .tag(SettingsTab.updates)
            DataSettings().tabItem { Label("Data", systemImage: "externaldrive") }.tag(SettingsTab.data)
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
                Toggle("Start Lighthouse at login", isOn: $prefs.launchAtLogin)
                Toggle("Show in menu bar", isOn: $prefs.showMenuBar)
                Toggle("Show the launch animation (control tower)", isOn: $prefs.launchAnimation)
                Text("With the menu bar on, Lighthouse keeps watching even if you close the window.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Notifications") {
                Toggle("Notify about smart findings (e.g. disk filling up, VPN leak)", isOn: $prefs.notifyInsights)
                Toggle("Notify when a new app connects to the internet", isOn: $prefs.notifyNewApps)
                Button("Open Notification Settings") { PermissionCenter.openSettings("notifications") }
            }
            Section("Permissions") {
                Button("Open Permissions and Setup Assistant") { app.showOnboarding = true; NSApp.activate() }
            }
            UninstallSection()
        }
        .formStyle(.grouped)
    }
}

/// The last section of General: removes Lighthouse, its modules and every trace of them (`FullUninstall`).
struct UninstallSection: View {
    @ViewState private var showSheet = false
    var body: some View {
        Section("Uninstall") {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "trash.circle").font(.title2).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remove Lighthouse from this Mac").font(.callout.weight(.semibold))
                    Text("Removes the app, every module (helper, DPI Bypass, Replay Buffer, PharOS Connect, Analysis Lab) and everything they left behind: settings, data, logs, rules and permissions.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Uninstall…", role: .destructive) { showSheet = true }
                    .disabled(WT.isDemo)
            }
            .padding(.vertical, 2)
        }
        .sheet(isPresented: $showSheet) { SelfUninstallSheet() }
    }
}

struct SelfUninstallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var trashClips = false
    private var job: FullUninstall { FullUninstall.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title).foregroundStyle(.red)
                Text("Uninstall Lighthouse completely?").font(.title3.weight(.semibold))
            }
            Text("These are deleted for good and cannot be undone:").font(.callout)
            VStack(alignment: .leading, spacing: 5) {
                item("app.badge", String(localized: "The Lighthouse app and its login item"))
                item("lock.shield", String(localized: "The helper service: internet rules, speed limits, domain blocks in /etc/hosts, firewall rules"))
                item("globe.europe.africa", String(localized: "The DPI Bypass service, its settings and firewall rules"))
                item("record.circle", String(localized: "Replay Buffer: the service, its buffer and settings"))
                item("desktopcomputer.and.macbook", String(localized: "PharOS Connect: the service and the known computers"))
                item("shippingbox", String(localized: "Analysis Lab: the virtual Mac and its reports"))
                item("folder", String(localized: "All data: usage history, activity log, Install Detective reports and undo copies, the AI key"))
                item("doc.text", String(localized: "Logs, caches, preferences and crash reports"))
                item("hand.raised", String(localized: "Privacy permissions granted to Lighthouse, and its entries in Claude's MCP settings"))
            }
            Toggle("Also move my Replay clips to the Trash", isOn: $trashClips)
            Text("Without it, your clips stay in their folder. Startup items you turned off with Lighthouse stay off.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if FullUninstall.shared.rootTracesExist {
                Text("macOS asks for your password once, to remove the services that run with administrator rights.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let err = job.error {
                Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if job.running {
                    ProgressView().controlSize(.small)
                    Text(job.step).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(job.running)
                Button("Uninstall Lighthouse", role: .destructive) { Task { await job.run(trashClips: trashClips) } }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(job.running)
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func item(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
        }
    }
}

/// Interface language: English (default) or Turkish; applied at once, no restart.
struct LanguageSection: View {
    @ViewState private var chosen = AppLanguage.loaded
    var body: some View {
        Section("Language") {
            Picker("Language", selection: $chosen) {
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .onChange(of: chosen) { _, new in if new != AppLanguage.loaded { AppLanguage.choose(new) } }
        }
    }
}

struct AISettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmClaude = false
    @ViewState private var claudeResult: String?
    var body: some View {
        @Bindable var prefs = app.prefs
        let bridge = Bundle.main.bundlePath + "/Contents/Helpers/lighthouse-mcp"
        Form {
            Section("DeepSeek") {
                HStack(spacing: 10) {
                    Image(systemName: app.ai.isAvailable ? "checkmark.circle.fill" : "key.slash").foregroundStyle(app.ai.isAvailable ? .green : .secondary).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.ai.isAvailable ? String(localized: "API key found — AI features are on") : String(localized: "No API key — AI features are hidden")).font(.callout.weight(.semibold))
                        Text("Paste your key into this file; Lighthouse notices it within a few seconds:").font(.caption).foregroundStyle(.secondary)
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
                Text("A connected assistant can read Lighthouse's data; but if it wants to quit, block or delete something, an approval card appears in Lighthouse — nothing happens without your approval.")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Command for Claude Code:").font(.caption.weight(.semibold))
                    CopyField(text: "claude mcp add --scope user lighthouse -- \"\(bridge)\"")
                    Text("For the Claude desktop app:").font(.caption.weight(.semibold))
                    HStack {
                        Button("Add to Claude Desktop…") { confirmClaude = true }
                        if let r = claudeResult { Text(r).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Add Lighthouse to the Claude desktop app's MCP settings?", isPresented: $confirmClaude) {
            Button("Add") { claudeResult = ClaudeDesktopConfig.add(bridgePath: bridge) }
        } message: { Text("A \"lighthouse\" entry is added to ~/Library/Application Support/Claude/claude_desktop_config.json (a backup is made first). Restart Claude for it to take effect.") }
    }
}

enum ClaudeDesktopConfig {
    /// An entry a copy from before 1.6.9 added for Claude Desktop runs its old bridge: it is moved to this copy's (with a
    /// backup, as `add` makes). Nothing happens without one.
    static func migrateLegacyEntry(bridgePath: String) {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        guard let d = try? Data(contentsOf: file), let root = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any],
              servers.values.contains(where: { (($0 as? [String: Any])?["command"] as? String)?.hasSuffix("/Contents/Helpers/" + LegacyCleanup.mcpBridgeName) == true })
        else { return }
        _ = add(bridgePath: bridgePath)
    }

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
        // An entry made by a copy from before 1.6.9 points at its old bridge: replaced.
        for (k, v) in servers where ((v as? [String: Any])?["command"] as? String)?.hasSuffix("/Contents/Helpers/" + LegacyCleanup.mcpBridgeName) == true {
            servers.removeValue(forKey: k)
        }
        servers["lighthouse"] = ["command": bridgePath, "args": [String]()]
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
        VStack(spacing: 0) {
        SettingsUpdateCards()
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lighthouse \(UpdateManager.currentVersion) (\(UpdateManager.currentBuild))").font(.headline)
                        Text(stateText(u.state)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if u.available == nil { Button("Check Now") { u.check() } }
                }
                Toggle("Check for updates automatically", isOn: Binding(get: { prefs.autoCheckUpdates }, set: { on in prefs.autoCheckUpdates = on; app.updater.setAutoCheck(on) }))
                Text("Every 10 minutes while Lighthouse is open, and when the Mac wakes.").font(.caption).foregroundStyle(.secondary)
            }
            if u.isDismissed || app.modules.isDismissed {
                Section {
                    HStack {
                        Text("You chose Not Now: the sidebar doesn't remind you of these updates.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Remind Me in the Sidebar") { u.undismiss(); app.modules.undismiss() }
                    }
                }
            }
            if !u.history.isEmpty {
                Section("Release notes") {
                    ForEach(u.history.prefix(12)) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("\(r.isTest ? String(localized: "Test build") : r.version) (\(String(r.build)))\(r.date.map { " · \(SettingsDates.pretty($0))" } ?? "")").font(.callout.weight(.semibold))
                                Spacer()
                                if !r.isTest {
                                    Button { NSWorkspace.shared.open(r.pageURL) } label: { Image(systemName: "arrow.up.right.square") }
                                        .buttonStyle(.borderless).help("See all changes on GitHub")
                                }
                            }
                            ForEach(r.shownNotes, id: \.self) { n in
                                Text("• " + n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        }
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
