import SwiftUI
import AppKit
import WatchtowerKit

/// Analysis Lab: try a suspicious file in a throwaway virtual Mac first, read the report, then decide.
struct LabView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let lab = app.lab
        Group {
            if let id = lab.shownRun, let r = lab.runs.first(where: { $0.id == id })?.report {
                InstallReportView(report: r) { lab.shownRun = nil }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ScreenHeader(title: String(localized: "Analysis Lab"),
                                     subtitle: String(localized: "Try a file in a throwaway virtual Mac before it touches yours."),
                                     symbol: AppSection.lab.symbol, tint: AppSection.lab.tint) { EmptyView() }
                        LabStateCard()
                        if lab.state.phase == .ready { LabStartCard() }
                        if let e = lab.lastError {
                            Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                        }
                        LabRunList(select: { lab.shownRun = $0 })
                        LabSpaceCard()
                    }
                    .padding(24)
                }
            }
        }
        .onAppear { lab.startWatching(); lab.measure() }
        .onDisappear { lab.stopWatching() }
    }
}

/// Where the lab stands, and the next step (install, one-time setup).
private struct LabStateCard: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let lab = app.lab
        let s = lab.state
        Card {
            VStack(alignment: .leading, spacing: 12) {
                switch s.phase {
                case .none, .failed:
                    CardHeader(title: String(localized: "Set up the lab"), symbol: "testtube.2", tint: .teal,
                               subtitle: String(localized: "Once: macOS is downloaded from Apple (about 26 GB, deleted after installing) and installed in a virtual Mac."))
                    explainer
                    if s.phase == .failed, !s.message.isEmpty {
                        Label(s.message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    }
                    HStack {
                        Button { lab.install() } label: { Label(s.phase == .failed ? String(localized: "Try Again") : String(localized: "Set Up the Lab"), systemImage: "arrow.down.circle") }
                            .buttonStyle(.borderedProminent).tint(.teal).disabled(lab.labRunning || !lab.isAvailable)
                        Text("Needs about 60 GB free while installing; afterwards about 25 GB.").font(.caption).foregroundStyle(.secondary)
                    }
                case .downloading, .installing:
                    CardHeader(title: s.phase == .downloading ? String(localized: "Downloading macOS for the lab") : String(localized: "Installing macOS in the lab Mac"),
                               symbol: "arrow.down.circle", tint: .teal, subtitle: s.message.isEmpty ? nil : s.message)
                    ProgressView(value: s.progress).tint(.teal)
                    HStack {
                        Text("\(Int(s.progress * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Spacer()
                        if !lab.labRunning {
                            Button("Continue") { lab.install() }
                        }
                    }
                case .needsSetup, .settingUp:
                    CardHeader(title: String(localized: "One last step: the lab Mac's first start"), symbol: "person.crop.circle.badge.plus", tint: .teal,
                               subtitle: String(localized: "macOS \(s.macOS) is installed."))
                    Text("The lab Mac opens in a window. In Apple's Setup Assistant, create the account shown at the top of that window; skip everything optional and do not sign in with an Apple Account. Then the lab gives the Mac a lived-in life (photos, documents, browsing history) by itself and shuts it down.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !s.message.isEmpty { Label(s.message, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
                    Button { lab.setUp() } label: { Label(s.phase == .settingUp && lab.labRunning ? String(localized: "Setting Up…") : String(localized: "Start the Lab Mac"), systemImage: "play.circle") }
                        .buttonStyle(.borderedProminent).tint(.teal).disabled(lab.labRunning)
                case .ready:
                    CardHeader(title: String(localized: "The lab is ready"), symbol: "checkmark.seal.fill", tint: .green,
                               subtitle: String(localized: "macOS \(s.macOS) · user \(s.fullName)"))
                    explainer
                }
            }
        }
    }

    private var explainer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("The file runs in a separate virtual Mac: it cannot see, read or change anything on your Mac.", systemImage: "lock.shield")
            Label("The virtual Mac looks lived-in (a person, photos, documents), so the program behaves as it would for you.", systemImage: "person.crop.square")
            Label("Every analysis starts from a clean copy, and the copy is thrown away afterwards.", systemImage: "arrow.counterclockwise")
            Label("The report shows what it installed, which files it touched and which servers it talked to; AI can judge it.", systemImage: "doc.text.magnifyingglass")
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

/// Choose a file and how the lab behaves, then start.
private struct LabStartCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var file: URL?
    @ViewState private var internet: LabRunConfig.Internet = .mediated
    @ViewState private var https: LabRunConfig.HTTPS = .read
    @ViewState private var watch: LabRunConfig.Watch = .invisible

    var body: some View {
        let lab = app.lab
        Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: String(localized: "Analyse a file"), symbol: "doc.viewfinder", tint: .teal,
                           subtitle: String(localized: "A disk image, installer package, app or archive. It is copied into the lab Mac's Downloads folder."))
                HStack(spacing: 10) {
                    if let file {
                        AppIconView(path: file.path, size: 28)
                        Text(file.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("No file chosen").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Choose File…") {
                        let p = NSOpenPanel()
                        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = false
                        p.treatsFilePackagesAsDirectories = false
                        if p.runModal() == .OK { file = p.url }
                    }
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("Internet").font(.callout.weight(.medium))
                        VStack(alignment: .leading, spacing: 3) {
                            SegPicker($internet, [(.mediated, String(localized: "Real, through the lab")), (.fake, String(localized: "Fake"))]).frame(width: 320)
                            Text(internet == .mediated
                                 ? "Its requests go to the real servers and the answers come back; the lab records everything and blocks mail sending, your home network and floods."
                                 : "Nothing leaves your Mac: every server it asks for is answered by the lab with a believable fake.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    GridRow {
                        Text("HTTPS").font(.callout.weight(.medium))
                        VStack(alignment: .leading, spacing: 3) {
                            SegPicker($https, [(.read, String(localized: "Read (lab certificate)")), (.untouched, String(localized: "Leave encrypted"))]).frame(width: 320)
                            Text(https == .read
                                 ? "The lab Mac trusts the lab's own certificate, so the report shows what it sends even over HTTPS. A program that refuses it is let through unread and named in the report."
                                 : "Encrypted connections stay encrypted: only server names and sizes are recorded.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    GridRow {
                        Text("Watching").font(.callout.weight(.medium))
                        VStack(alignment: .leading, spacing: 3) {
                            SegPicker($watch, [(.invisible, String(localized: "Invisible")), (.detailed, String(localized: "Detailed"))]).frame(width: 320)
                            Text(watch == .invisible
                                 ? "Nothing of Watchtower runs inside the lab Mac: its disk, its own logs and the network are compared afterwards. A program has nothing to notice. The clock cannot be moved forward in this mode."
                                 : "A small recorder inside the lab Mac also notes which program did each thing, step by step, and can move the lab Mac's clock forward. A careful program could notice it.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                HStack {
                    Button {
                        guard let file else { return }
                        lab.analyse(file: file, internet: internet, https: https, watch: watch)
                        self.file = nil
                    } label: { Label("Analyse in the Lab", systemImage: "testtube.2") }
                        .buttonStyle(.borderedProminent).tint(.teal).disabled(file == nil || lab.labRunning)
                    if lab.labRunning { Text("The lab is busy.").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// Earlier analyses.
private struct LabRunList: View {
    private var app: AppModel { AppModel.shared }
    var select: (String) -> Void
    @ViewState private var confirm: String?

    var body: some View {
        let runs = app.lab.runs
        if !runs.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Analyses"), symbol: "list.bullet.rectangle", tint: .teal)
                    ForEach(runs) { e in
                        HStack(spacing: 10) {
                            Image(systemName: icon(e)).foregroundStyle(color(e)).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text((e.config.file as NSString).lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(detail(e)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let risk = e.report?.aiReview?.result.risk { Pill(text: InstallAIRisk.label(risk), color: InstallAIRisk.color(risk)) }
                            if app.lab.analysing.contains(e.id) { ProgressView().controlSize(.small) }
                            if e.report != nil { Button("Open Report") { select(e.id) } }
                            Button { confirm = e.id } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                                .disabled(app.lab.labRunning && e.status?.phase != .finished && e.status?.phase != .failed)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .confirmationDialog("Delete this analysis?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
                Button("Delete Analysis", role: .destructive) { if let c = confirm { app.lab.deleteRun(c) }; confirm = nil }
            } message: { Text("Its report and its copy of the lab Mac are deleted. Your file is not touched.") }
        }
    }

    private func icon(_ e: LabModel.LabRunEntry) -> String {
        switch e.status?.phase ?? .preparing {
        case .finished: return "doc.text.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .analysing: return "magnifyingglass"
        default: return "play.circle.fill"
        }
    }
    private func color(_ e: LabModel.LabRunEntry) -> Color {
        switch e.status?.phase ?? .preparing {
        case .finished: return .teal
        case .failed: return .orange
        default: return .green
        }
    }
    private func detail(_ e: LabModel.LabRunEntry) -> String {
        let when = TR.date(e.config.created)
        let mode = e.config.internet == .fake ? String(localized: "fake internet") : String(localized: "mediated internet")
        switch e.status?.phase ?? .preparing {
        case .preparing, .booting: return String(localized: "\(when) · starting the lab Mac")
        case .running: return String(localized: "\(when) · running in the lab (\(mode))")
        case .stopping: return String(localized: "\(when) · shutting down")
        case .analysing: return String(localized: "\(when) · making the report")
        case .failed: return String(localized: "\(when) · failed: \(e.status?.message ?? "")")
        case .finished:
            let n = e.report?.meaningfulItems.count ?? 0
            let h = e.report?.lab?.hosts.count ?? 0
            return String(localized: "\(when) · \(n) items, \(h) servers (\(mode))")
        }
    }
}

/// Space the lab takes, and removing it.
private struct LabSpaceCard: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirm = false

    var body: some View {
        let lab = app.lab
        if lab.state.phase != .none || lab.diskUsage > 0 {
            HStack {
                Label(String(localized: "The lab takes \(Fmt.bytes(lab.diskUsage)) on your disk."), systemImage: "internaldrive").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Remove the Lab…", role: .destructive) { confirm = true }.disabled(lab.labRunning)
            }
            .confirmationDialog("Remove the Analysis Lab?", isPresented: $confirm) {
                Button("Remove the Lab", role: .destructive) { lab.removeLab() }
            } message: { Text("The virtual Mac and every analysis are deleted and their space is freed at once (this does not go to the Trash). You can set it up again at any time.") }
        }
    }
}
