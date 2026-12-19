import SwiftUI
import AppKit

/// First-run guide: explains what Lighthouse can do and walks through every permission it needs. On the first run every
/// permission is required: the guide cannot be closed or skipped until all of them are granted. Opened again later
/// (Settings, menu) it can be closed.
struct OnboardingView: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var page = 0
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if page == 0 { welcome } else { permissions }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.4)
            HStack {
                if page == 1 { Button("Back") { withAnimation(.snappy) { page = 0 } } }
                Spacer()
                if page == 0 {
                    Button("Continue") { withAnimation(.snappy) { page = 1 } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    if !allGranted {
                        Text(String(localized: "\(missingCount) of \(requiredCount) permissions left")).font(.callout).foregroundStyle(.secondary)
                    }
                    if app.prefs.onboardingDone && !allGranted {
                        Button("Close") { dismiss() }
                    }
                    Button("Get Started") { finish() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!allGranted)
                }
            }
            .padding(16)
        }
        .frame(width: 720, height: 620)
        .background(BackdropView())
        .interactiveDismissDisabled(!app.prefs.onboardingDone)
        .onAppear { app.permissions.refresh(); app.permissions.refreshAppManagement(probe: true) }
        .onReceive(timer) { _ in app.permissions.refresh() }
    }

    private var grants: [Bool] {
        let p = app.permissions
        return [p.fullDiskAccess == .granted, app.helper.isConnected, p.notifications == .granted, p.bluetooth == .granted, p.appManagement == .granted]
    }
    private var requiredCount: Int { grants.count }
    private var missingCount: Int { grants.filter { !$0 }.count }
    private var allGranted: Bool { WT.isDemo || missingCount == 0 }

    func finish() {
        guard allGranted else { return }
        app.prefs.onboardingDone = true
        dismiss()
    }

    private var appManagementText: String {
        switch app.permissions.selfUpdateBlock {
        case .translocated, .noWriteAccess: return SelfUpdateCheck.message(app.permissions.selfUpdateBlock) ?? ""
        default: return String(localized: "So Lighthouse can install its own updates. macOS protects apps downloaded from the internet: in Settings, turn on Lighthouse under App Management.")
        }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            ZStack {
                RadarSweep().frame(width: 170, height: 170)
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92)
            }
            Text("Welcome to Lighthouse").font(.largeTitle.weight(.bold))
            Text("Your Mac's control tower. It watches your internet, CPU, disk, devices and security in one place, explains in plain words what is happening and why, and lets you manage it.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
            HStack(spacing: 14) {
                FeatureTile(symbol: "network", color: .blue, title: String(localized: "Network"), text: String(localized: "Which app sends how much data where; even behind a VPN"))
                FeatureTile(symbol: "gauge.with.dots.needle.67percent", color: .orange, title: String(localized: "Performance"), text: String(localized: "Everything that slows the Mac down, with the reason"))
                FeatureTile(symbol: "internaldrive.fill", color: .purple, title: String(localized: "Storage"), text: String(localized: "Ring map, previews and safe cleanup"))
                FeatureTile(symbol: "shield.lefthalf.filled", color: .red, title: String(localized: "Security"), text: String(localized: "Suspicious startup items, extensions, permissions"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .padding(.top, 30)
    }

    private var permissions: some View {
        let p = app.permissions
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Permissions Lighthouse needs").font(.title2.weight(.bold))
                Text("Lighthouse needs all of these to work. Grant each one to continue. Lighthouse never sends your data anywhere.")
                    .font(.callout).foregroundStyle(.secondary)
                PermissionRow(symbol: "externaldrive.fill.badge.checkmark", color: .purple, title: String(localized: "Full Disk Access"),
                              text: String(localized: "To map the whole disk and read privacy permissions and security settings. In Settings, add Lighthouse to the list and turn it on."),
                              granted: p.fullDiskAccess == .granted, action: String(localized: "Open Settings")) { PermissionCenter.openSettings("fda") }
                PermissionRow(symbol: "lock.shield.fill", color: .green, title: String(localized: "Helper Service (administrator)"),
                              text: String(localized: "For internet blocking/speed limits, traffic analysis behind a VPN and managing system processes. macOS asks for your password."),
                              granted: app.helper.isConnected, action: app.helper.status == .installing ? String(localized: "Installing…") : String(localized: "Install")) { Task { _ = await app.helper.install() } }
                PermissionRow(symbol: "bell.badge.fill", color: .red, title: String(localized: "Notifications"),
                              text: String(localized: "To tell you when the disk fills up, a new app connects to the internet or something suspicious happens."),
                              granted: p.notifications == .granted,
                              action: p.notifications == .denied ? String(localized: "Open Settings") : String(localized: "Allow")) {
                    if p.notifications == .denied { PermissionCenter.openSettings("notifications") } else { p.requestNotifications() }
                }
                PermissionRow(symbol: "dot.radiowaves.left.and.right", color: .teal, title: "Bluetooth",
                              text: String(localized: "For your Bluetooth devices and their batteries, the nearby device radar and the tracker (AirTag etc.) warning."),
                              granted: p.bluetooth == .granted,
                              action: p.bluetooth == .notDetermined ? String(localized: "Allow") : String(localized: "Open Settings")) {
                    if p.bluetooth == .notDetermined { app.devices.requestBluetoothAccess() } else { PermissionCenter.openSettings("bluetooth") }
                }
                PermissionRow(symbol: "arrow.down.app.fill", color: .blue, title: String(localized: "App Management (updates)"),
                              text: appManagementText,
                              granted: p.appManagement == .granted,
                              action: p.selfUpdateBlock == .appManagement ? String(localized: "Open Settings") : String(localized: "Check Again")) {
                    if p.selfUpdateBlock == .appManagement { PermissionCenter.openSettings("appManagement") }
                    p.refreshAppManagement(probe: true)
                }
                if app.ai.isAvailable == false {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles").foregroundStyle(.pink)
                        Text("Optional: if you paste your DeepSeek API key into the file shown in Settings › AI, the AI features turn on by themselves.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
        }
    }
}

struct FeatureTile: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color)
            Text(title).font(.headline)
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.cardStroke))
    }
}

