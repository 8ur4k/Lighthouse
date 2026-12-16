import SwiftUI
import AppKit

enum InstallAIRisk {
    static func label(_ r: String) -> String {
        switch r.lowercased() {
        case "high": return String(localized: "High risk")
        case "low": return String(localized: "Low risk")
        default: return String(localized: "Medium risk")
        }
    }
    static func color(_ r: String) -> Color {
        switch r.lowercased() {
        case "high": return .red
        case "low": return .green
        default: return .orange
        }
    }
}

/// "Ask AI" about the whole report. Hidden when no DeepSeek key is set up.
struct InstallAICard: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport
    @ViewState private var note = ""
    @ViewState private var error: String?
    @ViewState private var showPayload = false

    var body: some View {
        let r = report
        let busy = r.lab.map { app.lab.aiReviewing.contains($0.runID) } ?? app.installs.aiReviewing.contains(r.id)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "AI review"), symbol: "sparkles", tint: .purple,
                           subtitle: r.aiReview.map { String(localized: "Asked \(TR.ago($0.date))") } ?? String(localized: "Is what this installation did normal, or is something suspicious?")) {
                    Button {
                        error = nil
                        Task {
                            do {
                                if r.lab != nil { try await app.lab.askAI(r, note: note) } else { try await app.installs.askAI(r.id, note: note) }
                            } catch { self.error = error.localizedDescription }
                        }
                    } label: {
                        if busy { ProgressView().controlSize(.small) } else {
                            Label(r.aiReview == nil ? String(localized: "Ask AI") : String(localized: "Ask Again"), systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(.purple).disabled(busy)
                }
                if let rv = r.aiReview {
                    let res = rv.result
                    HStack(spacing: 8) {
                        Text(res.title).font(.headline)
                        if let risk = res.risk { Pill(text: InstallAIRisk.label(risk), color: InstallAIRisk.color(risk)) }
                    }
                    Text(res.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let v = res.verdict { Label(v, systemImage: "hand.point.right.fill").font(.callout.weight(.medium)).foregroundStyle(Color.wtAccent) }
                    if !rv.flagged.isEmpty {
                        Text("Suspicious").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                        ForEach(rv.flagged, id: \.self) { f in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(InstallAIRisk.color(f.risk)).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(InstallPaths.display(f.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(f.path)
                                    Text(f.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Pill(text: InstallAIRisk.label(f.risk), color: InstallAIRisk.color(f.risk))
                            }
                        }
                    }
                    if let p = res.points, !p.isEmpty {
                        VStack(alignment: .leading, spacing: 3) { ForEach(p, id: \.self) { Text("• " + $0).font(.callout).foregroundStyle(.secondary) } }
                    }
                    if let a = res.actions, !a.isEmpty {
                        Text("What you can do").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) { ForEach(a, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.callout) } }
                    }
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
                TextField("Note for the AI (optional) — e.g. \"I only wanted the app, not a background service\"", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...3)
                DisclosureGroup("Data to be sent", isExpanded: $showPayload) {
                    ScrollView {
                        Text(InstallDetective.aiPayload(r, note: note).0.prettyString()).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
                .font(.caption)
                Text("Only names, places, sizes, servers and signatures are sent; file contents never are (Terminal file changes as line counts only). AI only makes suggestions; it never acts by itself.")
                    .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What the app did after its report was finished.
struct InstallFollowCard: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport
    @ViewState private var showAll = false

    var body: some View {
        let r = report
        let d = app.installs
        let changes = r.laterChanges.sorted { $0.t > $1.t }
        let touched = r.items.filter { ($0.laterTouches ?? 0) > 0 }.sorted { ($0.laterSeen ?? .distantPast) > ($1.laterSeen ?? .distantPast) }
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: String(localized: "After the installation"), symbol: "eye.fill", tint: r.isFollowing ? .blue : .secondary, subtitle: statusText) {
                    if r.uninstalledAt == nil {
                        if d.armedReports.contains(r.id) {
                            Pill(text: String(localized: "Records at next launch"), color: .red, symbol: "record.circle")
                        } else if !r.subjects.isEmpty && !d.isRecording {
                            Button { d.recordWhileRunning(r.id) } label: { Label("Record While It Runs", systemImage: "record.circle") }
                                .controlSize(.small)
                                .help("A full recording of every file operation while the app runs (now if it is open, otherwise the next time it opens)")
                        }
                        if r.isFollowing {
                            Button("Stop Following") { d.stopFollowing(r.id) }.controlSize(.small)
                        } else {
                            Button("Follow Again") { d.followAgain(r.id) }.controlSize(.small)
                        }
                    }
                }
                Text("Something harmless at install time may act later. While following, Watchtower watches the files this installation added and new startup items, settings or Terminal lines that point to the app. Changes elsewhere can't be tied to the app without a recording.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if changes.isEmpty && touched.isEmpty {
                    Text(r.isFollowing ? String(localized: "Nothing new since the report.") : String(localized: "Nothing was found after the report."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(changes.prefix(showAll ? 200 : 8).enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: c.reason == .ownItemDeleted ? "trash" : c.category.symbol)
                            .foregroundStyle(c.reason.serious || c.category.risk >= 2 ? Color.orange : c.category.color).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.reason.title).font(.callout.weight(.medium))
                            Text(InstallPaths.display(c.path)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(c.path)
                        }
                        Spacer()
                        if c.count > 1 { Text("×\(String(c.count))").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        Text(Self.after(c.t, r)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if changes.count > 8 && !showAll {
                    Button("Show all (\(String(changes.count)))") { showAll = true }.controlSize(.small)
                }
                if !touched.isEmpty {
                    Text("Its own files kept changing (normal for app data):").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 2)
                    ForEach(touched.prefix(6)) { it in
                        HStack(spacing: 8) {
                            Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 18)
                            Text(InstallPaths.display(it.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(String(localized: "\(it.laterTouches ?? 0) changes")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(TR.ago(it.laterSeen)).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private var statusText: String {
        let r = report
        if r.uninstalledAt != nil { return String(localized: "The app was removed; no longer followed.") }
        if r.isFollowing, let u = r.followUntil {
            let days = max(1, Int(ceil(u.timeIntervalSinceNow / 86_400)))
            return String(localized: "Following for \(days) more days")
        }
        if r.followStopped == true { return String(localized: "You stopped following it.") }
        return String(localized: "Following ended.")
    }

    static func after(_ t: Date, _ r: InstallReport) -> String {
        let s = t.timeIntervalSince(r.ended ?? r.started)
        if s < 3600 { return String(localized: "\(max(1, Int(s / 60))) min after") }
        if s < 86_400 { return String(localized: "\(Int(s / 3600)) h after") }
        return String(localized: "\(Int(s / 86_400)) days after")
    }
}

/// The copies kept of what the install deleted, replaced or changed.
struct InstallBackupCard: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport

    var body: some View {
        let r = report
        let kept = r.backedUpItems
        let missed = r.items.filter { $0.backup == nil && $0.backupNote != nil }
        let busy = app.installs.backingUp.contains(r.id)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Kept for undo"), symbol: "clock.arrow.circlepath", tint: .indigo,
                           subtitle: busy ? String(localized: "Copying what the installation deleted or replaced…")
                               : String(localized: "What the installation deleted, replaced or changed, as it was before · \(Fmt.bytes(r.backupSize))")) {
                    if busy { ProgressView().controlSize(.small) }
                }
                if let note = r.backupNote { Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.orange) }
                ForEach(kept) { it in
                    HStack(spacing: 8) {
                        Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 18)
                        Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(it.path)
                        Pill(text: it.status == .deleted ? String(localized: "Deleted") : (it.replaced == true ? String(localized: "Replaced") : String(localized: "Changed")),
                             color: it.status == .deleted ? .red : .yellow)
                        Spacer()
                        if let at = it.backup?.restoredAt {
                            Pill(text: String(localized: "Put back \(TR.ago(at))"), color: .green, symbol: "arrow.uturn.backward")
                        }
                        Text(Fmt.bytes(it.backup?.size ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                ForEach(missed) { it in
                    Label("\(InstallPaths.display(it.path)): \(it.backupNote ?? "")", systemImage: "xmark.circle").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text("\"Remove Without Leftovers\" puts these back where they were. They are deleted together with the report.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Changes other, already installed software made while the recording ran: proven by their process tree, not counted.
struct InstallUnrelatedCard: View {
    var items: [InstallUnrelated]
    @ViewState private var open = false

    var body: some View {
        let owners = Array(Set(items.map { $0.owner.display })).sorted()
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: String(localized: "Other apps at the same time"), symbol: "person.2.slash", tint: .secondary,
                           subtitle: String(localized: "\(items.count) changes by \(owners.prefix(3).joined(separator: ", ")) · not part of this installation")) {
                    Button(open ? "Hide" : "Show") { open.toggle() }.buttonStyle(.borderless)
                }
                Text("Endpoint Security showed that these came from software that was installed before the recording and that neither the installer nor the new app started. They are left out of the report, the removal and the undo copies.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if open {
                    ForEach(items.prefix(200)) { u in
                        HStack(spacing: 8) {
                            Text(InstallPaths.display(u.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(u.path)
                            Spacer()
                            Text(u.writer.name == u.owner.name ? u.owner.display : "\(u.writer.name) ← \(u.owner.display)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(u.owner.path)
                            Text(String(u.count)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }
}
