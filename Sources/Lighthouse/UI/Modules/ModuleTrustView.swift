import SwiftUI

/// The trust card: what Lighthouse saw the module do since it was added, along the risks that matter (sending data out,
/// running what it receives, deleting, collecting, resource use), plus the AI review of its code.
struct ModuleTrustCard: View {
    private var app: AppModel { AppModel.shared }
    let module: UserModule

    var body: some View {
        let t = module.trust
        let native = module.manifest?.perms.native == true
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: String(localized: "Trust Card"), symbol: "checkmark.shield.fill", tint: .green,
                           subtitle: String(localized: "What Lighthouse saw it do since \(t.since.formatted(date: .abbreviated, time: .omitted)) · ran \(Fmt.duration(t.runSeconds))"))
                row(symbol: "arrow.up.forward.circle.fill", title: String(localized: "Sends data out"), state: sendState(t))
                if !t.hosts.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(t.hosts.sorted { $0.value.bytesOut + $0.value.bytesIn > $1.value.bytesOut + $1.value.bytesIn }.prefix(6), id: \.key) { h, s in
                            HStack(spacing: 6) {
                                Image(systemName: s.requests == 0 ? "nosign" : "globe").foregroundStyle(s.requests == 0 ? .red : .secondary)
                                Text(h).font(.caption.monospaced())
                                Spacer()
                                Text(s.requests == 0 ? String(localized: "blocked \(s.blocked)×")
                                     : String(localized: "\(s.requests)× · ↑ \(Fmt.bytes(s.bytesOut)) · ↓ \(Fmt.bytes(s.bytesIn))"))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.leading, 30)
                }
                row(symbol: "arrow.down.to.line.circle.fill", title: String(localized: "Runs what it receives"),
                    state: t.codeRunBlocked > 0 ? (.red, String(localized: "Tried \(t.codeRunBlocked) times to run text as code: blocked"))
                         : native ? (.orange, String(localized: "Its JavaScript cannot; its own program is not checked"))
                         : (.green, String(localized: "Cannot: Lighthouse blocks it")))
                row(symbol: "trash.circle.fill", title: String(localized: "Deletes"),
                    state: native ? (.orange, String(localized: "Its own program is not limited"))
                                  : (.green, String(localized: "Only its own saved data")))
                row(symbol: "tray.full.fill", title: String(localized: "Collects data"),
                    state: (t.storageBytes > 3_000_000 ? .orange : .green,
                            String(localized: "\(Fmt.bytes(t.storageBytes)) of 5 MB saved · \(t.notifications) notifications")))
                row(symbol: "bolt.circle.fill", title: String(localized: "Uses resources"), state: resourceState(t, native: native))
                Divider().opacity(0.4)
                ModuleReviewBox(target: ReviewTarget(module), review: module.review, currentHash: module.codeHash) { r in
                    module.review = r
                    if !WT.isDemo { r.save(module.id) }
                }
            }
        }
    }

    private func sendState(_ t: ModuleTrustRecord) -> (Color, String) {
        if t.requests == 0 && t.blocked == 0 {
            return module.manifest?.perms.native == true ? (.orange, String(localized: "Its JavaScript sent nothing; its own program is not counted"))
                                                         : (.green, String(localized: "Sent nothing"))
        }
        var s = t.requests == 0 ? String(localized: "Sent nothing")
            : String(localized: "\(t.requests) requests to \(t.hosts.values.filter { $0.requests > 0 }.count) addresses · \(Fmt.bytes(t.bytesOut)) sent, \(Fmt.bytes(t.bytesIn)) received")
        if t.blocked > 0 { s += " · " + String(localized: "\(t.blocked) blocked") }
        return (t.blocked > 0 ? .red : .orange, s)
    }

    private func resourceState(_ t: ModuleTrustRecord, native: Bool) -> (Color, String) {
        let cpu = t.averageCPU
        var s = t.runSeconds > 30 ? String(localized: "Average \(String(format: "%.1f", cpu)) % of one core") : String(localized: "Not measured long enough yet")
        if native, t.workerPeakMemory > 0 { s += " · " + String(localized: "program up to \(Fmt.bytes(Int64(t.workerPeakMemory)))") }
        return (cpu > 25 ? .red : cpu > 5 ? .orange : .green, s)
    }

    private func row(symbol: String, title: String, state: (Color, String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(state.0).frame(width: 20)
            Text(title).font(.callout.weight(.semibold)).frame(width: 170, alignment: .leading)
            Text(state.1).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// A module (installed or being reviewed before install) whose code can be sent for review.
struct ReviewTarget {
    var key: String
    var name: String
    var manifest: ModuleManifest
    var folder: URL

    @MainActor init(_ m: UserModule) {
        key = m.id
        name = m.name
        manifest = m.manifest ?? ModuleManifest(id: m.id, name: m.name, version: "0")
        folder = m.folder
    }

    init(candidate c: UserModuleStore.Candidate) {
        key = UserModuleStore.pendingKey
        name = c.manifest.name
        manifest = c.manifest
        folder = c.folder
    }
}

/// The AI review part: the last result, and buttons to ask DeepSeek (own key) or Claude (over MCP). The code is sent
/// only after the user confirms, every time.
struct ModuleReviewBox: View {
    private var app: AppModel { AppModel.shared }
    let target: ReviewTarget
    var review: ModuleReview?
    var currentHash: String
    var onResult: (ModuleReview) -> Void
    @ViewState private var confirm = false
    @ViewState private var running = false
    @ViewState private var error: String?
    @ViewState private var showClaude = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.pink)
                Text("AI code review").font(.callout.weight(.semibold))
                if let r = review { riskPill(r.risk) }
                Spacer()
                if running { ProgressView().controlSize(.small) }
                if app.ai.isAvailable {
                    Button(review == nil ? String(localized: "Check with DeepSeek") : String(localized: "Check Again")) { confirm = true }
                        .controlSize(.small).disabled(running)
                }
                Button("Check with Claude") { showClaude.toggle() }.controlSize(.small)
            }
            if let r = review {
                Text(String(localized: "\(r.reviewer) · \(r.date.formatted(date: .abbreviated, time: .shortened))"))
                    .font(.caption).foregroundStyle(.secondary)
                if !currentHash.isEmpty && r.codeHash != currentHash {
                    Label("The code changed after this review.", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.orange)
                }
                Text(r.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(r.findings) { f in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(color(f.severity)).frame(width: 7, height: 7).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(ModuleReview.categoryTitle(f.category)) · \(f.file)\(f.line.map { ":" + String($0) } ?? "")")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(f.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                Text("An AI can read this module's own code and say what it really does: whether it sends data out, runs what it receives, deletes, collects data or uses too much. Nothing is sent until you confirm.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if showClaude {
                VStack(alignment: .leading, spacing: 4) {
                    Text("With Claude connected to Lighthouse (Modules › Connect an AI), say:").font(.caption).foregroundStyle(.secondary)
                    CopyField(text: String(localized: "Review the code of my Lighthouse module \(target.name) for security."))
                    Text("Lighthouse asks you before Claude gets the code; the result appears here.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .confirmationDialog(String(localized: "Send the code of \(target.name) to DeepSeek?"), isPresented: $confirm) {
            Button("Send and Review") { run() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let c = ModuleCode.collect(target.folder)
            Text(String(localized: "\(c.files.count) files (\(Fmt.bytes(Int64(c.bytes)))): \(c.files.map(\.path).joined(separator: ", ")). Only this module's own code is sent; nothing else from your Mac."))
        }
    }

    private func run() {
        running = true
        error = nil
        let t = target
        Task {
            do {
                let r = try await app.ai.reviewModule(name: t.name, manifest: t.manifest, folder: t.folder)
                onResult(r)
                app.log(.ai, String(localized: "\(t.name) was reviewed by DeepSeek"), detail: r.summary)
            } catch {
                self.error = error.localizedDescription
            }
            running = false
        }
    }

    private func riskPill(_ r: ModuleReview.Risk) -> some View {
        Pill(text: r == .low ? String(localized: "Low risk") : r == .medium ? String(localized: "Medium risk") : String(localized: "High risk"),
             color: color(r))
    }

    private func color(_ r: ModuleReview.Risk) -> Color { r == .low ? .green : r == .medium ? .orange : .red }
}
