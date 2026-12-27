import SwiftUI
import LighthouseKit
import LighthouseReplayKit

/// Settings › Modules: the services Lighthouse installs next to itself (helper, DPI Bypass, Replay Buffer, PharOS Connect), what each
/// is for, its state and build, and Install / Update / Remove for each.
struct ModulesSettings: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirm: ModuleUpdates.Module?
    @ViewState private var showHelperInfo = false

    var body: some View {
        VStack(spacing: 0) {
        SettingsUpdateCards(showsAppUpdate: false)
        Form {
            Section {
                Text("Services are small programs some modules install next to Lighthouse. A service is removed together with the last module that uses it; modules are added and removed in the Modules window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(ModuleUpdates.Module.allCases) { m in
                Section { row(m) }
            }
            Section {
                Text("The helper service and DPI Bypass run with administrator rights, so installing, updating or removing them asks for your Mac password. Your password is not passed to Lighthouse.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            switch confirm {
            case .helper: Button("Remove", role: .destructive) { Task { _ = await app.helper.uninstall() } }
            case .dpi: Button("Remove", role: .destructive) { Task { _ = await app.dpi.uninstall() } }
            case .replay:
                Button("Remove, Keep Clips", role: .destructive) { Task { await app.replay.uninstall(deleteRecordings: false) } }
                Button("Remove and Move Clips to Trash", role: .destructive) { Task { await app.replay.uninstall(deleteRecordings: true) } }
            case .connect: Button("Remove", role: .destructive) { Task { await app.connect.uninstall() } }
            case nil: EmptyView()
            }
        } message: {
            Text(confirmMessage)
        }
    }

    @ViewBuilder private func row(_ m: ModuleUpdates.Module) -> some View {
        let mu = app.modules
        let installed = isInstalled(m)
        let busy = mu.anyBusy || mu.appUpdateBusy
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol(m))
                .font(.title2).foregroundStyle(installed ? Color.accentColor : .secondary)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(m.title).font(.headline)
                    Text(statusText(m)).font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(statusColor(m).opacity(0.18)))
                        .foregroundStyle(statusColor(m))
                }
                Text(purpose(m)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Used by: \(m.sections.map(\.title).joined(separator: ", "))").font(.caption2).foregroundStyle(.tertiary)
                if let b = buildText(m) { Text(b).font(.caption2).foregroundStyle(.tertiary).monospacedDigit() }
                if mu.pending.contains(m) {
                    Text("What's new: \(m.notes)").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let err = error(m) {
                    Label(err, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if working(m) {
                    ProgressView().controlSize(.small)
                } else if !installed {
                    Button("Install") { install(m) }.buttonStyle(.borderedProminent).disabled(busy)
                } else {
                    if mu.pending.contains(m) {
                        Button("Update") { install(m) }.buttonStyle(.borderedProminent).tint(.orange).disabled(busy)
                    } else {
                        Button("Reinstall") { install(m) }.disabled(busy)
                    }
                    Button("Remove…", role: .destructive) { confirm = m }.disabled(busy)
                }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Per module

    private func isInstalled(_ m: ModuleUpdates.Module) -> Bool {
        switch m {
        case .helper: return app.helper.isInstalled
        case .dpi: return app.dpi.isInstalled
        case .replay: return app.replay.isInstalled
        case .connect: return app.connect.isInstalled
        }
    }

    private func working(_ m: ModuleUpdates.Module) -> Bool {
        if app.modules.running && app.modules.current == m { return true }
        switch m {
        case .helper: return app.helper.status == .installing
        case .dpi: return app.dpi.busy
        case .replay: return app.replay.busy
        case .connect: return app.connect.busy
        }
    }

    private func install(_ m: ModuleUpdates.Module) {
        Task {
            switch m {
            case .helper: _ = await app.helper.install()
            case .dpi: _ = await app.dpi.install()
            case .replay: _ = await app.replay.install()
            case .connect: await app.connect.install()
            }
        }
    }

    private func symbol(_ m: ModuleUpdates.Module) -> String {
        switch m {
        case .helper: return "lock.shield"
        case .dpi: return "globe.europe.africa"
        case .replay: return "record.circle"
        case .connect: return "desktopcomputer.and.macbook"
        }
    }

    private func purpose(_ m: ModuleUpdates.Module) -> String {
        switch m {
        case .helper: return String(localized: "Per-app internet blocking and speed limits, which app connects where (even behind a VPN), system process management and live file activity.")
        case .dpi: return String(localized: "Gets around DPI-based internet blocks without a VPN. Works even when Lighthouse is closed.")
        case .replay: return String(localized: "Keeps the last minutes of your screen ready and saves them with a shortcut. Runs in the background.")
        case .connect: return String(localized: "Shares mouse, keyboard, clipboard and files with the computers beside this Mac. Works even when Lighthouse is closed.")
        }
    }

    private func statusText(_ m: ModuleUpdates.Module) -> String {
        if !isInstalled(m) { return String(localized: "Not installed") }
        if app.modules.pending.contains(m) { return app.modules.isRequired(m) ? String(localized: "Update needed") : String(localized: "Update available") }
        switch m {
        case .helper: return app.helper.isConnected ? String(localized: "Running") : app.helper.status.title
        case .dpi: return app.dpi.state.title
        case .replay: return app.replay.state.title
        case .connect: return app.connect.state.title
        }
    }

    private func statusColor(_ m: ModuleUpdates.Module) -> Color {
        if !isInstalled(m) { return .secondary }
        if app.modules.pending.contains(m) { return .orange }
        switch m {
        case .helper: return app.helper.isConnected ? .green : .orange
        case .dpi: return app.dpi.state == .running ? .green : (app.dpi.state == .disabled ? .secondary : .orange)
        case .replay: return app.replay.state == .running ? .green : (app.replay.state == .disabled ? .secondary : .orange)
        case .connect: return app.connect.isRunning ? .green : .orange
        }
    }

    private func buildText(_ m: ModuleUpdates.Module) -> String? {
        guard isInstalled(m) else { return nil }
        let installed: Int?
        let bundled: Int
        switch m {
        case .helper: installed = app.helper.isConnected ? (app.helper.helperBuild ?? 1) : nil; bundled = WT.helperBuild
        case .dpi: installed = app.dpi.installedBuild > 0 ? app.dpi.installedBuild : nil; bundled = DPI.serviceBuild
        case .replay: installed = app.replay.installedBuild > 0 ? app.replay.installedBuild : nil; bundled = Replay.serviceBuild
        case .connect: installed = app.connect.isRunning ? app.connect.status.build : nil; bundled = Connect.serviceBuild
        }
        guard let installed else { return nil }
        return installed < bundled
            ? String(localized: "Build \(String(installed)) installed, \(String(bundled)) available")
            : String(localized: "Build \(String(installed))")
    }

    private func error(_ m: ModuleUpdates.Module) -> String? {
        switch m {
        case .helper: return app.helper.installError.map { String(localized: "The last installation could not be completed: \($0)") }
        case .dpi: return app.dpi.actionError
        case .replay: return app.replay.actionError
        case .connect: return app.connect.actionError
        }
    }

    private var confirmTitle: String {
        switch confirm {
        case .helper: return String(localized: "Remove the helper service?")
        case .dpi: return String(localized: "Remove the DPI Bypass service?")
        case .replay: return String(localized: "Remove Replay Buffer?")
        case .connect: return String(localized: "Remove PharOS Connect?")
        case nil: return ""
        }
    }

    private var confirmMessage: String {
        switch confirm {
        case .helper: return String(localized: "All internet rules and domain blocks stop working.")
        case .dpi: return String(localized: "The service, its settings and firewall rules are deleted from the system. You can reinstall it at any time.")
        case .replay: return String(localized: "These are deleted from the system: the service program, its login item, settings, buffer, logs and the screen recording / microphone permissions in macOS.")
        case .connect: return String(localized: "The service, its settings, the known computers and its permission in macOS are deleted. The other computers have to be asked again.")
        case nil: return ""
        }
    }
}
