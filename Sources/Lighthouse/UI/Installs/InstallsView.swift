import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

/// Install Detective: the live recording, the start buttons and the saved reports.
struct InstallsView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let d = app.installs
        Group {
            if let id = d.shownReport, let r = d.reports.first(where: { $0.id == id }) {
                InstallReportView(report: r) { d.shownReport = nil }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ScreenHeader(title: String(localized: "Install Detective"), subtitle: String(localized: "Everything an installation added to, changed on and deleted from your Mac."),
                                     symbol: AppSection.installs.symbol, tint: AppSection.installs.tint) {
                            Toggle("Detect installations automatically", isOn: Binding(get: { d.autoDetect }, set: { d.autoDetect = $0 }))
                                .toggleStyle(.switch).controlSize(.small)
                        }
                        if let live = d.live {
                            LiveRecordingView(report: live)
                        } else {
                            StartCard()
                        }
                        if d.helperFullDiskAccess == false { FullDiskAccessCard() }
                        if let m = d.lastMessage, !d.isRecording {
                            Label(m, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                        }
                        ReportList(select: { d.shownReport = $0 })
                    }
                    .padding(24)
                }
            }
        }
        .task { await d.checkFullDiskAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await d.checkFullDiskAccess() }
        }
    }
}

/// Undo copies need the helper to open an APFS snapshot, which macOS allows only with Full Disk Access.
private struct FullDiskAccessCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "externaldrive.badge.exclamationmark").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Undo copies need Full Disk Access").font(.headline)
                    Text("To put back what an installation deleted or replaced, the helper service opens a snapshot of your disk taken before the installation. macOS allows that only to programs with Full Disk Access. Turn it on for \"io.watchtower.helper\": in the list that opens, press +, then drag in the file Finder shows (or choose it).")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button { app.installs.openFullDiskAccessSettings() } label: { Label("Open Full Disk Access Settings", systemImage: "gearshape") }
                            .buttonStyle(.borderedProminent).tint(.orange)
                        Button("Check Again") { Task { await app.installs.checkFullDiskAccess() } }
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - Start

private struct StartCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let d = app.installs
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    ZStack {
                        Circle().fill(Color.brown.opacity(0.18)).frame(width: 64, height: 64)
                        Image(systemName: "magnifyingglass").font(.system(size: 26, weight: .semibold)).foregroundStyle(.brown)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Record an installation").font(.title3.weight(.semibold))
                        Text(d.autoDetect
                             ? String(localized: "Automatic detection is on: when you open a disk image (.dmg), an installer package (.pkg) runs or a new app arrives in the Applications folder, recording starts on its own and a report is made when the installation ends. What the new app does on its first launch is added to the same report.")
                             : String(localized: "Automatic detection is off. Start recording below before installing, or choose the file you'll install."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text("It uses no CPU while waiting: it only listens to macOS's \"disk mounted / app launched\" notices. Detailed file recording runs only while an installation is going on.")
                            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        d.startRecording(trigger: .manual, title: String(localized: "Recording started by hand"), detail: nil, auto: false)
                    } label: {
                        Label("Start Recording", systemImage: "record.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    Button {
                        let p = NSOpenPanel()
                        p.message = String(localized: "Choose the file you'll install (disk image, package, app or archive). Lighthouse opens it and records what it does.")
                        p.prompt = String(localized: "Open While Watching")
                        p.allowsMultipleSelection = false
                        p.canChooseDirectories = false
                        p.treatsFilePackagesAsDirectories = false
                        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                        if p.runModal() == .OK, let u = p.url { d.openAndRecord(u) }
                    } label: {
                        Label("Choose a File and Open While Watching…", systemImage: "doc.viewfinder")
                    }
                    Spacer()
                    let failed: Bool = { if case .failed = app.helper.status { return true }; return false }()
                    if app.helper.status == .outdated || app.helper.status == .installing || (failed && app.helper.isInstalled) {
                        Label(failed ? String(localized: "The helper service is not responding; reinstalling fixes it.") : String(localized: "The helper service needs an update for live file recording."),
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).lineLimit(2)
                        Button(app.helper.status == .installing ? String(localized: "Installing…") : (failed ? String(localized: "Reinstall Helper") : String(localized: "Update Helper"))) {
                            Task { _ = await app.helper.install() }
                        }
                        .disabled(app.helper.status == .installing)
                    } else if !app.helper.isConnected {
                        Label("The helper service is not installed: without live file recording, only a before/after comparison is made.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).lineLimit(2)
                    }
                }
            }
        }
    }
}

