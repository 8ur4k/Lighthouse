import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// "DPI Bypass": the switch, the per-app choice, the techniques, secure DNS, a site test and the service itself.
struct DPIView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let dpi = app.dpi
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "DPI Bypass", subtitle: String(localized: "Gets past DPI-based internet blocks without a VPN"),
                             symbol: AppSection.dpi.symbol, tint: AppSection.dpi.tint) {
                    DPIStatePill()
                }
                if let err = dpi.actionError {
                    DPINotice(symbol: "exclamationmark.triangle.fill", color: .orange, title: err, detail: nil) {
                        Button("Close") { dpi.actionError = nil }.buttonStyle(.borderless)
                    }
                }
                switch dpi.state {
                case .notInstalled, .installing:
                    DPIInstallCard()
                case .disabled:
                    DPIDisabledCard()
                case .connecting:
                    Card { HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Connecting to the DPI Bypass service…").foregroundStyle(.secondary) } }
                case .failed(let message):
                    DPIFailedCard(message: message)
                case .running, .outdated:
                    if dpi.state == .outdated || dpi.updateAvailable { DPIUpdateBanner(required: dpi.state == .outdated) }
                    DPIMainCard()
                    // Switched off: nothing below is applied by the service, so it is not shown either.
                    if dpi.configLoaded && dpi.config.enabled {
                        DPIScopeCard()
                        if !dpi.hasSiteLists {
                            // An older service would apply the strong techniques to every site (no site lists there).
                            DPIMethodsLockedCard()
                        } else {
                            DPIMethodsCard()
                            DPISitesCard()
                        }
                        DPIDNSCard()
                    }
                    DPISiteTestCard()
                    if dpi.config.enabled { DPIActivityCard() }
                    DPIServiceCard()
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
    }
}

// MARK: - Pieces

private struct DPIStatePill: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        if dpi.isActive {
            HStack(spacing: 6) { LiveDot(color: .mint); Text("Enabled").font(.callout.weight(.semibold)).foregroundStyle(.mint) }
        } else if dpi.isRunning && dpi.status.safeMode {
            Pill(text: String(localized: "Safe mode"), color: .orange, symbol: "exclamationmark.shield.fill")
        } else if dpi.isRunning {
            Pill(text: String(localized: "Off"), color: .secondary, symbol: "pause.fill")
        } else {
            Pill(text: dpi.state.title, color: .secondary)
        }
    }
}

private struct DPINotice<Actions: View>: View {
    var symbol: String
    var color: Color
    var title: String
    var detail: String?
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(color).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.25)))
    }
}

private extension DPINotice where Actions == EmptyView {
    init(symbol: String, color: Color, title: String, detail: String?) {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}

private struct FeatureRow: View {
    var symbol: String
    var title: String
    var detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.mint).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Not installed / disabled / failed

private struct DPIInstallCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: String(localized: "Install the DPI Bypass service"), symbol: "shippingbox.fill", tint: .mint,
                           subtitle: String(localized: "A small system service that runs independently of Watchtower"))
                VStack(alignment: .leading, spacing: 10) {
                    FeatureRow(symbol: "scissors", title: String(localized: "Packet splitting and reordering"),
                               detail: String(localized: "TLS ClientHello and HTTP requests are split into TCP segments, reordered if needed; the DPI device can't see the site name."))
                    FeatureRow(symbol: "theatermasks.fill", title: String(localized: "ClientHello manipulation (SNI decoy)"),
                               detail: String(localized: "Optionally a fake ClientHello with another site name is sent first; the censor sees it, the real server never gets it."))
                    FeatureRow(symbol: "lock.shield.fill", title: String(localized: "Secure DNS"),
                               detail: String(localized: "DNS lookups go encrypted (DNS-over-HTTPS); blocks made with fake DNS answers are bypassed too."))
                    FeatureRow(symbol: "macwindow.on.rectangle", title: String(localized: "The whole Mac or chosen apps"),
                               detail: String(localized: "It works for the whole device by default; if you like, it applies only to the apps you choose."))
                    FeatureRow(symbol: "power", title: String(localized: "Starts on its own at startup"),
                               detail: String(localized: "It kicks in when the Mac starts, even if you never open Watchtower. You can disable it or remove it completely at any time."))
                }
                HStack {
                    Button {
                        Task { await dpi.install() }
                    } label: {
                        Label(dpi.state == .installing ? String(localized: "Installing…") : String(localized: "Install and Start"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.mint)
                    .disabled(dpi.busy)
                    Text("Your Mac password is asked once during installation. No VPN needed.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DPIDisabledCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Service disabled"), symbol: "pause.circle.fill", tint: .orange,
                           subtitle: String(localized: "DPI Bypass is not running and won't start when the Mac starts either. Your settings are kept."))
                HStack(spacing: 10) {
                    Button {
                        Task { await dpi.install() }
                    } label: { Label("Enable", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).tint(.mint)
                    .disabled(dpi.busy)
                    Button("Remove Completely…", role: .destructive) { confirmRemove = true }
                        .disabled(dpi.busy)
                    Spacer()
                    Text("Your Mac password is asked to enable it.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("Remove the DPI Bypass service?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("The service, its settings and firewall rules are deleted from the system. You can reinstall it at any time.") }
    }
}

private struct DPIFailedCard: View {
    private var app: AppModel { AppModel.shared }
    var message: String
    @ViewState private var confirmRemove = false
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "The service can't be reached"), symbol: "exclamationmark.triangle.fill", tint: .orange, subtitle: message)
                Text("The service is installed but not responding. Reinstalling usually fixes it; your internet works normally meanwhile.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button { Task { await dpi.install() } } label: { Label("Reinstall", systemImage: "arrow.clockwise") }
                        .buttonStyle(.borderedProminent).tint(.mint).disabled(dpi.busy)
                    Button("Disable") { Task { await dpi.disableService() } }.disabled(dpi.busy)
                    Button("Remove…", role: .destructive) { confirmRemove = true }.disabled(dpi.busy)
                }
            }
        }
        .confirmationDialog("Remove the DPI Bypass service?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("The service, its settings and firewall rules are deleted from the system.") }
    }
}