struct PermissionRow: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    var granted: Bool
    var action: String
    var perform: () -> Void
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(color.gradient).frame(width: 36, height: 36)
                Image(systemName: symbol).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout.weight(.semibold))
            } else {
                Button(action, action: perform)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(granted ? Color.green.opacity(0.35) : Color.cardStroke))
    }
}

// MARK: - Menu bar

struct MenuBarLabel: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let warn = app.insights.contains { $0.severity >= .warning }
        Image(systemName: warn ? "binoculars.circle.fill" : "binoculars.fill")
    }
}

struct MenuBarView: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let s = app.system.snapshot
        let n = app.network.snapshot
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                let h = app.health
                RingGauge(value: h.ready ? Double(h.overall) / 100 : 0, tint: h.ready ? HealthScore.color(h.overall) : .teal, lineWidth: 5,
                          label: h.ready ? String(h.overall) : "…").frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lighthouse").font(.headline)
                    Text(h.ready ? h.summary : String(localized: "Taking the first measurements…")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if app.network.vpn.active { Pill(text: "VPN", color: .green, symbol: "lock.fill") }
            }
            HStack(spacing: 10) {
                MiniStat(title: String(localized: "Download"), value: Fmt.rate(n.appsInRate), color: .wtDown)
                MiniStat(title: String(localized: "Upload"), value: Fmt.rate(n.appsOutRate), color: .wtUp)
                MiniStat(title: String(localized: "CPU"), value: TR.percent(s.cpuTotal), color: .orange)
                MiniStat(title: String(localized: "Memory"), value: Fmt.memory(s.memory.used), color: .green)
            }
            if let top = app.insights.first(where: { $0.severity >= .warning }) {
                HStack(alignment: .top, spacing: 8) {
                    SeverityIcon(severity: top.severity)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(top.title).font(.caption.weight(.semibold))
                        Text(top.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if app.dpi.isRunning && app.dpi.configLoaded {
                let dpi = app.dpi
                HStack(spacing: 8) {
                    Image(systemName: "globe.europe.africa.fill").foregroundStyle(dpi.isActive ? Color.mint : Color.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("DPI Bypass").font(.caption.weight(.semibold))
                        Text(dpi.isActive ? String(localized: "On · \(dpi.config.scope == .all ? String(localized: "whole device") : String(localized: "chosen apps"))")
                                          : (dpi.status.safeMode ? String(localized: "Stopped in safe mode") : String(localized: "Off")))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { dpi.config.enabled && !dpi.status.safeMode }, set: { dpi.setEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Top internet users").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                ForEach(app.network.apps.filter { !$0.isVPNCarrier && $0.totalRate > 0 }.sorted { $0.totalRate > $1.totalRate }.prefix(3)) { a in
                    HStack { AppIconView(path: a.path, size: 16); Text(a.name).font(.caption).lineLimit(1); Spacer(); Text(Fmt.rate(a.totalRate)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Text("Top CPU users").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
                ForEach(app.processes.groups.sorted { $0.cpu > $1.cpu }.prefix(3)) { g in
                    HStack { AppIconView(path: g.path, size: 16); Text(g.name).font(.caption).lineLimit(1); Spacer(); Text(TR.percent(g.cpu)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
            }
            if let rel = app.updater.available {
                Button { app.updater.install() } label: { Label("Update: \(rel.version) (\(String(rel.build)))", systemImage: "arrow.down.circle.fill") }
                    .buttonStyle(.borderedProminent).tint(.green)
            }
            Divider()
            HStack {
                Button("Open Lighthouse") { openWindow(id: "main"); NSApp.activate() }.buttonStyle(.borderedProminent)
                Spacer()
                Button("Quit") { app.quitNow() }
            }
        }
        .padding(14)
        .frame(width: 330)
    }
}

struct MiniStat: View {
    var title: String
    var value: String
    var color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
