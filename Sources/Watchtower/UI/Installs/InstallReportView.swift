import SwiftUI
import AppKit

/// One install report: what it added, what deserves attention, the timeline, and a clean uninstall.
struct InstallReportView: View {
    private var app: AppModel { AppModel.shared }
    var report: InstallReport
    var back: () -> Void
    @ViewState private var showUninstall = false
    @ViewState private var confirmDelete = false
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
                attention
                itemsCard
                HStack(alignment: .top, spacing: 16) {
                    InstallCategoryBreakdown(report: r)
                    InstallProcessBreakdown(report: r)
                }
                if !r.hosts.isEmpty || !r.receipts.isEmpty {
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
        .confirmationDialog("\"\(r.title)\" raporu silinsin mi?", isPresented: $confirmDelete) {
            Button("Raporu Sil", role: .destructive) { app.installs.delete(r.id); back() }
        } message: { Text("Yalnızca rapor silinir; kurulan uygulamaya dokunulmaz.") }
    }

    private var header: some View {
        let r = report
        return HStack(spacing: 10) {
            Button(action: back) { Label("Raporlar", systemImage: "chevron.left") }
            Spacer()
            Button { app.installs.togglePin(r.id) } label: { Label(r.pinned ? "Sabitlemeyi Kaldır" : "Sabitle", systemImage: r.pinned ? "pin.slash" : "pin") }
                .help("Sabitlenen rapor saklama süresi dolsa da silinmez")
            Button(role: .destructive) { confirmDelete = true } label: { Label("Raporu Sil", systemImage: "trash") }
            if !r.removableItems.isEmpty {
                Button { showUninstall = true } label: { Label("Kalıntısız Kaldır…", systemImage: "trash.slash.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
        }
    }

    private var hero: some View {
        let r = report
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    if let s = r.subjects.first, FileManager.default.fileExists(atPath: s.path) {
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
                            if r.uninstalledAt != nil { Pill(text: "Kaldırıldı \(TR.ago(r.uninstalledAt))", color: .secondary, symbol: "trash") }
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
                            AppIconView(path: FileManager.default.fileExists(atPath: s.path) ? s.path : nil, size: 22)
                            Text(s.name).font(.callout.weight(.semibold))
                            if let v = s.version { Text("sürüm \(v)").font(.caption).foregroundStyle(.secondary) }
                            if let id = s.bundleID { Text(id).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1) }
                            Spacer()
                            if let sig = s.signer {
                                let good = sig.hasPrefix("Onaylı") || sig.hasPrefix("App Store") || sig.hasPrefix("Apple")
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
                    Label("Bu kayıt sırasında yardımcı servis bağlı değildi: rapor önemli konumların önce/sonra karşılaştırmasından hazırlandı.",
                          systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var summarySentence: String {
        let r = report
        var parts: [String] = []
        let created = r.created
        parts.append("\(created.count) öğe ekledi (\(Fmt.bytes(r.addedSize)))")
        let mod = r.items.filter { $0.status == .modified }.count
        if mod > 0 { parts.append("\(mod) öğeyi değiştirdi") }
        let del = r.items.filter { $0.status == .deleted }.count
        if del > 0 { parts.append("\(del) öğeyi sildi") }
        var s = "Bu kurulum " + parts.joined(separator: ", ") + "."
        let risky = r.riskyItems.filter { $0.status == .created || $0.status == .modified }
        if risky.isEmpty && r.loginItems.isEmpty && r.shellChanges.isEmpty {
            s += " Mac'in açılışına ya da sistem ayarlarına dokunan bir şey eklemedi."
        } else {
            var w: [String] = []
            let la = risky.filter { $0.category == .launchAgent || $0.category == .launchDaemon }.count + r.loginItems.count
            if la > 0 { w.append("\(la) arka planda / açılışta çalışan öğe") }
            let ht = risky.filter { $0.category == .helperTool }.count
            if ht > 0 { w.append("\(ht) yönetici yetkili yardımcı") }
            let sx = risky.filter { $0.category == .systemExtension }.count
            if sx > 0 { w.append("\(sx) sistem uzantısı") }
            if !r.shellChanges.isEmpty { w.append("Terminal ayarlarında değişiklik") }
            let sc = risky.filter { $0.category == .systemConfig || $0.category == .userAccount }.count
            if sc > 0 { w.append("\(sc) sistem ayarı/hesap değişikliği") }
            if !w.isEmpty { s += " Dikkat: " + w.joined(separator: ", ") + "." }
        }
        if !r.hosts.isEmpty { s += " Kurulum sırasında \(Set(r.hosts.map(\.host)).count) farklı sunucuya bağlanıldı." }
        return s
    }

    @ViewBuilder private var attention: some View {
        let r = report
        let risky = r.riskyItems
        if !risky.isEmpty || !r.loginItems.isEmpty || !r.shellChanges.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardHeader(title: "Dikkat gerektirenler", symbol: "exclamationmark.shield.fill", tint: .orange,
                               subtitle: "Mac'in açılışını, arka planını ya da sistem ayarlarını etkileyen değişiklikler")
                    ForEach(risky) { it in ItemRow(item: it, emphasized: true) }
                    ForEach(r.loginItems, id: \.self) { li in
                        HStack(spacing: 10) {
                            Image(systemName: "person.badge.clock.fill").foregroundStyle(.orange).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Arka plan öğesi kaydedildi: \(li.name)").font(.callout.weight(.medium))
                                Text(li.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Button("Başlangıç Öğelerine Git") { app.securityTab = .startup; app.section = .security }.controlSize(.small)
                        }
                    }
                    ForEach(r.shellChanges, id: \.path) { c in ShellChangeView(reportID: r.id, change: c) }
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
                CardHeader(title: "Tüm değişiklikler", symbol: "list.bullet.rectangle.fill", tint: .teal, subtitle: "Konuma göre; bir satıra tıklayıp Finder'da gösterebilirsiniz") {
                    Toggle("Geçici dosyalar", isOn: $showTemp).toggleStyle(.checkbox).controlSize(.small)
                }
                if groups.isEmpty {
                    Text("Kalıcı bir değişiklik bulunmadı.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.key) { cat, items in
                    DisclosureGroup(isExpanded: Binding(get: { expanded.contains(cat) || groups.count <= 3 },
                                                        set: { if $0 { expanded.insert(cat) } else { expanded.remove(cat) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cat.explanation).font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
                            ForEach(items) { it in ItemRow(item: it) }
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
                CardHeader(title: "Bağlandığı sunucular", symbol: "network", tint: .blue, subtitle: "Kurulum ve yeni uygulama")
                ForEach(hosts.prefix(20), id: \.self) { h in
                    HStack {
                        Text(h.host).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(h.process).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(Fmt.bytes(h.bytes)).font(.caption.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    }
                }
                if hosts.count > 20 { Text("+\(hosts.count - 20) sunucu daha").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private var receiptsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: "Kurulum paketleri", symbol: "shippingbox.fill", tint: .brown, subtitle: "macOS'un paket kayıtlarından")
                ForEach(report.receipts, id: \.self) { rc in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rc.id).font(.callout.monospaced()).lineLimit(1)
                        Text([rc.version.map { "sürüm \($0)" }, "\(rc.files) dosya", rc.location.map { "konum \($0)" }].compactMap { $0 }.joined(separator: " · "))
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
                CardHeader(title: "Ayrıntılı kayıt", symbol: "list.bullet.clipboard.fill", tint: .gray,
                           subtitle: "\(r.eventCount) dosya işlemi" + (r.eventCount > r.events.count ? " (ilk \(r.events.count) tanesi saklandı)" : "")) {
                    TextField("Yol ya da süreç ara", text: $filter).textFieldStyle(.roundedBorder).frame(width: 220)
                }
                if list.isEmpty {
                    Text(r.events.isEmpty ? "Bu kayıtta canlı dosya akışı yok." : "Eşleşen işlem yok.").font(.callout).foregroundStyle(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.prefix(eventLimit).enumerated()), id: \.offset) { _, e in
                        TimelineRow(event: e)
                    }
                }
                if list.count > eventLimit {
                    Button("Daha fazla göster (\(list.count - eventLimit) kaldı)") { eventLimit += 1000 }.controlSize(.small)
                }
            }
        }
    }

    static func durationText(_ t: TimeInterval) -> String {
        let s = Int(t)
        if s < 60 { return "\(s) sn" }
        if s < 3600 { return "\(s / 60) dk \(s % 60) sn" }
        return "\(s / 3600) sa \(s / 60 % 60) dk"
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
    var item: InstallItem
    var emphasized = false
    @ViewState private var hover = false
    var body: some View {
        let it = item
        let exists = FileManager.default.fileExists(atPath: it.path)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(it.path)
                    Pill(text: it.status.title, color: it.status.color)
                    if it.removedAt != nil { Pill(text: "Kaldırıldı", color: .secondary) }
                }
                if emphasized { Text(it.category.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if let d = it.detail { Text(d).font(.caption).foregroundStyle(emphasized ? .orange : .secondary).lineLimit(2) }
                if !it.processes.isEmpty || it.touches > 0 {
                    Text(([it.processes.isEmpty ? nil : "Yapan: " + it.processes.prefix(4).joined(separator: ", "),
                           it.touches > 1 ? "\(it.touches) dosya işlemi" : nil] as [String?]).compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if it.size > 0 { Text(Fmt.bytes(it.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            if exists && it.path != "§temp" {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: it.path)]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Finder'da göster").opacity(hover ? 1 : 0.4)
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
    @ViewState private var confirm = false
    @ViewState private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(.orange).frame(width: 22)
                Text("Terminal ayarı değişti: \(InstallPaths.display(change.path))").font(.callout.weight(.medium))
                Spacer()
                if let at = change.restoredAt {
                    Pill(text: "Geri alındı \(TR.ago(at))", color: .green, symbol: "arrow.uturn.backward")
                } else {
                    Button("Önceki Haline Döndür") { confirm = true }.controlSize(.small)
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
        .confirmationDialog("\(InstallPaths.display(change.path)) kurulumdan önceki haline döndürülsün mü?", isPresented: $confirm) {
            Button("Döndür") { error = app.installs.restoreShell(reportID, path: change.path) }
        } message: {
            Text("Dosyanın şimdiki hali Watchtower veri klasörüne (shell-backups) yedeklenir. Kurulumdan sonra bu dosyaya sizin eklediğiniz satırlar da geri alınır.")
        }
    }
}

/// Choose what to remove; the install's own files only (nothing that existed before is touched).
private struct InstallUninstallSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    var report: InstallReport
    @ViewState private var chosen: Set<String> = []
    @ViewState private var running = false
    @ViewState private var result: InstallDetective.UninstallResult?
    @ViewState private var prepared = false

    var body: some View {
        let items = report.removableItems
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash.slash.fill").font(.system(size: 28)).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.title) — Kalıntısız Kaldır").font(.title3.weight(.bold))
                    Text("Yalnızca bu kurulumun eklediği öğeler listelenir; önceden var olan hiçbir şeye dokunulmaz.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(result.removed.count) öğe kaldırıldı", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    ForEach(result.failed, id: \.0) { p, why in
                        Label("\(InstallPaths.display(p)): \(why)", systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.orange)
                    }
                    Text("Kullanıcı dosyaları Çöp Sepeti'ne taşındı; yönetici sahipliğindeki öğeler (arka plan servisleri, yardımcılar) kalıcı olarak kaldırıldı.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack { Spacer(); Button("Tamam") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(items) { it in
                            Toggle(isOn: Binding(get: { chosen.contains(it.path) }, set: { if $0 { chosen.insert(it.path) } else { chosen.remove(it.path) } })) {
                                HStack(spacing: 8) {
                                    Image(systemName: it.category.symbol).foregroundStyle(it.category.color).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(InstallPaths.display(it.path)).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                                        Text(it.category.title + (isRootOwned(it.path) ? " · yönetici sahipliğinde (kalıcı silinir)" : " · Çöp Sepeti'ne"))
                                            .font(.caption).foregroundStyle(isRootOwned(it.path) ? .orange : .secondary)
                                    }
                                    Spacer()
                                    Text(Fmt.bytes(it.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 360)
                let rootCount = items.filter { chosen.contains($0.path) && isRootOwned($0.path) }.count
                if rootCount > 0 && !app.helper.isConnected {
                    Label("\(rootCount) öğe yönetici izni istiyor ama yardımcı servis bağlı değil; bunlar kaldırılamayacak.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if !report.receipts.isEmpty {
                    Text("macOS'un paket kayıtları (\(report.receipts.count)) yerinde kalır; zararsızdır.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("\(chosen.count) öğe · \(Fmt.bytes(items.filter { chosen.contains($0.path) }.reduce(0) { $0 + $1.size }))").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button {
                        running = true
                        let list = items.filter { chosen.contains($0.path) }
                        Task {
                            result = await app.installs.uninstall(report.id, items: list)
                            running = false
                        }
                    } label: {
                        if running { ProgressView().controlSize(.small) } else { Text("Kaldır") }
                    }
                    .buttonStyle(.borderedProminent).tint(.red).disabled(chosen.isEmpty || running)
                }
            }
        }
        .padding(22)
        .frame(width: 620)
        .onAppear {
            guard !prepared else { return }
            prepared = true
            chosen = Set(items.map(\.path))
        }
    }

    private func isRootOwned(_ p: String) -> Bool {
        if p.hasPrefix(InstallPaths.home + "/") { return false }
        return !FileManager.default.isWritableFile(atPath: (p as NSString).deletingLastPathComponent)
    }
}
