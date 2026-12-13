import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

/// Kurulum Dedektifi: the live recording, the start buttons and the saved reports.
struct InstallsView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var selected: UUID?

    var body: some View {
        let d = app.installs
        Group {
            if let id = selected, let r = d.reports.first(where: { $0.id == id }) {
                InstallReportView(report: r) { selected = nil }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ScreenHeader(title: "Kurulum Dedektifi", subtitle: "Bir kurulumun Mac'inize eklediği, değiştirdiği ve sildiği her şey.",
                                     symbol: AppSection.installs.symbol, tint: AppSection.installs.tint) {
                            Toggle("Kurulumları otomatik algıla", isOn: Binding(get: { d.autoDetect }, set: { d.autoDetect = $0 }))
                                .toggleStyle(.switch).controlSize(.small)
                        }
                        if let live = d.live {
                            LiveRecordingView(report: live)
                        } else {
                            StartCard()
                        }
                        if let m = d.lastMessage, !d.isRecording {
                            Label(m, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                        }
                        ReportList(select: { selected = $0 })
                    }
                    .padding(24)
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
                        Text("Bir kurulumu kayda alın").font(.title3.weight(.semibold))
                        Text(d.autoDetect
                             ? "Otomatik algılama açık: bir disk görüntüsü (.dmg) açtığınızda, bir kurulum paketi (.pkg) çalıştığında ya da Uygulamalar klasörüne yeni bir uygulama geldiğinde kayıt kendiliğinden başlar, kurulum bitince rapor hazırlanır. Yeni uygulamayı ilk açtığınızda yaptıkları da aynı rapora eklenir."
                             : "Otomatik algılama kapalı. Kurmadan önce aşağıdan kaydı başlatın ya da kuracağınız dosyayı seçin.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text("Beklerken işlemci kullanmaz: yalnızca macOS'un \"disk takıldı / uygulama açıldı\" bildirimleri dinlenir. Ayrıntılı dosya kaydı sadece bir kurulum sürerken çalışır.")
                            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        d.startRecording(trigger: .manual, title: "Elle başlatılan kayıt", detail: nil, auto: false)
                    } label: {
                        Label("Kaydı Başlat", systemImage: "record.circle.fill")
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    Button {
                        let p = NSOpenPanel()
                        p.message = "Kuracağınız dosyayı seçin (disk görüntüsü, paket, uygulama ya da arşiv). Watchtower onu açar ve yaptıklarını kaydeder."
                        p.prompt = "İzleyerek Aç"
                        p.allowsMultipleSelection = false
                        p.canChooseDirectories = false
                        p.treatsFilePackagesAsDirectories = false
                        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                        if p.runModal() == .OK, let u = p.url { d.openAndRecord(u) }
                    } label: {
                        Label("Dosya Seç ve İzleyerek Aç…", systemImage: "doc.viewfinder")
                    }
                    Spacer()
                    let failed: Bool = { if case .failed = app.helper.status { return true }; return false }()
                    if app.helper.status == .outdated || app.helper.status == .installing || (failed && app.helper.isInstalled) {
                        Label(failed ? "Yardımcı servis yanıt vermiyor; yeniden kurmak düzeltir." : "Canlı dosya kaydı için yardımcı servisin güncellenmesi gerekiyor.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange).lineLimit(2)
                        Button(app.helper.status == .installing ? "Kuruluyor…" : (failed ? "Yardımcıyı Yeniden Kur" : "Yardımcıyı Güncelle")) {
                            Task { _ = await app.helper.install() }
                        }
                        .disabled(app.helper.status == .installing)
                    } else if app.helper.helperImprovementAvailable {
                        Label("İsteğe bağlı: yardımcı servis güncellenirse dosyaları hangi sürecin yazdığı daha sık görünür (şifre ister).",
                              systemImage: "sparkles")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Button("Şimdi Güncelle") { Task { _ = await app.helper.install() } }.controlSize(.small)
                    } else if !app.helper.isConnected {
                        Label("Yardımcı servis kurulu değil: canlı dosya kaydı olmadan, yalnızca önce/sonra karşılaştırması yapılır.", systemImage: "exclamationmark.triangle")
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
                            Text(d.finalizing ? "Rapor hazırlanıyor…" : "Kaydediliyor").font(.headline).foregroundStyle(.red)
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
                        Button("Vazgeç") { d.discard() }
                        Button { d.finish(reason: "Kaydı siz bitirdiniz; rapor hazır.") } label: {
                            Label("Bitir ve Raporla", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            if d.quietFor > 20 && !d.finalizing {
                Label("\(Int(d.quietFor)) saniyedir yeni bir değişiklik yok. Kurulum bittiyse \"Bitir ve Raporla\"ya basabilirsiniz\(r.trigger == .manual || r.trigger == .openedFile ? "" : "; birazdan kendiliğinden de bitecek").",
                      systemImage: "hourglass")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if r.fileWatchMissing {
                Label("Yardımcı servis bağlı değil: canlı dosya akışı yok. Kayıt bitince önemli konumların önce/sonra karşılaştırması yine raporlanacak.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                StatTile(title: "Eklenen", value: String(created), symbol: "plus.circle.fill", tint: .green)
                StatTile(title: "Değişen", value: String(modified), symbol: "pencil.circle.fill", tint: .yellow)
                StatTile(title: "Silinen", value: String(deleted), symbol: "minus.circle.fill", tint: .red)
                StatTile(title: "Dosya işlemi", value: String(r.eventCount), subtitle: r.otherEventCount > 0 ? "\(r.otherEventCount) ilgisiz işlem ayıklandı" : nil,
                         symbol: "doc.on.doc.fill", tint: .blue)
                StatTile(title: "Dikkat", value: String(r.riskyItems.count), subtitle: "açılışa / sisteme dokunan", symbol: "exclamationmark.shield.fill",
                         tint: r.riskyItems.isEmpty ? .secondary : .orange)
            }
            InstallActivityChart(report: r).frame(height: 150)
            HStack(alignment: .top, spacing: 16) {
                InstallCategoryBreakdown(report: r)
                InstallProcessBreakdown(report: r)
            }
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    CardHeader(title: "Canlı akış", symbol: "waveform.path.ecg", tint: .red, subtitle: "Son işlemler en üstte")
                    if r.events.isEmpty {
                        Text(r.fileWatchMissing ? "Canlı akış için yardımcı servis gerekiyor." : "Henüz bir değişiklik yok. Kurulumu şimdi başlatabilirsiniz.")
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
            let p = top.contains(e.process) ? e.process : "Diğer"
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
                CardHeader(title: "Etkinlik zaman çizelgesi", symbol: "chart.bar.xaxis", tint: .blue, subtitle: "Hangi süreç ne zaman dosya işledi")
                let data = buckets
                if data.isEmpty {
                    Text("Henüz etkinlik yok").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    Chart(data) { b in
                        BarMark(x: .value("Zaman", b.t), y: .value("İşlem", b.count))
                            .foregroundStyle(by: .value("Süreç", b.process))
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
                CardHeader(title: "Nereye ne gitti", symbol: "map.fill", tint: .teal)
                if groups.isEmpty {
                    Text("Henüz yok").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.key) { cat, items in
                    HStack(spacing: 8) {
                        Image(systemName: cat.symbol).foregroundStyle(cat.color).frame(width: 18)
                        Text(cat.title).font(.callout).lineLimit(1)
                        if cat.risk >= 2 { Pill(text: "dikkat", color: .orange) }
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
                CardHeader(title: "Kim yaptı", symbol: "person.2.fill", tint: .purple)
                if top.isEmpty { Text("Henüz yok").font(.callout).foregroundStyle(.secondary) }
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
                CardHeader(title: "Raporlar", symbol: "doc.text.magnifyingglass", tint: .brown,
                           subtitle: d.retentionDays > 0 ? "\(d.retentionDays) günden eski raporlar silinir (sabitlenenler hariç)" : "Siz silene kadar saklanır") {
                    Picker("Saklama", selection: Binding(get: { d.retentionDays }, set: { d.retentionDays = $0 })) {
                        Text("7 gün").tag(7)
                        Text("30 gün").tag(30)
                        Text("90 gün").tag(90)
                        Text("Ben silene kadar").tag(0)
                    }
                    .labelsHidden().fixedSize()
                    if !d.reports.isEmpty {
                        Button("Tümünü Sil") { confirmDeleteAll = true }.controlSize(.small)
                    }
                }
                if d.reports.isEmpty {
                    Text("Henüz rapor yok. Bir kurulum kaydedildiğinde burada görünür.")
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 10)
                } else {
                    ForEach(d.reports) { r in
                        ReportRow(report: r).contentShape(Rectangle()).onTapGesture { select(r.id) }
                        if r.id != d.reports.last?.id { Divider().opacity(0.5) }
                    }
                }
            }
        }
        .confirmationDialog("Sabitlenmemiş tüm raporlar silinsin mi?", isPresented: $confirmDeleteAll) {
            Button("Sil", role: .destructive) { d.deleteAll() }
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
                    if r.uninstalledAt != nil { Pill(text: "Kaldırıldı", color: .secondary, symbol: "trash") }
                }
                Text("\(TR.date(r.started)) · \(r.trigger.title) · \(InstallReportView.durationText(r.duration))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Pill(text: "\(r.created.count) eklendi", color: .green, symbol: "plus")
            if !r.riskyItems.isEmpty || !r.loginItems.isEmpty {
                Pill(text: "\(r.riskyItems.count + r.loginItems.count) dikkat", color: .orange, symbol: "exclamationmark.shield.fill")
            }
            Text(Fmt.bytes(r.addedSize)).font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.white.opacity(0.05) : .clear))
        .onHover { hover = $0 }
    }
}