// MARK: - Live

private struct LiveRecordingView: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport
    @ViewState private var showOthers = false
    @ViewState private var pulse = false

    var body: some View {
        let d = app.installs
        let r = report
        let created = r.items.filter { $0.status == .created && $0.category != .temp }.count
        let modified = r.items.filter { $0.status == .modified }.count
        let deleted = r.items.filter { $0.status == .deleted }.count
        VStack(alignment: .leading, spacing: 14) {
            Card {
                HStack(spacing: 14) {
                    Circle().fill(Color.red).frame(width: 14, height: 14)
                        .shadow(color: .red.opacity(0.8), radius: pulse ? 8 : 2)
                        .scaleEffect(pulse ? 1.15 : 0.9)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                        .onAppear { pulse = true }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(d.finalizing ? String(localized: "Preparing the report…") : String(localized: "Recording")).font(.headline).foregroundStyle(.red)
                            Text(r.title).font(.headline)
                        }
                        HStack(spacing: 8) {
                            Label(r.phases.last?.title ?? r.trigger.title, systemImage: r.trigger.symbol)
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text(Self.elapsed(r.started)).monospacedDigit()
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if d.finalizing {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Cancel") { d.discard() }
                        Button { d.finish(reason: String(localized: "You ended the recording; the report is ready.")) } label: {
                            Label("Finish and Report", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            if d.quietFor > 20 && !d.finalizing {
                Label("No new change for \(Int(d.quietFor)) seconds. If the installation is done, you can press \"Finish and Report\"\(r.trigger == .manual || r.trigger == .openedFile ? "" : String(localized: "; it will also finish on its own shortly")).",
                      systemImage: "hourglass")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if app.helper.esActive {
                Label("Endpoint Security is on: every change is recorded with its exact program, and other apps' changes are kept apart.",
                      systemImage: "checkmark.shield.fill").font(.caption).foregroundStyle(.green)
            } else if let e = app.helper.esError, app.helper.supportsES {
                Label("Endpoint Security is not available (\(e)); program names come from fs_usage.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if r.fileWatchMissing {
                Label("The helper service is not connected: no live file stream. When recording ends, a before/after comparison of important locations is still reported.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                StatTile(title: String(localized: "Added"), value: String(created), symbol: "plus.circle.fill", tint: .green)
                StatTile(title: String(localized: "Changed"), value: String(modified), symbol: "pencil.circle.fill", tint: .yellow)
                StatTile(title: String(localized: "Deleted"), value: String(deleted), symbol: "minus.circle.fill", tint: .red)
                StatTile(title: String(localized: "File operations"), value: String(r.eventCount), subtitle: r.otherEventCount > 0 ? String(localized: "\(r.otherEventCount) unrelated operations filtered out") : nil,
                         symbol: "doc.on.doc.fill", tint: .blue)
                StatTile(title: String(localized: "Attention"), value: String(r.riskyItems.count), subtitle: String(localized: "touching startup / the system"), symbol: "exclamationmark.shield.fill",
                         tint: r.riskyItems.isEmpty ? .secondary : .orange)
            }
            InstallActivityChart(report: r).frame(height: 150)
            HStack(alignment: .top, spacing: 16) {
                InstallCategoryBreakdown(report: r)
                InstallProcessBreakdown(report: r)
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    CardHeader(title: String(localized: "Live stream"), symbol: "waveform.path.ecg", tint: .red, subtitle: String(localized: "Latest operations at the top"))
                    if r.events.isEmpty {
                        Text(r.fileWatchMissing ? String(localized: "The helper service is needed for the live stream.") : String(localized: "No changes yet. You can start the installation now."))
                            .font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(r.events.suffix(250).reversed().enumerated()), id: \.offset) { _, e in
                                EventRow(event: e)
                            }
                        }
                    }
                }
            }
        }
    }

    static func elapsed(_ from: Date) -> String {
        let s = Int(Date().timeIntervalSince(from))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

private struct EventRow: View {
    var event: InstallEvent
    var body: some View {
        let cat = InstallPaths.classify(event.path).category
        HStack(spacing: 10) {
            Text(TR.time(event.t)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 62, alignment: .leading)
            Image(systemName: FSUsageOp.symbol(event.op)).font(.caption).foregroundStyle(FSUsageOp.isDelete(event.op) ? Color.red : cat.color).frame(width: 16)
            Text(FSUsageOp.title(event.op)).font(.caption.weight(.medium)).frame(width: 140, alignment: .leading).lineLimit(1)
            Image(systemName: cat.symbol).font(.caption2).foregroundStyle(cat.color).frame(width: 14)
            Text(InstallPaths.display(event.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                .help(event.path)
            Spacer(minLength: 6)
            Text(event.process.isEmpty ? "—" : event.process).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 160, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Shared pieces

struct InstallActivityChart: View {
    var report: InstallReport

    private struct Bucket: Identifiable {
        let id: String
        let t: Date
        let process: String
        let count: Int
    }

    private var buckets: [Bucket] {
        let events = report.events
        guard let first = events.first?.t else { return [] }
        let last = max(events.last?.t ?? first, first.addingTimeInterval(10))
        let span = last.timeIntervalSince(first)
        let step = max(1, (span / 60).rounded(.up))
        var top = report.processes.sorted { $0.value > $1.value }.prefix(5).map(\.key)
        if top.isEmpty { top = [] }
        var counts: [String: Int] = [:]
        for e in events {
            let b = Int(e.t.timeIntervalSince(first) / step)
            let p = top.contains(e.process) ? e.process : String(localized: "Other")
            counts["\(b)|\(p)", default: 0] += 1
        }
        return counts.map { k, v in
            let parts = k.split(separator: "|", maxSplits: 1)
            let b = Double(parts[0]) ?? 0
            return Bucket(id: k, t: first.addingTimeInterval(b * step), process: String(parts[1]), count: v)
        }.sorted { $0.t < $1.t }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Activity timeline"), symbol: "chart.bar.xaxis", tint: .blue, subtitle: String(localized: "Which process touched files when"))
                let data = buckets
                if data.isEmpty {
                    Text("No activity yet").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    Chart(data) { b in
                        BarMark(x: .value(String(localized: "Time"), b.t), y: .value(String(localized: "Operation"), b.count))
                            .foregroundStyle(by: .value(String(localized: "Process"), b.process))
                    }
                    .chartLegend(position: .trailing)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { _ in AxisValueLabel(format: .dateTime.hour().minute().second()) } }
                }
            }
        }
    }
}

struct InstallCategoryBreakdown: View {
    var report: InstallReport
    var body: some View {
        let groups = Dictionary(grouping: report.items.filter { $0.status != .temporary || $0.category == .temp }, by: \.category)
            .sorted { a, b in a.key.risk != b.key.risk ? a.key.risk > b.key.risk : a.value.count > b.value.count }
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "What went where"), symbol: "map.fill", tint: .teal)
                if groups.isEmpty {
                    Text("None yet").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.key) { cat, items in
                    HStack(spacing: 8) {
                        Image(systemName: cat.symbol).foregroundStyle(cat.color).frame(width: 18)
                        Text(cat.title).font(.callout).lineLimit(1)
                        if cat.risk >= 2 { Pill(text: String(localized: "attention"), color: .orange) }
                        Spacer()
                        Text(String(items.count)).font(.callout.monospacedDigit().weight(.semibold))
                    }
                    .help(cat.explanation)
                }
            }
        }
    }
}

struct InstallProcessBreakdown: View {
    var report: InstallReport
    var body: some View {
        let top = report.processes.sorted { $0.value > $1.value }.prefix(8)
        let maxV = Double(top.first?.value ?? 1)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Who did it"), symbol: "person.2.fill", tint: .purple)
                if top.isEmpty { Text("None yet").font(.callout).foregroundStyle(.secondary) }
                ForEach(Array(top), id: \.key) { name, n in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(KnownProcesses.friendlyName(name) ?? name).font(.callout).lineLimit(1)
                            Spacer()
                            Text(String(n)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        GeometryReader { g in
                            Capsule().fill(Color.purple.opacity(0.7)).frame(width: max(4, g.size.width * Double(n) / maxV))
                        }
                        .frame(height: 4)
                    }
                }
            }
        }
    }
}

// MARK: - Report list

private struct ReportList: View {
    private var app: AppModel { AppModel.shared }
    var select: (UUID) -> Void
    @ViewState private var confirmDeleteAll = false

    var body: some View {
        let d = app.installs
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "Reports"), symbol: "doc.text.magnifyingglass", tint: .brown,
                           subtitle: d.retentionDays > 0 ? String(localized: "Reports older than \(d.retentionDays) days are deleted (except pinned ones)") : String(localized: "Kept until you delete them")) {
                    Picker("Retention", selection: Binding(get: { d.retentionDays }, set: { d.retentionDays = $0 })) {
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                        Text("90 days").tag(90)
                        Text("Until I delete them").tag(0)
                    }
                    .labelsHidden().fixedSize()
                    Picker("Follow apps after installing", selection: Binding(get: { d.followDays }, set: { d.followDays = $0 })) {
                        ForEach(InstallDetective.followChoices, id: \.self) { n in
                            Text(n == 0 ? String(localized: "Don't follow after installing") : String(localized: "Follow for \(n) days after installing")).tag(n)
                        }
                    }
                    .labelsHidden().fixedSize()
                    .help("After a report, Lighthouse keeps watching the app's files and new startup items that point to it, to catch something it does later")
                    if !d.reports.isEmpty {
                        Button("Delete All") { confirmDeleteAll = true }.controlSize(.small)
                    }
                }
                if d.reports.isEmpty {
                    Text("No reports yet. They appear here when an installation is recorded.")
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 10)
                } else {
                    ForEach(d.reports) { r in
                        ReportRow(report: r).contentShape(Rectangle()).onTapGesture { select(r.id) }
                        if r.id != d.reports.last?.id { Divider().opacity(0.5) }
                    }
                }
            }
        }
        .confirmationDialog("Delete all unpinned reports?", isPresented: $confirmDeleteAll) {
            Button("Delete", role: .destructive) { d.deleteAll() }
        }
    }
}