private struct DPIUpdateBanner: View {
    private var app: AppModel { AppModel.shared }
    var required: Bool
    var body: some View {
        let dpi = app.dpi
        DPINotice(symbol: "arrow.down.circle.fill", color: required ? .orange : .mint,
                  title: required ? String(localized: "The DPI Bypass service needs an update") : String(localized: "A new version of the DPI Bypass service is ready"),
                  detail: required ? String(localized: "The installed service is not fully compatible with this Watchtower version.")
                    : String(localized: "This update removes the automatic blocked-site list (it was adding normal sites by mistake); blocked sites already open on the first try with the fake packet. Your Mac password is asked.")) {
            Button(dpi.busy ? String(localized: "Updating…") : String(localized: "Update")) { Task { await dpi.install() } }
                .buttonStyle(.borderedProminent).tint(required ? .orange : .mint).disabled(dpi.busy)
        }
    }
}

// MARK: - Main switch

private struct DPIMainCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmReset = false

    /// The defaults, keeping the main switch as it is.
    private var defaults: DPIConfig {
        var d = DPIConfig()
        d.enabled = app.dpi.config.enabled
        return d
    }
    private var isDefault: Bool { app.dpi.config == defaults }

    var body: some View {
        content
            .confirmationDialog("Reset all DPI Bypass settings to their defaults?", isPresented: $confirmReset) {
                Button("Reset to Defaults", role: .destructive) {
                    let d = defaults
                    app.dpi.update { $0 = d }
                }
            } message: {
                Text("Methods, Secure DNS and start at startup go back to how they were; app lists and hand-added sites are emptied. DPI Bypass stays on.")
            }
    }

    @ViewBuilder private var content: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        Circle().fill((dpi.isActive ? Color.mint : Color.secondary).opacity(0.16)).frame(width: 54, height: 54)
                        Image(systemName: dpi.isActive ? "shield.lefthalf.filled" : "shield.slash")
                            .font(.system(size: 24, weight: .semibold)).foregroundStyle(dpi.isActive ? Color.mint : Color.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(dpi.isActive ? String(localized: "DPI Bypass is on") : (s.safeMode ? String(localized: "Stopped in safe mode") : String(localized: "DPI Bypass is off")))
                                .font(.title3.weight(.semibold))
                            DPIInfoButton(title: "DPI Bypass", info: .main)
                        }
                        Text(headline).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { dpi.config.enabled && !s.safeMode }, set: { dpi.setEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.large).labelsHidden()
                        .disabled(!dpi.configLoaded)
                }
                if s.safeMode {
                    DPINotice(symbol: "exclamationmark.shield.fill", color: .orange, title: String(localized: "Safe mode"),
                              detail: s.safeReason ?? String(localized: "DPI Bypass was stopped so your internet isn't affected.")) {
                        Button("Try Again") { dpi.setEnabled(true) }.buttonStyle(.borderedProminent).tint(.orange)
                    }
                }
                if let e = s.error {
                    DPINotice(symbol: "xmark.octagon.fill", color: .red, title: String(localized: "DPI Bypass could not be started"), detail: e)
                }
                ForEach(s.warnings, id: \.self) { w in
                    DPINotice(symbol: "exclamationmark.triangle.fill", color: .yellow, title: w, detail: nil)
                }
                if dpi.isActive || s.total > 0 {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        StatTile(title: String(localized: "Relayed connections"), value: Fmt.count(s.total), subtitle: String(localized: "Open now: \(Fmt.count(s.relayActive))"),
                                 symbol: "arrow.left.arrow.right", tint: .mint)
                        StatTile(title: String(localized: "With a method applied"), value: Fmt.count(s.desynced),
                                 subtitle: s.retries > 0 ? String(localized: "Retried with another method: \(Fmt.count(s.retries)) · opened: \(Fmt.count(s.retryWins))")
                                    : (s.untouched > 0 ? "Dokunulmayan: \(Fmt.count(s.untouched))" : String(localized: "All HTTPS/HTTP connections")),
                                 symbol: "scissors", tint: .teal)
                        StatTile(title: String(localized: "Data relayed"), value: Fmt.bytes(s.bytesDown + s.bytesUp),
                                 subtitle: "↓ \(Fmt.bytes(s.bytesDown))  ↑ \(Fmt.bytes(s.bytesUp))", symbol: "externaldrive.connected.to.line.below", tint: .blue)
                        StatTile(title: String(localized: "Secure DNS"), value: dpi.config.secureDNS ? Fmt.count(s.dnsViaDoH) : String(localized: "Off"),
                                 subtitle: dpi.config.secureDNS ? (s.dnsAvgMs > 0 ? String(localized: "encrypted lookups · avg. \(String(s.dnsAvgMs)) ms") : String(localized: "encrypted lookups")) : String(localized: "DNS goes as is"),
                                 symbol: "lock.shield", tint: .indigo)
                    }
                }
                Divider().opacity(0.4)
                DPISwitchRow(title: String(localized: "Start automatically when the Mac starts"),
                             detail: String(localized: "DPI Bypass kicks in on its own at startup, even if you don't open Watchtower."),
                             info: .startAtBoot,
                             isOn: Binding(get: { dpi.config.startAtBoot }, set: { v in dpi.update { $0.startAtBoot = v } }))
                .disabled(!dpi.configLoaded)
                HStack(spacing: 10) {
                    verificationLabel
                    Spacer()
                    if dpi.configLoaded && dpi.config.enabled {
                        Button { confirmReset = true } label: { Label("Reset to Defaults", systemImage: "arrow.counterclockwise") }
                            .disabled(isDefault)
                            .help(isDefault ? String(localized: "All settings are already at their defaults") : String(localized: "Resets all DPI Bypass settings to how they were"))
                    }
                    Button {
                        Task { await dpi.verify() }
                    } label: {
                        if s.verifying { ProgressView().controlSize(.small) } else { Label("Verify", systemImage: "checkmark.seal") }
                    }
                    .disabled(!dpi.isActive || s.verifying)
                    .help("Tests with a trial connection that traffic really goes through DPI Bypass")
                }
            }
        }
    }

    private var headline: String {
        let dpi = app.dpi
        let s = dpi.status
        if dpi.isActive {
            let scope = dpi.config.scope == .all ? String(localized: "For the whole Mac,") : String(localized: "For the chosen apps,")
            return String(localized: "\(scope) HTTPS and HTTP connections are sent with DPI bypass methods.")
        }
        if s.safeMode { return String(localized: "A problem was detected; traffic goes directly.") }
        if dpi.config.enabled { return String(localized: "Starting…") }
        return String(localized: "Connections go as they are. Use the switch to turn it on.")
    }

    @ViewBuilder private var verificationLabel: some View {
        let s = app.dpi.status
        if let msg = s.verificationMessage {
            HStack(spacing: 6) {
                Image(systemName: s.verificationOK == true ? "checkmark.circle.fill" : (s.verificationOK == false ? "xmark.circle.fill" : "questionmark.circle"))
                    .foregroundStyle(s.verificationOK == true ? Color.green : (s.verificationOK == false ? Color.red : Color.secondary))
                VStack(alignment: .leading, spacing: 0) {
                    Text(msg).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if let t = s.verificationTime { Text(TR.ago(t)).font(.caption2).foregroundStyle(.tertiary) }
                }
            }
        } else {
            Text("A few seconds after it turns on, the service tests itself automatically.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Scope (whole Mac / selected apps)

private struct DPIScopeCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let dpi = app.dpi
        let scope = dpi.config.scope
        let list = scope == .all ? dpi.config.excludedApps : dpi.config.includedApps
        Card {
            VStack(alignment: .leading, spacing: 12) {
                DPICardHeader(title: String(localized: "Apps"), symbol: "macwindow.on.rectangle", tint: .mint,
                              subtitle: scope == .all ? String(localized: "DPI Bypass works for the whole device, except the apps listed.") : String(localized: "DPI Bypass applies only to the apps listed."),
                              info: .scope)
                SegPicker(Binding(get: { dpi.config.scope }, set: { v in dpi.update { $0.scope = v } }),
                          [(DPIScope.all, String(localized: "Whole device")), (DPIScope.selected, String(localized: "Chosen apps"))])
                    .frame(maxWidth: 360)

                Text(scope == .all ? String(localized: "Excluded apps") : String(localized: "Apps DPI Bypass applies to"))
                    .font(.subheadline.weight(.semibold))
                if list.isEmpty {
                    Text(scope == .all ? String(localized: "No app is excluded: all apps go through DPI Bypass.")
                                       : String(localized: "No app chosen yet: no method is applied to any connection right now."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(list) { a in
                            HStack(spacing: 10) {
                                AppIconView(path: a.path, size: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(a.name).font(.callout)
                                    Text(a.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Button { remove(a) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain).help("Remove from list")
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button { addFromPanel() } label: { Label("Add App…", systemImage: "plus") }
                    let suggestions = suggestionsList(excluding: Set(list.map(\.path)))
                    if !suggestions.isEmpty {
                        Menu {
                            ForEach(suggestions, id: \.path) { s in
                                Button(s.name) { add([s]) }
                            }
                        } label: { Label("From recently seen", systemImage: "clock") }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                }
                Text("All helper processes of an app (e.g. a browser's network process) are included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func suggestionsList(excluding: Set<String>) -> [DPIApp] {
        var seen = Set<String>()
        var out: [DPIApp] = []
        for a in app.dpi.status.apps where a.key.hasPrefix("/") && !excluding.contains(a.key) && seen.insert(a.key).inserted {
            out.append(DPIApp(name: a.name, path: a.key))
        }
        for a in app.network.apps where (a.path ?? "").hasSuffix(".app") && !a.isVPNCarrier {
            guard let p = a.path, !excluding.contains(p), seen.insert(p).inserted else { continue }
            out.append(DPIApp(name: a.name, path: p))
        }
        return Array(out.prefix(20))
    }

    private func add(_ apps: [DPIApp]) {
        app.dpi.update { c in
            if c.scope == .all { c.excludedApps += apps.filter { n in !c.excludedApps.contains { $0.path == n.path } } }
            else { c.includedApps += apps.filter { n in !c.includedApps.contains { $0.path == n.path } } }
        }
    }

    private func remove(_ a: DPIApp) {
        app.dpi.update { c in
            if c.scope == .all { c.excludedApps.removeAll { $0.path == a.path } } else { c.includedApps.removeAll { $0.path == a.path } }
        }
    }

    private func addFromPanel() {
        let p = NSOpenPanel()
        p.title = String(localized: "Choose an App")
        p.prompt = String(localized: "Add")
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.allowedContentTypes = [.applicationBundle, .unixExecutable]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK else { return }
        let apps = p.urls.map { url -> DPIApp in
            var name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
            return DPIApp(name: name, path: url.path)
        }
        add(apps)
    }
}

// MARK: - Techniques

private struct DPIMethodsCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var hostDraft = ""
    var body: some View {
        let dpi = app.dpi
        let c = dpi.config
        let preset = DPIPreset.detect(c)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                DPICardHeader(title: String(localized: "Methods"), symbol: "scissors", tint: .teal,
                              subtitle: String(localized: "If a site doesn't open, add it to “Sites added by hand” or try a stronger level."), info: .methods)
                SegPicker(Binding(get: { preset }, set: { p in if p != .custom { dpi.update { p.apply(to: &$0) } } }),
                          DPIPreset.allCases.map { ($0, $0.title) })
                    .frame(maxWidth: 420)
                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                toggle(String(localized: "Try another method when a connection doesn't open"),
                       String(localized: "If a site cuts the connection before answering, the next method is tried on a new connection; what worked is remembered for an hour."),
                       \.autoFallback, .autoFallback)

                Group {
                    Text("HTTPS (TLS)").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    Text("Splitting and the measured fake packet apply to every site; the other methods only to sites added by hand.").font(.caption).foregroundStyle(.secondary)
                    toggle(String(localized: "Send a fake packet to every site"),
                           String(localized: "A blocked site opens on the first try, no waiting. The fake packet goes only when the network could be measured and never reaches servers; it isn't sent inside a VPN."),
                           \.fakeEverySite, .fakeEverySite)
                    toggle(String(localized: "Split the ClientHello"), String(localized: "The first segment is 1 byte, the second cut is made in the middle of the site name (SNI)."), \.splitTLS, .splitTLS)
                    toggle(String(localized: "Split the TLS record in two"), String(localized: "The ClientHello is split into two TLS records in the middle of the site name. DPIs that reassemble segments, like Türk Telekom's, can't read it."), \.tlsRecordSplit, .tlsRecordSplit)
                    toggle(String(localized: "Disorder"), String(localized: "The first segment is sent so it gets lost on the way and arrives last: the segments go in reverse order."), \.disorder, .disorder)
                    toggle(String(localized: "Send a fake ClientHello (SNI decoy)"), String(localized: "First a fake ClientHello with another site name is sent, which won't reach the server. Experimental."), \.fakeClientHello, .fakeClientHello)
                    if c.fakeClientHello {
                        HStack(spacing: 12) {
                            Text("Fake site name").font(.callout).foregroundStyle(.secondary)
                            TextField("www.google.com", text: $hostDraft)
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                                .onSubmit { commitHost() }
                        }
                        .padding(.leading, dpiSubIndent)
                        toggle(String(localized: "Find the lifetime (TTL) automatically"), String(localized: "On every network the internet provider's first router is measured; the fake packet is sent with a lifetime long enough to pass it and too short to reach the server."), \.fakeAutoTTL, .fakeAutoTTL).padding(.leading, dpiSubIndent)
                        HStack(spacing: 12) {
                            Stepper(value: Binding(get: { dpi.config.fakeTTL }, set: { v in dpi.update { $0.fakeTTL = v } }), in: 1...32) {
                                Text(c.fakeAutoTTL ? String(localized: "TTL \(String(c.fakeTTL)) if it can't be measured") : "TTL \(String(c.fakeTTL))").font(.callout.monospacedDigit())
                            }
                            .help("The fake packet's lifetime: long enough to reach the censor, too short to reach the server (usually 3–8).")
                        }
                        .padding(.leading, dpiSubIndent)
                        toggle(String(localized: "Give the fake packet an invalid sequence number"), String(localized: "Not recommended: DPIs that track sequence numbers ignore such a packet."), \.fakeBadSeq, .fakeBadSeq).padding(.leading, dpiSubIndent)
                    }
                }
                Group {
                    Text("HTTP").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    toggle(String(localized: "Split the HTTP request"), String(localized: "The request is sent split in the middle of the method and the site name (Host)."), \.splitHTTP, .splitHTTP)
                    toggle(String(localized: "Change the Host header"), String(localized: "The “Host:” header is written as “hoSt:” and without a space."), \.httpHostTricks, .httpHostTricks)
                }
                Group {
                    Text("Other").font(.subheadline.weight(.semibold)).padding(.top, 4)
                    toggle(String(localized: "Block QUIC (HTTP/3)"), String(localized: "Browsers use TCP instead of QUIC; the methods work only on TCP. Applies only with the “Whole device” scope."), \.blockQUIC, .blockQUIC)
                }
            }
        }
        .onAppear { hostDraft = dpi.config.fakeHost }
        .onChange(of: dpi.config.fakeHost) { _, v in hostDraft = v }
    }

    private func commitHost() {
        let h = hostDraft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if DPIConfig.isPlainHostname(h) {
            app.dpi.update { $0.fakeHost = h }
        } else {
            hostDraft = app.dpi.config.fakeHost
        }
    }

    private func toggle(_ title: String, _ detail: String, _ kp: WritableKeyPath<DPIConfig, Bool>, _ info: DPIInfo) -> some View {
        let dpi = app.dpi
        return DPISwitchRow(title: title, detail: detail, info: info,
                            isOn: Binding(get: { dpi.config[keyPath: kp] }, set: { v in dpi.update { $0[keyPath: kp] = v } }))
    }
}

private struct DPIMethodsLockedCard: View {
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Methods"), symbol: "scissors", tint: .teal, subtitle: String(localized: "Available once the service is updated."))
                Text("The installed service is an old version: it applies the new methods to every site and may break some bank and e-government sites. Method settings and the blocked-site list can be used after the service is updated with “Update” above.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Blocked sites

private struct DPISitesCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var draft = ""
    var body: some View {
        let dpi = app.dpi
        let c = dpi.config
        Card {
            VStack(alignment: .leading, spacing: 12) {
                DPICardHeader(title: String(localized: "Sites added by hand"), symbol: "hand.raised.fill", tint: .orange,
                              subtitle: String(localized: "Usually not needed: blocked sites open on the first try with the fake packet."), info: .sites)
                Text("If a site still won't open, add it here; strong methods (TLS record split, disorder) are applied to it. They aren't applied to every site because some bank, e-government and carrier sites refuse them. The list never fills up by itself.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                if c.strongHosts.isEmpty {
                    Text("The list is empty.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(c.strongHosts, id: \.self) { h in
                            HStack(spacing: 8) {
                                Image(systemName: "globe").foregroundStyle(.secondary)
                                Text(h).font(.callout)
                                Spacer()
                                Button { dpi.update { $0.strongHosts.removeAll { $0 == h } } } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain).help("Remove from list")
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    TextField("e.g. site.com", text: $draft)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        .onSubmit { add() }
                    Button { add() } label: { Label("Add", systemImage: "plus") }
                        .disabled(DPIConfig.siteName(draft) == nil)
                }

                Divider().opacity(0.4)
                DPISwitchRow(title: String(localized: "Apply strong methods to all sites"),
                             detail: String(localized: "Not recommended: sites that refuse them (some banks, e-government, Microsoft sign-in) still open through the automatic retry, but the first connection may take a few seconds longer."),
                             info: .strongForAll,
                             isOn: Binding(get: { dpi.config.strongForAll }, set: { v in dpi.update { $0.strongForAll = v } }))
            }
        }
    }

    private func add() {
        guard let h = DPIConfig.siteName(draft) else { return }
        app.dpi.update { c in if !c.strongHosts.contains(h) { c.strongHosts.append(h) } }
        draft = ""
    }
}

// MARK: - DNS

private struct DPIDNSCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var flushing = false
    var body: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Secure DNS"), symbol: "lock.shield.fill", tint: .indigo,
                           subtitle: String(localized: "Gets past blocks made with fake DNS answers (DNS-over-HTTPS)."))
                DPISwitchRow(title: String(localized: "Send DNS lookups encrypted"),
                             detail: String(localized: "Local network names (printer, router) and lookups inside a VPN go as they are."),
                             info: .secureDNS,
                             isOn: Binding(get: { dpi.config.secureDNS }, set: { v in dpi.update { $0.secureDNS = v } }))
                if dpi.config.secureDNS {
                    Picker("Provider", selection: Binding(get: { dpi.config.dnsProvider }, set: { v in dpi.update { $0.dnsProvider = v } })) {
                        ForEach(DPIDNSProvider.allCases) { p in Text(p.title).tag(p) }
                    }
                    .frame(maxWidth: 320)
                    .padding(.leading, dpiSubIndent)
                    HStack(spacing: 14) {
                        if s.dnsOK == false || s.dnsDegraded {
                            Label("The provider can't be reached\(s.dnsError.map { ": \($0)" } ?? "")", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.caption)
                        } else if s.dnsOK == true {
                            Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                        }
                        Text("Lookups: \(Fmt.count(s.dnsQueries)) · encrypted: \(Fmt.count(s.dnsViaDoH))" + (s.dnsFallbacks > 0 ? String(localized: " · fallback: \(Fmt.count(s.dnsFallbacks))") : ""))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            flushing = true
                            Task { await dpi.flushDNS(); flushing = false }
                        } label: { Label(flushing ? "Temizleniyor…" : String(localized: "Flush DNS Cache"), systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(flushing)
                    }
                }
            }
        }
    }
}

// MARK: - Site test

private struct DPISiteTestCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var host = "discord.com"
    var body: some View {
        let dpi = app.dpi
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Site Test"), symbol: "stethoscope", tint: .blue, subtitle: String(localized: "Checks whether a site opens right now."))
                HStack(spacing: 10) {
                    TextField("discord.com", text: $host)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                        .onSubmit { run() }
                    Button { run() } label: {
                        if dpi.testingSite { ProgressView().controlSize(.small) } else { Label("Test", systemImage: "play.fill") }
                    }
                    .disabled(dpi.testingSite)
                }
                HStack(spacing: 6) {
                    Text("Quick:").font(.caption).foregroundStyle(.secondary)
                    ForEach(["discord.com", "www.roblox.com", "gateway.discord.gg", "cdn.discordapp.com"], id: \.self) { h in
                        Button(h) { host = h; run() }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(dpi.testingSite)
                    }
                }
                if let t = dpi.siteTest {
                    HStack(spacing: 8) {
                        Image(systemName: t.ok ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(t.ok ? Color.green : Color.red)
                        Text(t.host).font(.callout.weight(.semibold))
                        Text(t.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func run() {
        let h = host
        Task { await app.dpi.testSite(h) }
    }
}

// MARK: - Activity

private struct DPIActivityCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.dpi.status
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Recent connections"), symbol: "list.bullet.rectangle", tint: .mint,
                           subtitle: String(localized: "Recent connections through DPI Bypass and the method used"))
                if s.recent.isEmpty {
                    Text(app.dpi.isActive ? String(localized: "No connections yet. They appear here when you open a site.") : String(localized: "Connections are listed here while DPI Bypass is on."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(s.recent.prefix(14)) { e in
                            HStack(spacing: 8) {
                                AppIconView(path: e.appKey.hasPrefix("/") ? e.appKey : nil, size: 16)
                                Text(e.host).font(.callout).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(e.app).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Pill(text: methodTitle(e.method), color: e.method == "—" ? .secondary : .teal)
                                Text(TR.time(e.time)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                if !s.apps.isEmpty {
                    Divider().opacity(0.4)
                    Text("By app").font(.subheadline.weight(.semibold))
                    VStack(spacing: 5) {
                        ForEach(s.apps.prefix(8)) { a in
                            HStack(spacing: 8) {
                                AppIconView(path: a.key.hasPrefix("/") ? a.key : nil, size: 16)
                                Text(a.name).font(.callout).lineLimit(1)
                                Spacer()
                                Text("\(Fmt.count(a.connections)) connections · \(Fmt.count(a.desynced)) with a method").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func methodTitle(_ m: String) -> String {
        if m == "—" || m.isEmpty { return String(localized: "untouched") }
        return m.split(separator: "+").map { part -> String in
            switch part {
            case "split": return String(localized: "split")
            case "tlsrec": return String(localized: "TLS record")
            case "disorder": return String(localized: "disorder")
            case "fake": return String(localized: "fake SNI")
            case "hoSt": return "Host"
            case "none": return String(localized: "no method")
            case "auto": return String(localized: "automatic")
            default: return String(part)
            }
        }.joined(separator: " + ")
    }
}

// MARK: - Service

private struct DPIServiceCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmRemove = false
    @ViewState private var confirmDisable = false
    var body: some View {
        let dpi = app.dpi
        let s = dpi.status
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Service"), symbol: "gearshape.2.fill", tint: .gray,
                           subtitle: String(localized: "DPI Bypass runs as a system service, independent of Watchtower."))
                VStack(spacing: 6) {
                    KV(key: String(localized: "Status"), value: dpi.state.title)
                    if let started = s.startedAt { KV(key: String(localized: "Uptime"), value: String(localized: "started \(TR.ago(started))")) }
                    KV(key: String(localized: "Protocol"), value: "v\(String(s.version))")
                    KV(key: String(localized: "Log file"), value: DPI.logPath, mono: true)
                }
                HStack(spacing: 10) {
                    Button("Disable…") { confirmDisable = true }.disabled(dpi.busy)
                    Button("Reinstall") { Task { await dpi.install() } }.disabled(dpi.busy)
                    Button("Remove…", role: .destructive) { confirmRemove = true }.disabled(dpi.busy)
                    Spacer()
                    Button("Show Log") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: DPI.logPath)]) }
                        .buttonStyle(.borderless)
                }
                Text("“Disable” stops the service and keeps it from starting at startup; settings stay. “Remove” deletes everything from the system.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Disable the DPI Bypass service?", isPresented: $confirmDisable) {
            Button("Disable") { Task { await dpi.disableService() } }
        } message: { Text("The service stops and won't start when the Mac starts. Your Mac password is asked to enable it again.") }
        .confirmationDialog("Remove the DPI Bypass service?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await dpi.uninstall() } }
        } message: { Text("The service, its settings and firewall rules are deleted from the system. You can reinstall it at any time.") }
    }
}

// MARK: - Switch rows and info popovers

/// Short help behind an "i" button: what on/off does, the recommended value and when to choose what.
struct DPIInfo {
    var on: String
    var off: String
    var recommended: String
    var cases: [String] = []
    var plus: String? = nil
    var minus: String? = nil
}

private struct DPIInfoButton: View {
    var title: String
    var info: DPIInfo
    @ViewState private var show = false
    var body: some View {
        Button { show.toggle() } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("About this setting")
        .popover(isPresented: $show, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 9) {
                Text(title).font(.headline)
                line("checkmark.circle.fill", .green, String(localized: "When on"), info.on)
                line("circle", .secondary, String(localized: "When off"), info.off)
                line("star.fill", .yellow, String(localized: "Recommended"), info.recommended)
                if let p = info.plus { line("plus.circle.fill", .mint, String(localized: "Upside"), p) }
                if let m = info.minus { line("minus.circle.fill", .orange, String(localized: "Downside"), m) }
                if !info.cases.isEmpty {
                    Divider()
                    Text("When to do what?").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(info.cases, id: \.self) { c in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(.secondary)
                            Text(c).font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 340, alignment: .leading)
        }
    }

    private func line(_ symbol: String, _ color: Color, _ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol).foregroundStyle(color).font(.caption).frame(width: 14)
            (Text(label + ": ").fontWeight(.semibold) + Text(text)).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A switch on the left, its title (with the info button) and description on the right: one even column.
private struct DPISwitchRow: View {
    var title: String
    var detail: String?
    var info: DPIInfo?
    var isOn: Binding<Bool>
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title)
                    if let info { DPIInfoButton(title: title, info: info) }
                }
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Indent of options that belong to the switch above them (switch width + spacing).
private let dpiSubIndent: CGFloat = 42

/// Card header with the info button right next to the title.
private struct DPICardHeader: View {
    var title: String
    var symbol: String
    var tint: Color
    var subtitle: String?
    var info: DPIInfo?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).font(.headline)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title).font(.headline)
                    if let info { DPIInfoButton(title: title, info: info) }
                }
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
        }
    }
}

extension DPIInfo {
    static let main = DPIInfo(
        on: String(localized: "HTTPS/HTTP connections are sent with the methods below, DNS goes encrypted."),
        off: String(localized: "No rule is applied, the internet works as is; the settings below are kept but not used."),
        recommended: String(localized: "On (if you want to reach blocked sites)."),
        cases: [String(localized: "If an app or site acts strangely, turn it off and try; if that fixes it, exclude it under “Apps”.")])
    static let startAtBoot = DPIInfo(
        on: String(localized: "DPI Bypass starts on every time the Mac starts (even if you turned it off before)."),
        off: String(localized: "It starts off at startup; traffic goes as is until you turn it on."),
        recommended: String(localized: "On."),
        cases: [String(localized: "Turn it off only if you use it now and then.")])
    static let scope = DPIInfo(
        on: String(localized: "“Whole device”: every app goes through DPI Bypass, except the listed ones."),
        off: String(localized: "“Chosen apps”: only the listed ones go through, the others are left alone."),
        recommended: String(localized: "Whole device."),
        cases: [String(localized: "If you want it only for a few apps like Discord → Chosen apps."),
                String(localized: "If a bank/game app has trouble → Whole device + exclude that app."),
                String(localized: "The QUIC block applies only with “Whole device”.")])
    static let methods = DPIInfo(
        on: String(localized: "The Standard / Strong / Strongest levels only change the methods applied to “Sites added by hand”."),
        off: String(localized: "Other sites are only split at every level (+ the measured fake packet), so they don't break."),
        recommended: String(localized: "Standard."),
        cases: [String(localized: "A site you added to the list doesn't open → Strong, and if that fails, Strongest."),
                String(localized: "If the settings got messed up → “Reset to Defaults”.")])
    static let autoFallback = DPIInfo(
        on: String(localized: "If a site cuts the connection before answering, it is retried in the background with the next method; what worked is remembered for 1 hour."),
        off: String(localized: "If the first method fails, the site doesn't open."),
        recommended: String(localized: "On."),
        plus: String(localized: "Rescues sites that refuse a method on its own."),
        minus: String(localized: "The first rescued connection may take a few seconds longer."))
    static let fakeEverySite = DPIInfo(
        on: String(localized: "On every site's first try a measured fake packet goes out that passes the provider's filter but never reaches the server."),
        off: String(localized: "Sites are only split; on Türk Telekom a blocked site may not open and the site is inspected strictly for a minute."),
        recommended: String(localized: "On."),
        cases: [String(localized: "The fake packet is never sent while a VPN is on or when the network couldn't be measured.")],
        plus: String(localized: "A blocked site opens on the first try, no waiting."),
        minus: String(localized: "Rarely a site refuses it (~1 in 70); the automatic retry opens it."))
    static let splitTLS = DPIInfo(
        on: String(localized: "The ClientHello is split into TCP segments: 1 byte + in the middle of the site name."),
        off: String(localized: "The ClientHello goes in one piece; simple DPIs see the site name."),
        recommended: String(localized: "On."),
        plus: String(localized: "No server notices; it is safe."),
        minus: String(localized: "On its own it can't get past DPIs that reassemble segments (Türk Telekom)."))
    static let tlsRecordSplit = DPIInfo(
        on: String(localized: "For sites added by hand the ClientHello is split into two separate TLS records."),
        off: String(localized: "This method is not applied to the listed sites."),
        recommended: String(localized: "On."),
        plus: String(localized: "DPIs that reassemble segments (Türk Telekom) can't read it."),
        minus: String(localized: "Some bank, e-government and carrier sites refuse it; that's why it applies only to the listed ones."))
    static let disorder = DPIInfo(
        on: String(localized: "For listed sites the first segment is sent so it gets lost on the way; the segments arrive in reverse order."),
        off: String(localized: "Segments go in normal order."),
        recommended: String(localized: "Off."),
        cases: [String(localized: "Turn it on if a site you listed doesn't open with Standard (Strong level).")],
        minus: String(localized: "Opening a connection gets a little slower."))
    static let fakeClientHello = DPIInfo(
        on: String(localized: "For listed sites a fake ClientHello with another site name is sent first."),
        off: String(localized: "No extra fake packet goes to listed sites (the measured fake packet sent to every site is a separate setting)."),
        recommended: String(localized: "Off."),
        cases: [String(localized: "Try it if none of the other methods could open a site (Strongest).")],
        minus: String(localized: "Experimental; it can break the site if the lifetime (TTL) is wrong."))
    static let fakeAutoTTL = DPIInfo(
        on: String(localized: "On every network the provider's first router is measured and the lifetime is set by the server's distance."),
        off: String(localized: "The fixed TTL below is used."),
        recommended: String(localized: "On."),
        cases: [String(localized: "Turn it off only if you know your network's right TTL.")])
    static let fakeBadSeq = DPIInfo(
        on: String(localized: "The fake packet gets an invalid sequence number."),
        off: String(localized: "The fake packet goes with the right sequence number."),
        recommended: String(localized: "Off."),
        plus: String(localized: "If the fake packet reaches the server by mistake, the server ignores it."),
        minus: String(localized: "DPIs like Türk Telekom's ignore it too: the fake packet doesn't work."))
    static let splitHTTP = DPIInfo(
        on: String(localized: "Unencrypted HTTP (80) requests are split in the middle of the site name."),
        off: String(localized: "HTTP requests go in one piece."),
        recommended: String(localized: "On."),
        cases: [String(localized: "Most sites are HTTPS today; little effect but harmless.")])
    static let httpHostTricks = DPIInfo(
        on: String(localized: "The “Host:” header is written as “hoSt:”, without a space."),
        off: String(localized: "The header is written the standard way."),
        recommended: String(localized: "Off."),
        cases: [String(localized: "Turn it on if an unencrypted (http://) site doesn't open despite splitting.")],
        minus: String(localized: "Some old servers may refuse the request."))
    static let blockQUIC = DPIInfo(
        on: String(localized: "QUIC (UDP 443) is refused, browsers switch to TCP and the methods apply."),
        off: String(localized: "QUIC is allowed; methods can't be applied to QUIC, sites like YouTube/Google may stay blocked."),
        recommended: String(localized: "On."),
        cases: [String(localized: "Applies only with the “Whole device” scope.")],
        minus: String(localized: "HTTP/3's small speed advantage is lost."))
    static let sites = DPIInfo(
        on: String(localized: "Strong methods (TLS record split, disorder, a fake packet depending on the level) are applied to the listed sites."),
        off: String(localized: "With an empty list every site goes with the standard method; most blocked sites open that way too."),
        recommended: String(localized: "Empty list; add a site only if one doesn't open."),
        cases: [String(localized: "A site doesn't open → add it here, raise the level if needed."),
                String(localized: "A site you added broke → remove it from the list.")])
    static let strongForAll = DPIInfo(
        on: String(localized: "Strong methods are applied to all sites, including the listed ones."),
        off: String(localized: "Strong methods are applied only to the listed sites."),
        recommended: String(localized: "Off."),
        minus: String(localized: "Some banks, e-government and Microsoft sign-in are a few seconds slower on the first connection."))
    static let secureDNS = DPIInfo(
        on: String(localized: "DNS lookups go encrypted (DNS-over-HTTPS); blocks made with fake/cut DNS are bypassed."),
        off: String(localized: "The network's own DNS is used; if the provider cuts DNS for blocked names, the site doesn't open."),
        recommended: String(localized: "On, Cloudflare."),
        cases: [String(localized: "Türk Telekom cuts DNS for blocked names: it must be on."),
                String(localized: "If the provider can't be reached, choose another one; meanwhile the network's DNS is used as a fallback."),
                String(localized: "Local names (printer, router) and VPN lookups are not affected.")])
}
