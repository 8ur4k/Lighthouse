import SwiftUI
import AppKit

/// One install report: what it added, what deserves attention, the timeline, and a clean uninstall.
struct InstallReportView: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport
    var back: () -> Void
    @ViewState private var showUninstall = false
    @ViewState private var confirmDelete = false
    @ViewState private var confirmInstall = false
    @ViewState private var filter = ""
    @ViewState private var showTemp = false
    @ViewState private var eventLimit = 400
    @ViewState private var expanded: Set<InstallCategory> = []

    var body: some View {
        let r = report
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                hero
                if app.ai.isAvailable { InstallAICard(report: r) }
                if let lab = r.lab { LabReportCards(report: r, lab: lab) }
                attention
                if r.followUntil != nil || !r.laterChanges.isEmpty { InstallFollowCard(report: r) }
                if !r.backedUpItems.isEmpty || r.backupNote != nil || app.installs.backingUp.contains(r.id)
                    || r.items.contains(where: { $0.backupNote != nil }) { InstallBackupCard(report: r) }
                itemsCard
                if let u = r.unrelated, !u.isEmpty { InstallUnrelatedCard(items: u) }
                HStack(alignment: .top, spacing: 16) {
                    InstallCategoryBreakdown(report: r)
                    if r.lab == nil { InstallProcessBreakdown(report: r) }
                }
                if r.lab == nil, !r.hosts.isEmpty || !r.receipts.isEmpty {
                    HStack(alignment: .top, spacing: 16) {
                        if !r.hosts.isEmpty { networkCard }
                        if !r.receipts.isEmpty { receiptsCard }
                    }
                }
                if !r.events.isEmpty { InstallActivityChart(report: r).frame(height: 170) }
                timelineCard
            }
            .padding(24)
        }
        .sheet(isPresented: $showUninstall) { InstallUninstallSheet(report: r) }
        .confirmationDialog("Delete the report \"\(r.title)\"?", isPresented: $confirmDelete) {
            Button("Delete Report", role: .destructive) {
                if let lab = r.lab { app.lab.deleteRun(lab.runID) } else { app.installs.delete(r.id) }
                back()
            }
        } message: { Text(r.lab == nil ? "Only the report is deleted; the installed app is not touched." : "Only the report is deleted; your file is not touched.") }
    }

    private var header: some View {
        let r = report
        return HStack(spacing: 10) {
            Button(action: back) { Label(r.lab == nil ? String(localized: "Reports") : String(localized: "Analyses"), systemImage: "chevron.left") }
            Spacer()
            if let lab = r.lab {
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Report", systemImage: "trash") }
                if let path = lab.filePath, FileManager.default.fileExists(atPath: path) {
                    Button { confirmInstall = true } label: { Label("Install on My Mac…", systemImage: "arrow.down.app") }
                        .buttonStyle(.borderedProminent).tint(r.aiReview?.result.risk == "high" ? .orange : .teal)
                        .confirmationDialog("Install \(lab.file) on your Mac?", isPresented: $confirmInstall) {
                            Button("Open and Record") {
                                app.installs.openAndRecord(URL(fileURLWithPath: path))
                                app.section = .installs
                            }
                        } message: {
                            Text("The file is opened on your real Mac now, and Install Detective records everything it does (with undo copies), so you can still remove it without leftovers.")
                        }
                }
            } else {
            Button { app.installs.togglePin(r.id) } label: { Label(r.pinned ? String(localized: "Unpin") : String(localized: "Pin"), systemImage: r.pinned ? "pin.slash" : "pin") }
                .help("A pinned report is not deleted even when its retention time runs out")
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Report", systemImage: "trash") }
            if r.hasUndo {
                Button { showUninstall = true } label: { Label("Remove Without Leftovers…", systemImage: "trash.slash.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            }
        }
    }

    private var hero: some View {
        let r = report
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    if r.lab == nil, let s = r.subjects.first, FileManager.default.fileExists(atPath: s.path) {
                        AppIconView(path: s.path, size: 64)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.brown.gradient).frame(width: 64, height: 64)
                            Image(systemName: r.trigger.symbol).font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(r.title).font(.title2.weight(.bold))
                            if r.uninstalledAt != nil { Pill(text: String(localized: "Removed \(TR.ago(r.uninstalledAt))"), color: .secondary, symbol: "trash") }
                        }
                        Text("\(r.trigger.title)\(r.triggerDetail.map { " · \($0)" } ?? "") · \(TR.date(r.started)) · \(Self.durationText(r.duration))")
                            .font(.callout).foregroundStyle(.secondary)
                        Text(summarySentence).font(.callout).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
                if !r.subjects.isEmpty {
                    Divider().opacity(0.5)
                    ForEach(r.subjects, id: \.path) { s in
                        HStack(spacing: 10) {
                            AppIconView(path: r.lab == nil && FileManager.default.fileExists(atPath: s.path) ? s.path : nil, size: 22)
                            Text(s.name).font(.callout.weight(.semibold))
                            if let v = s.version { Text("version \(v)").font(.caption).foregroundStyle(.secondary) }
                            if let id = s.bundleID { Text(id).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1) }
                            Spacer()
                            if let sig = s.signer {
                                let good = sig.hasPrefix(String(localized: "Notarized")) || sig.hasPrefix("App Store") || sig.hasPrefix("Apple")
                                Pill(text: sig, color: good ? .green : .orange, symbol: good ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                    .help(sig)
                            }
                            Text(Fmt.bytes(s.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                if r.phases.count > 1 {
                    Divider().opacity(0.5)
                    HStack(spacing: 8) {
                        ForEach(Array(r.phases.enumerated()), id: \.offset) { i, p in
                            if i > 0 { Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary) }
                            Label("\(p.title) · \(TR.time(p.start))", systemImage: i == 0 ? "shippingbox" : "play.circle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if r.fileWatchMissing {
                    Label("The helper service was not connected during this recording: the report was made from a before/after comparison of important locations.",
                          systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                traceLine
            }
        }
    }

    @ViewBuilder private var traceLine: some View {
        let r = report
        if r.trace == "endpointSecurity" {
            let missed = (r.traceLost ?? 0) + (r.traceCapped ?? 0)
            if missed == 0 {
                Label("Recorded with Endpoint Security: every write names its exact program and who signed it, and no event was missed.",
                      systemImage: "checkmark.shield.fill").font(.caption).foregroundStyle(.green)
            } else {
                Label("Recorded with Endpoint Security, but \(String(missed)) events were missed while the Mac was very busy; the before/after comparison covers what they changed.",
                      systemImage: "exclamationmark.shield.fill").font(.caption).foregroundStyle(.orange)
            }
        } else if r.trace == "fsUsage" {
            Label(r.traceNote.map { String(localized: "Recorded with fs_usage (program names only). Endpoint Security was not available: \($0)") }
                  ?? String(localized: "Recorded with fs_usage (program names only)."),
                  systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
    }

    private var summarySentence: String {
        let r = report
        var parts: [String] = []
        let created = r.created
        parts.append(String(localized: "added \(created.count) items (\(Fmt.bytes(r.addedSize)))"))
        let mod = r.items.filter { $0.status == .modified }.count
        if mod > 0 { parts.append(String(localized: "changed \(mod) items")) }
        let del = r.items.filter { $0.status == .deleted }.count
        if del > 0 { parts.append(String(localized: "deleted \(del) items")) }
        var s = (r.lab == nil ? String(localized: "This installation ") : String(localized: "In the lab Mac, this file ")) + parts.joined(separator: ", ") + "."
        let risky = r.riskyItems.filter { $0.status == .created || $0.status == .modified }
        if risky.isEmpty && r.loginItems.isEmpty && r.shellChanges.isEmpty {
            s += String(localized: " It added nothing that touches the Mac's startup or system settings.")
        } else {
            var w: [String] = []
            let la = risky.filter { $0.category == .launchAgent || $0.category == .launchDaemon }.count + r.loginItems.count
            if la > 0 { w.append(String(localized: "\(la) items that run in the background / at startup")) }
            let ht = risky.filter { $0.category == .helperTool }.count
            if ht > 0 { w.append(String(localized: "\(ht) privileged helpers")) }
            let sx = risky.filter { $0.category == .systemExtension }.count
            if sx > 0 { w.append(String(localized: "\(sx) system extensions")) }
            if !r.shellChanges.isEmpty { w.append(String(localized: "Change to Terminal settings")) }
            let sc = risky.filter { $0.category == .systemConfig || $0.category == .userAccount }.count
            if sc > 0 { w.append(String(localized: "\(sc) system setting/account changes")) }
            if !w.isEmpty { s += String(localized: " Attention: ") + w.joined(separator: ", ") + "." }
        }
        if let lab = r.lab {
            s += lab.hosts.isEmpty ? String(localized: " It contacted no server.") : String(localized: " It contacted \(lab.hosts.count) servers (sent \(Fmt.bytes(lab.bytesOut)), received \(Fmt.bytes(lab.bytesIn))).")
        } else if !r.hosts.isEmpty { s += String(localized: " It connected to \(Set(r.hosts.map(\.host)).count) different servers during installation.") }
        return s
    }

    @ViewBuilder private var attention: some View {
        let r = report
        let risky = r.riskyItems
        if !risky.isEmpty || !r.loginItems.isEmpty || !r.shellChanges.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: String(localized: "Needs attention"), symbol: "exclamationmark.shield.fill", tint: .orange,
                               subtitle: String(localized: "Changes that affect the Mac's startup, background or system settings"))
                    ForEach(risky) { it in ItemRow(item: it, emphasized: true, flag: flag(it), inLab: r.lab != nil) }
                    ForEach(r.loginItems, id: \.self) { li in
                        HStack(spacing: 10) {
                            Image(systemName: "person.badge.clock.fill").foregroundStyle(.orange).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Background item registered: \(li.name)").font(.callout.weight(.medium))
                                Text(li.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            if r.lab == nil { Button("Go to Startup Items") { app.securityTab = .startup; app.section = .security }.controlSize(.small) }
                        }
                    }
                    ForEach(r.shellChanges, id: \.path) { c in ShellChangeView(reportID: r.id, change: c, inLab: r.lab != nil) }
                }
            }
        }
    }

    private var itemsCard: some View {
        let r = report
        let groups = Dictionary(grouping: r.items.filter { showTemp || $0.category != .temp }, by: \.category)
            .sorted { a, b in a.key.risk != b.key.risk ? a.key.risk > b.key.risk : a.value.count > b.value.count }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "All changes"), symbol: "list.bullet.rectangle.fill", tint: .teal,
                           subtitle: r.lab == nil ? String(localized: "By location; click a row to show it in Finder") : String(localized: "In the lab Mac, by location (its home folder shown as ~)")) {
                    Toggle("Temporary files", isOn: $showTemp).toggleStyle(.checkbox).controlSize(.small)
                }
                if groups.isEmpty {
                    Text("No lasting change found.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.key) { cat, items in
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(cat) || groups.count <= 3 },
                                                        set: { if $0 { expanded.insert(cat) } else { expanded.remove(cat) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cat.explanation).font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
                            ForEach(items) { it in ItemRow(item: it, flag: flag(it), inLab: r.lab != nil) }
                        }
                        .padding(.leading, 6)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: cat.symbol).foregroundStyle(cat.color).frame(width: 20)
                            Text(cat.title).font(.callout.weight(.semibold))
                            Text(String(items.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                            Text(Fmt.bytes(items.filter { $0.status == .created }.reduce(0) { $0 + $1.size })).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var networkCard: some View {
        let hosts = report.hosts.sorted { $0.bytes > $1.bytes }
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Servers it connected to"), symbol: "network", tint: .blue, subtitle: String(localized: "Installer and the new app"))
                ForEach(hosts.prefix(20), id: \.self) { h in
                    HStack {
                        Text(h.host).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(h.process).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(Fmt.bytes(h.bytes)).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    }
                }
                if hosts.count > 20 { Text("+\(hosts.count - 20) more servers").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var receiptsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Installer packages"), symbol: "shippingbox.fill", tint: .brown, subtitle: String(localized: "From macOS package receipts"))
                ForEach(report.receipts, id: \.self) { rc in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rc.id).font(.callout.monospaced()).lineLimit(1)
                        Text([rc.version.map { String(localized: "version \($0)") }, String(localized: "\(rc.files) files"), rc.location.map { String(localized: "location \($0)") }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var timelineCard: some View {
        let r = report
        let list = filter.isEmpty ? r.events : r.events.filter {
            $0.path.localizedCaseInsensitiveContains(filter) || $0.process.localizedCaseInsensitiveContains(filter)
        }
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Detailed log"), symbol: "list.bullet.clipboard.fill", tint: .gray,
                           subtitle: String(localized: "\(r.eventCount) file operations") + (r.eventCount > r.events.count ? String(localized: " (first \(r.events.count) kept)") : "")) {
                    TextField("Search path or process", text: $filter).textFieldStyle(.roundedBorder).frame(width: 220)
                }
                if list.isEmpty {
                    Text(r.events.isEmpty ? String(localized: "This recording has no live file stream.") : String(localized: "No matching operations.")).font(.callout).foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.prefix(eventLimit).enumerated()), id: \.offset) { _, e in
                        TimelineRow(event: e)
                    }
                }
                if list.count > eventLimit {
                    Button("Show more (\(list.count - eventLimit) left)") { eventLimit += 1000 }.controlSize(.small)
                }
            }
        }
    }

    private func flag(_ it: InstallItem) -> InstallAIFlag? {
        guard app.ai.isAvailable else { return nil }
        return report.aiReview?.flagged.first { $0.path == it.path }
    }

    static func durationText(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s < 60 { return String(localized: "\(s) s") }
        if s < 3600 { return String(localized: "\(s / 60) min \(s % 60) s") }
        return String(localized: "\(s / 3600) h \(s / 60 % 60) min")
    }
}

private struct TimelineRow: View {
    var event: InstallEvent
    var body: some View {
        let cat = InstallPaths.classify(event.path).category
        HStack(spacing: 10) {
            Text(TR.time(event.t)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 62, alignment: .leading)
            Image(systemName: FSUsageOp.symbol(event.op)).font(.caption).foregroundStyle(FSUsageOp.isDelete(event.op) ? Color.red : cat.color).frame(width: 16)
            Text(FSUsageOp.title(event.op)).font(.caption).frame(width: 140, alignment: .leading).lineLimit(1)
            Text(InstallPaths.display(event.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(event.path)
            Spacer(minLength: 6)
            Text(event.process.isEmpty ? "—" : event.process).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 160, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}

private struct ItemRow: View {
    static func writerText(_ w: InstallWriter) -> String {
        if w.apple == true { return w.display + " (Apple)" }
        if let t = w.team { return w.display + " (\(t))" }
        return w.display + " " + String(localized: "(unsigned)")
    }
    var item: InstallItem
    var emphasized = false
    var flag: InstallAIFlag? = nil
    var inLab = false
    @ViewState private var hover = false
    var body: some View {
        let it = item
        let exists = !inLab && FileManager.default.fileExists(atPath: it.path)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(it.path)
                    Pill(text: it.replaced == true ? String(localized: "Replaced") : it.status.title, color: it.status.color)
                        .help(it.replaced == true ? String(localized: "It was there before; the installation put a new version in its place.") : "")
                    if it.later == true { Pill(text: String(localized: "After install"), color: .blue, symbol: "eye.fill").help("Appeared after the report was finished") }
                    if it.backup != nil { Pill(text: String(localized: "Copy kept"), color: .indigo, symbol: "clock.arrow.circlepath").help("Its earlier state is kept with the report and can be put back") }
                    if it.removedAt != nil { Pill(text: String(localized: "Removed"), color: .secondary) }
                    if it.origin == .install {
                        Pill(text: String(localized: "Proven"), color: .green, symbol: "checkmark.seal.fill")
                            .help("Endpoint Security showed that the installer, the new app or a program they started did this.")
                    } else if it.origin == .system {
                        Pill(text: String(localized: "Apple tool"), color: .secondary, symbol: "applelogo")
                            .help("Only Apple's own programs (Finder, cp, a shell…) wrote this, and none of them could be linked to the installation. It is listed because it appeared in a place installs use.")
                    }
                    if let f = flag { Pill(text: String(localized: "AI: suspicious"), color: InstallAIRisk.color(f.risk), symbol: "sparkles").help(f.reason) }
                }
                if emphasized { Text(it.category.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if let d = it.detail { Text(d).font(.caption).foregroundStyle(emphasized ? .orange : .secondary).lineLimit(2) }
                if let w = it.writers, !w.isEmpty {
                    Text(([String(localized: "By: ") + w.prefix(4).map(Self.writerText).joined(separator: ", "),
                           it.touches > 1 ? String(localized: "\(it.touches) file operations") : nil] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).help(w.map(\.path).joined(separator: "\n"))
                } else if !it.processes.isEmpty || it.touches > 0 {
                    Text(([it.processes.isEmpty ? nil : String(localized: "By: ") + it.processes.prefix(4).joined(separator: ", "),
                           it.touches > 1 ? String(localized: "\(it.touches) file operations") : nil] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if it.size > 0 { Text(Fmt.bytes(it.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if exists && it.path != "§temp" {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: it.path)]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Show in Finder").opacity(hover ? 1 : 0.4)
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.white.opacity(0.04) : .clear))
        .onHover { hover = $0 }
    }
}

private struct ShellChangeView: View {
    private var app: AppModel { AppModel.shared }
    var reportID: UUID
    var change: InstallShellChange
    var inLab = false
    @ViewState private var confirm = false
    @ViewState private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(.orange).frame(width: 22)
                Text("Terminal setting changed: \(InstallPaths.display(change.path))").font(.callout.weight(.medium))
                Spacer()
                if let at = change.restoredAt {
                    Pill(text: String(localized: "Restored \(TR.ago(at))"), color: .green, symbol: "arrow.uturn.backward")
                } else if !inLab {
                    Button("Restore Previous Version") { confirm = true }.controlSize(.small)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(change.added.prefix(30).enumerated()), id: \.offset) { _, l in
                    Text("+ " + l).font(.caption.monospaced()).foregroundStyle(.green).lineLimit(1).truncationMode(.tail)
                }
                ForEach(Array(change.removed.prefix(30).enumerated()), id: \.offset) { _, l in
                    Text("− " + l).font(.caption.monospaced()).foregroundStyle(.red).lineLimit(1).truncationMode(.tail)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .confirmationDialog("Restore \(InstallPaths.display(change.path)) to how it was before the installation?", isPresented: $confirm) {
            Button("Restore") { error = app.installs.restoreShell(reportID, path: change.path) }
        } message: {
            Text("The file's current version is backed up to the Watchtower data folder (shell-backups). Lines you added to this file after the installation are undone too.")
        }
    }
}

/// Choose what to remove (the install's own files only) and what to put back (what it deleted, replaced or changed,
/// from the copies kept with the report).
private struct InstallUninstallSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    var report: InstallReport
    @ViewState private var chosen: Set<String> = []
    @ViewState private var chosenRestore: Set<String> = []
    @ViewState private var running = false
    @ViewState private var result: InstallDetective.UninstallResult?
    @ViewState private var prepared = false

    var body: some View {
        let items = report.removableItems
        let restorable = report.restorableItems
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash.slash.fill").font(.system(size: 28)).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.title) — Remove Without Leftovers").font(.title3.weight(.bold))
                    Text("Only items added by this installation are removed; what it deleted or replaced is put back as it was.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(result.removed.count) items removed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    if !result.restored.isEmpty {
                        Label("\(result.restored.count) earlier items put back", systemImage: "arrow.uturn.backward.circle.fill").foregroundStyle(.green)
                    }
                    ForEach(result.failed, id: \.0) { p, why in
                        Label("\(InstallPaths.display(p)): \(why)", systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.orange)
                    }
                    Text("User files were moved to the Trash; administrator-owned items (background services, helpers) were removed permanently.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack { Spacer(); Button("OK") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if !items.isEmpty {
                            Text("Remove what it added").font(.callout.weight(.semibold))
                        }
                        ForEach(items) { it in
                            Toggle(isOn: Binding(get: { chosen.contains(it.path) }, set: { if $0 { chosen.insert(it.path) } else { chosen.remove(it.path) } })) {
                                HStack(spacing: 8) {
                                    Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                        Text(it.category.title + (isRootOwned(it.path) ? String(localized: " · administrator-owned (deleted permanently)") : String(localized: " · to the Trash"))
                                             + (it.later == true ? String(localized: " · appeared after the install") : ""))
                                            .font(.caption).foregroundStyle(isRootOwned(it.path) ? .orange : .secondary)
                                    }
                                    Spacer()
                                    Text(Fmt.bytes(it.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                        if !restorable.isEmpty {
                            Text("Put back what it deleted, replaced or changed").font(.callout.weight(.semibold)).padding(.top, items.isEmpty ? 0 : 10)
                            ForEach(restorable) { it in
                                Toggle(isOn: Binding(get: { chosenRestore.contains(it.path) }, set: { if $0 { chosenRestore.insert(it.path) } else { chosenRestore.remove(it.path) } })) {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.uturn.backward").foregroundStyle(.indigo).frame(width: 18)
                                        VStack(alignment: .leading, spacing: 0) {
                                            Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                            Text(restoreText(it)).font(.caption).foregroundStyle(it.status == .modified ? .orange : .secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer()
                                        Text(Fmt.bytes(it.backup?.size ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 420)
                let rootCount = items.filter { chosen.contains($0.path) && isRootOwned($0.path) }.count
                    + restorable.filter { chosenRestore.contains($0.path) && $0.backup?.byHelper == true }.count
                if rootCount > 0 && !app.helper.isConnected {
                    Label("\(rootCount) items need administrator permission but the helper service is not connected; they can't be removed.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !report.receipts.isEmpty {
                    Text("macOS package receipts (\(report.receipts.count)) stay in place; they are harmless.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("\(chosen.count) items · \(Fmt.bytes(items.filter { chosen.contains($0.path) }.reduce(0) { $0 + $1.size }))").font(.callout).foregroundStyle(.secondary)
                    if !chosenRestore.isEmpty {
                        Text("· \(chosenRestore.count) to put back").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button {
                        running = true
                        let list = items.filter { chosen.contains($0.path) }
                        let back = restorable.filter { chosenRestore.contains($0.path) }
                        Task {
                            result = await app.installs.uninstall(report.id, items: list, restore: back)
                            running = false
                        }
                    } label: {
                        if running { ProgressView().controlSize(.small) } else { Text("Remove") }
                    }
                    .buttonStyle(.borderedProminent).tint(.red).disabled((chosen.isEmpty && chosenRestore.isEmpty) || running)
                }
            }
        }
        .padding(22)
        .frame(width: 640)
        .onAppear {
            guard !prepared else { return }
            prepared = true
            chosen = Set(items.map(\.path))
            // Deleted and replaced items come back by default; changed ones only when chosen (later changes in them are lost).
            chosenRestore = Set(restorable.filter { $0.status != .modified }.map(\.path))
        }
    }

    private func restoreText(_ it: InstallItem) -> String {
        if it.status == .deleted { return String(localized: "Deleted by the installation · put back as it was") }
        if it.replaced == true { return String(localized: "Replaced by the installation · the new version goes, the earlier one comes back") }
        return String(localized: "Changed by the installation · the current version goes to the Trash and the earlier one comes back (changes made since then are lost)")
    }

    private func isRootOwned(_ p: String) -> Bool {
        if p.hasPrefix(InstallPaths.home + "/") { return false }
        return !FileManager.default.isWritableFile(atPath: (p as NSString).deletingLastPathComponent)
    }
}