private struct ReportRow: View {
    var report: InstallReport
    @ViewState private var hover = false
    var body: some View {
        let r = report
        HStack(spacing: 12) {
            if let s = r.subjects.first {
                AppIconView(path: FileManager.default.fileExists(atPath: s.path) ? s.path : nil, size: 36)
            } else {
                Image(systemName: r.trigger.symbol).font(.title2).foregroundStyle(.brown).frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.title).font(.body.weight(.semibold)).lineLimit(1)
                    if r.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                    if r.uninstalledAt != nil { Pill(text: String(localized: "Removed"), color: .secondary, symbol: "trash") }
                }
                Text("\(TR.date(r.started)) · \(r.trigger.title) · \(InstallReportView.durationText(r.duration))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if r.isFollowing { Image(systemName: "eye.fill").foregroundStyle(.blue).help("Following the app after the installation") }
            let serious = r.laterChanges.filter { $0.reason != .ownItemChanged && $0.reason != .appChanged }.count
            if serious > 0 { Pill(text: String(localized: "\(serious) later"), color: .blue, symbol: "clock.badge.exclamationmark") }
            if let risk = r.aiReview?.result.risk, AppModel.shared.ai.isAvailable {
                Pill(text: InstallAIRisk.label(risk), color: InstallAIRisk.color(risk), symbol: "sparkles")
            }
            Pill(text: String(localized: "\(r.created.count) added"), color: .green, symbol: "plus")
            if !r.riskyItems.isEmpty || !r.loginItems.isEmpty {
                Pill(text: String(localized: "\(r.riskyItems.count + r.loginItems.count) attention"), color: .orange, symbol: "exclamationmark.shield.fill")
            }
            Text(Fmt.bytes(r.addedSize)).font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.white.opacity(0.05) : .clear))
        .onHover { hover = $0 }
    }
}
