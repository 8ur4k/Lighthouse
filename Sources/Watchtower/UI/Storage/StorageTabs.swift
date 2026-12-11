import SwiftUI
import AppKit

// MARK: - Smart cleanup

struct CleanupTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var selected: Set<String> = []
    @ViewState private var expanded: Set<CleanupKind> = []
    @ViewState private var inspecting: String?
    @ViewState private var confirm = false
    @ViewState private var confirmEmptyTrash = false
    @ViewState private var showNote = false

    var body: some View {
        let storage = app.storage
        let groups = storage.cleanupGroups
        let allItems = groups.flatMap(\.items)
        let selItems = allItems.filter { selected.contains($0.path) }
        let selTotal = selItems.reduce(Int64(0)) { $0 + $1.size }
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 12) {
                Card(padding: 14) {
                    HStack(spacing: 16) {
                        ZStack {
                            Circle().fill(LinearGradient(colors: [.purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 54, height: 54)
                            Image(systemName: "sparkles").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            if storage.cleanupRunning {
                                Text("Analiz ediliyor…").font(.title3.weight(.semibold))
                                Text(storage.cleanupStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            } else if groups.isEmpty {
                                Text(storage.cleanupDone ? "Temizlenecek önemli bir şey bulunamadı" : "Akıllı Temizlik").font(.title3.weight(.semibold))
                                Text("Önbellekler, günlükler, kaldırılmış uygulamalardan kalanlar, eski indirmeler, yükleyiciler, geliştirici artıkları ve daha fazlası.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(Fmt.bytes(storage.cleanupTotal)) temizlenebilir").font(.title3.weight(.semibold))
                                Text("Bunun \(Fmt.bytes(storage.safeCleanupTotal)) kadarı tamamen güvenli (kendini yeniden oluşturur veya artık kullanılmıyor).").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if storage.cleanupRunning { ProgressView().controlSize(.small) }
                        else {
                            Button(groups.isEmpty ? "Analiz Et" : "Yeniden Analiz Et") { storage.runCleanupAnalysis() }
                        }
                    }
                }
                if !groups.isEmpty {
                    HStack(spacing: 10) {
                        Button("Güvenli Olanları Seç") { selected = Set(allItems.filter { $0.risk == .safe && $0.kind != .trash }.map(\.path)) }
                        Button("Seçimi Temizle") { selected.removeAll() }.disabled(selected.isEmpty)
                        if app.ai.isAvailable {
                            Button {
                                let inputs = allItems.prefix(200).map { storage.triageInput(path: $0.path, isDir: true, size: $0.size, modified: $0.lastModified, accessed: $0.lastUsed, hint: "\($0.kind.title): \($0.detail)") }
                                Task { await storage.runAITriage(ai: app.ai, items: Array(inputs), note: storage.aiNote) }
                            } label: { Label(storage.aiRunning ? "Yapay zeka inceliyor…" : "Yapay Zekaya Puanlat", systemImage: "sparkles") }
                            .disabled(storage.aiRunning)
                            Button(showNote ? "Notu Gizle" : "Not Ekle") { showNote.toggle() }.buttonStyle(.borderless)
                        }
                        Spacer()
                        Text("\(selItems.count) öğe · \(Fmt.bytes(selTotal))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Çöp Sepetine Taşı") { confirm = true }.buttonStyle(.borderedProminent).tint(selItems.isEmpty ? Color.gray.opacity(0.5) : .purple).disabled(selItems.isEmpty)
                    }
                    if showNote && app.ai.isAvailable {
                        @Bindable var s = storage
                        TextField("Yapay zekaya not: ör. \"Oyunlarla ilgili olanları önemli say\", \"Xcode artıklarını sil\"", text: $s.aiNote, axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(1...3)
                    }
                    if let e = storage.aiError { Text(e).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                    if let sum = storage.aiSummary, !sum.isEmpty {
                        Label(sum, systemImage: "sparkles").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(groups) { g in
                                CleanupGroupCard(group: g, selected: $selected, expanded: Binding(get: { expanded.contains(g.kind) }, set: { if $0 { expanded.insert(g.kind) } else { expanded.remove(g.kind) } }),
                                                 inspect: { p in inspecting = p; storage.loadDetails(path: p) },
                                                 emptyTrash: { confirmEmptyTrash = true })
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
                Spacer(minLength: 0)
            }
            if inspecting != nil && storage.details != nil {
                FileInspector().frame(width: 320).transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: storage.details?.path)
        .onAppear { if !storage.cleanupDone && !storage.cleanupRunning { storage.runCleanupAnalysis() } }
        .confirmationDialog("\(selItems.count) öğe Çöp Sepetine taşınsın mı?", isPresented: $confirm) {
            Button("Çöp Sepetine Taşı (\(Fmt.bytes(selTotal)))") {
                let fails = storage.trash(selItems.map(\.path))
                selected.subtract(selItems.map(\.path))
                app.flash(fails.isEmpty ? "\(Fmt.bytes(selTotal)) Çöp Sepetine taşındı" : "\(fails.count) öğe taşınamadı (\(fails.first?.1 ?? ""))", ok: fails.isEmpty)
            }
        } message: { Text("Uygulamalar önbelleklerini gerektiğinde yeniden oluşturur. Çöp Sepeti'nden geri alabilirsiniz.") }
        .confirmationDialog("Çöp Sepeti boşaltılsın mı?", isPresented: $confirmEmptyTrash) {
            Button("Çöp Sepetini Boşalt", role: .destructive) {
                Task {
                    await storage.emptyTrash()
                    storage.cleanupGroups.removeAll { $0.kind == .trash }
                    app.flash("Çöp Sepeti boşaltıldı")
                }
            }
        } message: { Text("Çöp Sepeti'ndeki dosyalar kalıcı olarak silinir ve geri getirilemez.") }
    }
}

struct CleanupGroupCard: View {
    private var app: AppModel { AppModel.shared }
    var group: CleanupGroup
    @Binding var selected: Set<String>
    @Binding var expanded: Bool
    var inspect: (String) -> Void
    var emptyTrash: () -> Void

    var body: some View {
        let g = group
        let paths = Set(g.items.map(\.path))
        let selCount = paths.intersection(selected).count
        let isTrash = g.kind == .trash
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if !isTrash {
                        Toggle("", isOn: Binding(get: { selCount == paths.count && !paths.isEmpty }, set: { on in if on { selected.formUnion(paths) } else { selected.subtract(paths) } }))
                            .toggleStyle(.checkbox).labelsHidden()
                    }
                    Image(systemName: g.kind.symbol).foregroundStyle(g.risk.color).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(g.kind.title).font(.callout.weight(.semibold))
                        Text("\(g.items.count) öğe\(selCount > 0 ? " · \(selCount) seçili" : "")").font(.caption2).foregroundStyle(.secondary)
                    }
                    Pill(text: g.risk.title, color: g.risk.color, symbol: g.risk.symbol)
                    Spacer()
                    Text(Fmt.bytes(g.total)).font(.callout.weight(.semibold).monospacedDigit())
                    if isTrash {
                        Button("Boşalt") { emptyTrash() }.controlSize(.small)
                    }
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 0 : -90))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                if expanded {
                    Divider().opacity(0.4)
                    ForEach(g.items.prefix(200)) { item in
                        CleanupItemRow(item: item, selected: $selected, selectable: !isTrash, inspect: inspect)
                    }
                    if g.items.count > 200 { Text("… ve \(g.items.count - 200) öğe daha").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

struct CleanupItemRow: View {
    private var app: AppModel { AppModel.shared }
    var item: CleanupItem
    @Binding var selected: Set<String>
    var selectable: Bool
    var inspect: (String) -> Void
    var body: some View {
        let it = item
        HStack(alignment: .top, spacing: 10) {
            if selectable {
                Toggle("", isOn: Binding(get: { selected.contains(it.path) }, set: { if $0 { selected.insert(it.path) } else { selected.remove(it.path) } }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            Image(nsImage: IconCache.shared.icon(forPath: it.path)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(it.title).font(.callout).lineLimit(1).truncationMode(.middle)
                    if let o = it.ownerApp {
                        Pill(text: it.appInstalled == false ? "\(o) · yüklü değil" : o, color: it.appInstalled == false ? .orange : .secondary)
                    }
                    if it.regenerates { Pill(text: "Kendini yeniler", color: .green, symbol: "arrow.triangle.2.circlepath") }
                    if let v = app.storage.aiVerdicts[it.path] { AIVerdictChip(verdict: v) }
                }
                Text(it.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(AIPrivacy.path(it.path)).lineLimit(1).truncationMode(.middle)
                    if let a = it.ageDays { Text(a == 0 ? "bugün kullanıldı" : "\(a) gündür dokunulmamış") }
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            Text(Fmt.bytes(it.size)).font(.callout.monospacedDigit())
            Button { inspect(it.path) } label: { Image(systemName: "info.circle") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Ayrıntılar")
        }
        .padding(.vertical, 2)
        .contextMenu { ItemContextMenu(path: it.path, size: it.size, isDir: true) }
    }
}

// MARK: - Large files

struct LargeRow: Identifiable {
    var id: Int32
    var name: String
    var path: String
    var size: Int64
    var modified: Date
    var accessed: Date
    var kind: String
}

struct LargeFilesTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var minSize: Int64 = 100_000_000
    @ViewState private var kindFilter = "Tümü"
    @ViewState private var sort = [KeyPathComparator(\LargeRow.size, order: .reverse)]
    @ViewState private var selection: Int32?

    static let kinds: [(String, Set<String>)] = [
        ("Video", ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "mts"]),
        ("Görsel", ["jpg", "jpeg", "png", "heic", "tiff", "raw", "cr2", "nef", "dng", "psd", "gif"]),
        ("Ses", ["mp3", "wav", "aiff", "flac", "m4a", "aac"]),
        ("Belge", ["pdf", "docx", "pptx", "xlsx", "key", "pages", "numbers"]),
        ("Arşiv", ["zip", "rar", "7z", "tar", "gz", "xz", "bz2", "tgz", "zst", "zstd", "lz4", "lzma"]),
        ("Disk görüntüsü", ["dmg", "iso", "img", "pkg", "vmdk", "vdi", "qcow2", "ipsw", "sparseimage"]),
        ("Yapay zeka modeli", ["gguf", "safetensors", "onnx", "mlmodel", "pt", "pth", "ckpt", "h5", "tflite"]),
        ("Veritabanı", ["sqlite", "sqlite3", "db", "realm", "ldb"]),
        // Recognised by where they live rather than by extension (they usually have none).
        ("Tarayıcı verisi", []),
        ("Önbellek", [])
    ]

    static func kind(of name: String, path: String = "") -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let k = kinds.first(where: { $0.1.contains(ext) })?.0 { return k }
        let p = path.lowercased()
        if p.contains("/huggingface/") || p.contains("/models--") || p.contains("/.ollama/models") || p.contains("/.lmstudio/") { return "Yapay zeka modeli" }
        if p.contains("/google/chrome/") || p.contains("/bravesoftware/") || p.contains("/firefox/")
            || p.contains("/microsoft edge/") || p.contains("/arc/user data/") || p.contains("/com.apple.safari/") { return "Tarayıcı verisi" }
        if p.contains("/pg/base/") || p.contains("/postgres") || p.contains("/mysql/") || p.contains("/mongodb/") { return "Veritabanı" }
        if p.contains("cache") { return "Önbellek" }
        return "Diğer"
    }

    var body: some View {
        let storage = app.storage
        let rows: [LargeRow] = {
            guard let tree = storage.tree else { return [] }
            return storage.largeFiles(limit: 600).compactMap { i -> LargeRow? in
                let s = tree.size[Int(i)]
                guard s >= minSize else { return nil }
                let n = tree.name(i)
                let path = storage.realPath(i)
                let k = LargeFilesTab.kind(of: n, path: path)
                guard kindFilter == "Tümü" || k == kindFilter else { return nil }
                return LargeRow(id: i, name: n, path: path, size: s, modified: tree.modified(i) ?? .distantPast, accessed: tree.accessed(i) ?? .distantPast, kind: k)
            }.sorted(using: sort)
        }()
        let total = rows.reduce(Int64(0)) { $0 + $1.size }
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 8) {
                HStack {
                    Picker("En az", selection: $minSize) {
                        Text("50 MB").tag(Int64(50_000_000)); Text("100 MB").tag(Int64(100_000_000)); Text("500 MB").tag(Int64(500_000_000)); Text("1 GB").tag(Int64(1_000_000_000))
                    }.frame(width: 150)
                    Picker("Tür", selection: $kindFilter) {
                        Text("Tümü").tag("Tümü")
                        ForEach(LargeFilesTab.kinds, id: \.0) { k in Text(k.0).tag(k.0) }
                        Text("Diğer").tag("Diğer")
                    }.frame(width: 190)
                    Spacer()
                    if app.ai.isAvailable {
                        Button {
                            Task { await storage.runAITriage(ai: app.ai, items: storage.inputs(forTreeIndices: rows.prefix(150).map(\.id)), note: storage.aiNote) }
                        } label: { Label(storage.aiRunning ? "İnceleniyor…" : "Yapay Zekaya Puanlat", systemImage: "sparkles") }
                        .disabled(storage.aiRunning || rows.isEmpty)
                    }
                    Text("\(rows.count) dosya · \(Fmt.bytes(total))").font(.caption).foregroundStyle(.secondary)
                }
                Table(rows, selection: Binding(get: { selection }, set: { selection = $0; storage.select($0) }), sortOrder: $sort) {
                    TableColumn("Dosya", value: \.name) { r in
                        HStack(spacing: 8) {
                            Image(nsImage: IconCache.shared.icon(forPath: r.path)).resizable().frame(width: 20, height: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(r.name).lineLimit(1).truncationMode(.middle)
                                    if let v = storage.aiVerdicts[r.path] { AIVerdictChip(verdict: v) }
                                    if storage.isCollected(r.path) { Image(systemName: "tray.full.fill").font(.caption2).foregroundStyle(.purple) }
                                }
                                Text(AIPrivacy.path((r.path as NSString).deletingLastPathComponent)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.width(min: 260, ideal: 380)
                    TableColumn("Tür", value: \.kind) { r in Text(r.kind).foregroundStyle(.secondary).lineLimit(1) }.width(118)
                    TableColumn("Boyut", value: \.size) { r in Text(Fmt.bytes(r.size)).monospacedDigit() }.width(80)
                    TableColumn("Değiştirilme", value: \.modified) { r in Text(TR.ago(r.modified == .distantPast ? nil : r.modified)).foregroundStyle(.secondary) }.width(110)
                    TableColumn("Son erişim", value: \.accessed) { r in Text(TR.ago(r.accessed == .distantPast ? nil : r.accessed)).foregroundStyle(.secondary) }.width(110)
                }
                .contextMenu(forSelectionType: Int32.self) { ids in
                    if let i = ids.first, let r = rows.first(where: { $0.id == i }) { ItemContextMenu(path: r.path, size: r.size, isDir: false, index: i) }
                } primaryAction: { ids in
                    if let i = ids.first, let r = rows.first(where: { $0.id == i }) { NSWorkspace.shared.open(URL(fileURLWithPath: r.path)) }
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if storage.selected != nil && selection != nil {
                FileInspector().frame(width: 320).transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: selection)
    }
}

// MARK: - Duplicates

struct DuplicatesTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var marked: Set<String> = []
    @ViewState private var confirm = false

    var body: some View {
        let storage = app.storage
        let markedSize = storage.duplicates.reduce(Int64(0)) { acc, g in acc + Int64(g.paths.filter { marked.contains($0) }.count) * g.size }
        VStack(spacing: 12) {
            Card(padding: 14) {
                HStack(spacing: 14) {
                    Image(systemName: "doc.on.doc.fill").font(.system(size: 28)).foregroundStyle(.purple)
                    VStack(alignment: .leading, spacing: 3) {
                        if storage.duplicatesRunning {
                            Text("Kopyalar aranıyor…").font(.title3.weight(.semibold))
                            ProgressView(value: storage.duplicatesProgress).frame(maxWidth: 360)
                        } else if storage.duplicates.isEmpty {
                            Text("Aynı dosyanın kopyaları").font(.title3.weight(.semibold))
                            Text("1 MB'tan büyük dosyalar içerikleri karşılaştırılarak (parmak izi ile) bulunur; adları farklı olsa bile.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("\(storage.duplicates.count) grup · \(Fmt.bytes(storage.duplicatesWasted)) boşa harcanıyor").font(.title3.weight(.semibold))
                            Text("Her grupta en eski kopya korunur; işaretlediğiniz fazlalıklar Çöp Sepeti'ne taşınır.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if storage.duplicatesRunning { Button("Durdur") { storage.cancelDuplicates() } }
                    else { Button(storage.duplicates.isEmpty && !storage.duplicatesSearched ? "Kopyaları Bul" : "Yeniden Ara") { marked.removeAll(); storage.findDuplicates() } }
                }
            }
            if storage.duplicates.isEmpty {
                if storage.duplicatesRunning {
                    EmptyStateView(symbol: "doc.on.doc", title: "Dosyalar karşılaştırılıyor",
                                   message: "Aynı boyuttaki dosyaların içerikleri bu Mac'te karşılaştırılır. En büyük dosyalar önce gelir; ilk kısım daha yavaş ilerler.")
                } else if storage.duplicatesSearched {
                    EmptyStateView(symbol: "checkmark.seal", title: "Kopya bulunamadı",
                                   message: "1 MB'tan büyük dosyalar arasında içeriği birebir aynı olan yok. Diskiniz bu açıdan temiz.")
                } else {
                    EmptyStateView(symbol: "doc.on.doc", title: "Kopyaları bulmak için hazır",
                                   message: "\"Kopyaları Bul\"a basın. Dosyalar yalnızca bu Mac'te karşılaştırılır; hiçbir şey silinmez ya da bir yere gönderilmez.")
                }
            }
            if !storage.duplicates.isEmpty {
                HStack {
                    Button("Fazlalıkları İşaretle") {
                        var m: Set<String> = []
                        for g in storage.duplicates {
                            let sorted = g.paths.sorted { (created($0) ?? .distantFuture) < (created($1) ?? .distantFuture) }
                            for p in sorted.dropFirst() where !StorageModel.isProtected(p) { m.insert(p) }
                        }
                        marked = m
                    }
                    Button("İşaretleri Kaldır") { marked.removeAll() }.disabled(marked.isEmpty)
                    Spacer()
                    Text("\(marked.count) kopya · \(Fmt.bytes(markedSize))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Çöp Sepetine Taşı") { confirm = true }.buttonStyle(.borderedProminent).tint(marked.isEmpty ? Color.gray.opacity(0.5) : .purple).disabled(marked.isEmpty)
                }
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(storage.duplicates.sorted { $0.wasted > $1.wasted }.prefix(300)) { g in
                            Card(padding: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Image(nsImage: IconCache.shared.icon(forPath: g.paths.first ?? "")).resizable().frame(width: 22, height: 22)
                                        Text((g.paths.first.map { ($0 as NSString).lastPathComponent }) ?? "").font(.callout.weight(.semibold)).lineLimit(1)
                                        Spacer()
                                        Text("\(g.paths.count) × \(Fmt.bytes(g.size))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Pill(text: "\(Fmt.bytes(g.wasted)) fazlalık", color: .orange)
                                    }
                                    ForEach(g.paths, id: \.self) { p in
                                        HStack(spacing: 8) {
                                            Toggle("", isOn: Binding(get: { marked.contains(p) }, set: { if $0 { marked.insert(p) } else { marked.remove(p) } }))
                                                .toggleStyle(.checkbox).labelsHidden().disabled(StorageModel.isProtected(p))
                                            Text(AIPrivacy.path(p)).font(.caption).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            if let c = created(p) { Text(TR.day(c)).font(.caption2).foregroundStyle(.secondary) }
                                            Button { storage.reveal(p) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).foregroundStyle(.secondary)
                                        }
                                        .contextMenu { ItemContextMenu(path: p, size: g.size, isDir: false) }
                                    }
                                    if g.paths.allSatisfy({ marked.contains($0) }) {
                                        Label("Tüm kopyalar işaretli — en az birini saklayın.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                }
            } else if !storage.duplicatesRunning {
                Spacer()
            }
        }
        .confirmationDialog("\(marked.count) kopya Çöp Sepetine taşınsın mı?", isPresented: $confirm) {
            Button("Çöp Sepetine Taşı (\(Fmt.bytes(markedSize)))") {
                // Never remove the last remaining copy of a group.
                var paths: [String] = []
                for g in storage.duplicates {
                    let m = g.paths.filter { marked.contains($0) }
                    paths += m.count == g.paths.count ? Array(m.dropFirst()) : m
                }
                let fails = storage.trash(paths)
                marked.subtract(paths)
                app.flash(fails.isEmpty ? "Kopyalar Çöp Sepetine taşındı" : "\(fails.count) dosya taşınamadı", ok: fails.isEmpty)
            }
        } message: { Text("Her gruptan en az bir kopya her zaman korunur.") }
    }

    func created(_ p: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: p))?[.creationDate] as? Date }
}

// MARK: - Apps & uninstaller

struct StorageAppsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var sort = [KeyPathComparator(\InstalledApp.size, order: .reverse)]
    @ViewState private var search = ""
    @ViewState private var uninstalling: InstalledApp?

    var body: some View {
        let storage = app.storage
        let rows = storage.apps.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.sorted(using: sort)
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path })
        VStack(spacing: 8) {
            HStack {
                TextField("Uygulama ara", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                if storage.appsLoading { ProgressView().controlSize(.small); Text("Boyutlar hesaplanıyor…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text("\(rows.count) uygulama · \(Fmt.bytes(rows.reduce(Int64(0)) { $0 + $1.size }))").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, sortOrder: $sort) {
                TableColumn("Uygulama", value: \.name) { a in
                    HStack(spacing: 8) {
                        AppIconView(path: a.path, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.name).lineLimit(1)
                            // Outside /Applications the folder is shown too, so two copies of one app can be told apart.
                            let folder = (a.path as NSString).deletingLastPathComponent
                            let place = folder == "/Applications" ? nil : AIPrivacy.path(folder)
                            Text([a.version.map { "Sürüm \($0)" } ?? a.bundleID, place].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }.width(min: 220, ideal: 300)
                TableColumn("Boyut", value: \.size) { a in Text(a.size > 0 ? Fmt.bytes(a.size) : "…").monospacedDigit() }.width(80)
                TableColumn("Son kullanım") { a in
                    if running.contains(URL(fileURLWithPath: a.path).standardizedFileURL.path) {
                        Text("Şu an açık").foregroundStyle(.green)
                    } else if let used = a.lastUsed {
                        Text(TR.ago(used)).foregroundStyle(Date().timeIntervalSince(used) > 90 * 86400 ? Color.orange : .secondary)
                    } else {
                        Text("Kayıt yok").foregroundStyle(.orange)
                            .help("macOS bu uygulamanın açıldığını kaydetmemiş. Hiç açılmamış olabilir; oturum açılışında ya da başka bir uygulama (ör. oyun başlatıcısı) tarafından açılanlar da kaydedilmez.")
                    }
                }.width(130)
                TableColumn("Açılış") { a in Text(a.useCount.map { "\($0) kez" } ?? "—").foregroundStyle(.secondary) }.width(70)
                TableColumn("") { a in
                    HStack {
                        Button("Kaldır…") { uninstalling = a }.controlSize(.small)
                        Button { storage.reveal(a.path) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                    }
                }.width(120)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                if rows.isEmpty {
                    if storage.appsLoading && storage.apps.isEmpty {
                        EmptyStateView(symbol: "square.grid.2x2", title: "Uygulamalar listeleniyor…", message: "Programlar klasörleri taranıyor; liste birkaç saniye içinde gelir.")
                    } else if !search.isEmpty {
                        EmptyStateView(symbol: "magnifyingglass", title: "Eşleşen uygulama yok", message: "Aramayı değiştirip yeniden deneyin.")
                    }
                }
            }
        }
        .onAppear { if storage.apps.isEmpty { storage.loadApps() } }
        .sheet(item: $uninstalling) { a in UninstallSheet(target: a) }
    }
}

struct UninstallSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    var target: InstalledApp
    @ViewState private var leftovers: [(path: String, size: Int64)]?
    @ViewState private var chosen: Set<String> = []
    @ViewState private var error: String?

    var body: some View {
        let total = target.size + (leftovers ?? []).filter { chosen.contains($0.path) }.reduce(Int64(0)) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AppIconView(path: target.path, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(target.name) kaldırılsın mı?").font(.title3.weight(.semibold))
                    Text("Uygulama ve seçtiğiniz destek dosyaları Çöp Sepeti'ne taşınır. Gerekirse geri alabilirsiniz.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            if let l = leftovers {
                Text(l.isEmpty ? "Geride kalacak destek dosyası bulunamadı." : "Uygulamanın Mac'e bıraktığı dosyalar:").font(.callout.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(l, id: \.path) { f in
                            HStack {
                                Toggle("", isOn: Binding(get: { chosen.contains(f.path) }, set: { if $0 { chosen.insert(f.path) } else { chosen.remove(f.path) } })).toggleStyle(.checkbox).labelsHidden()
                                Text(AIPrivacy.path(f.path)).font(.caption).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(Fmt.bytes(f.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            } else {
                HStack { ProgressView().controlSize(.small); Text("Destek dosyaları aranıyor…").foregroundStyle(.secondary) }
            }
            if let e = error { Text(e).foregroundStyle(.red).font(.callout) }
            HStack {
                Text("Toplam \(Fmt.bytes(total))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kaldır") {
                    if let e = app.storage.uninstall(target, leftovers: Array(chosen)) { error = e }
                    else { app.flash("\(target.name) kaldırıldı · \(Fmt.bytes(total))"); dismiss() }
                }
                .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.defaultAction).disabled(leftovers == nil)
            }
        }
        .padding(22)
        .frame(width: 560)
        .task {
            let l = await app.storage.leftovers(for: target)
            leftovers = l
            chosen = Set(l.map(\.path))
        }
    }
}

// MARK: - Live disk activity

struct DiskActivityTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var filter = ""
    var body: some View {
        let helper = app.helper
        let writers = app.processes.groups.filter { $0.diskReadRate + $0.diskWriteRate > 4096 }.sorted { $0.diskReadRate + $0.diskWriteRate > $1.diskReadRate + $1.diskWriteRate }
        HStack(alignment: .top, spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    CardHeader(title: "Şu an diski kullananlar", symbol: "internaldrive", tint: .pink, subtitle: "Okuma + yazma hızı")
                    if writers.isEmpty { Text("Şu an kayda değer disk etkinliği yok.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(writers.prefix(14)) { g in
                        HStack(spacing: 8) {
                            AppIconView(path: g.path, size: 18)
                            Text(g.name).lineLimit(1)
                            Spacer()
                            Text("↓\(Fmt.rate(g.diskReadRate))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text("↑\(Fmt.rate(g.diskWriteRate))").font(.caption.monospacedDigit()).foregroundStyle(.pink)
                        }
                    }
                }
            }
            .frame(width: 360)
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    CardHeader(title: "Dosya etkinliği (canlı)", symbol: "eye", tint: .pink, subtitle: "Hangi uygulama hangi dosyayı açıyor, yazıyor, siliyor") {
                        Button(helper.fsWatching ? "Durdur" : "İzlemeyi Başlat") { Task { await helper.setFSWatch(!helper.fsWatching) } }
                            .disabled(!helper.isConnected)
                    }
                    if !helper.isConnected { HelperRequiredNote(feature: "Canlı dosya etkinliği") }
                    TextField("Uygulama veya yol filtrele", text: $filter).textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(helper.fsEvents.suffix(800).reversed().filter { filter.isEmpty || $0.process.localizedCaseInsensitiveContains(filter) || $0.path.localizedCaseInsensitiveContains(filter) }) { e in
                                HStack(spacing: 8) {
                                    Text(TR.time(e.time)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 60, alignment: .leading)
                                    Text(e.process).font(.caption).lineLimit(1).truncationMode(.tail).frame(width: 140, alignment: .leading).help(e.process)
                                    Text(FSOps.title(e.op)).font(.caption2.weight(.semibold)).foregroundStyle(FSOps.color(e.op)).frame(width: 64, alignment: .leading)
                                    Text(AIPrivacy.path(e.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if e.bytes > 0 { Text(Fmt.bytes(e.bytes)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                    .frame(minHeight: 300)
                    .overlay {
                        if helper.fsEvents.isEmpty && helper.isConnected {
                            EmptyStateView(symbol: "eye",
                                           title: helper.fsWatching ? "Dosya etkinliği bekleniyor…" : "İzleme kapalı",
                                           message: helper.fsWatching
                                               ? "Bir uygulama dosya açtığında, yazdığında ya da sildiğinde burada anında görünür."
                                               : "\"İzlemeyi Başlat\"a basın: hangi uygulamanın hangi dosyayı açtığı, yazdığı ve sildiği canlı listelenir. Dosya içerikleri okunmaz.")
                        }
                    }
                }
            }
        }
    }
}

enum FSOps {
    static func title(_ op: String) -> String {
        let o = op.lowercased()
        if o.contains("write") || o.contains("wrdata") { return "Yazma" }
        if o.contains("read") || o.contains("rddata") { return "Okuma" }
        if o.contains("unlink") || o.contains("rmdir") { return "Silme" }
        if o.contains("rename") { return "Ad değiştir" }
        if o.contains("open") { return "Açma" }
        if o.contains("mkdir") || o.contains("create") { return "Oluşturma" }
        if o.contains("stat") || o.contains("getattr") { return "Bakma" }
        return op
    }
    static func color(_ op: String) -> Color {
        let o = op.lowercased()
        if o.contains("unlink") || o.contains("rmdir") { return .red }
        if o.contains("write") || o.contains("wrdata") { return .pink }
        if o.contains("rename") || o.contains("create") || o.contains("mkdir") { return .orange }
        return .secondary
    }
}
