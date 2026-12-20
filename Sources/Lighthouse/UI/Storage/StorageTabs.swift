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
                                Text("Analyzing…").font(.title3.weight(.semibold))
                                Text(storage.cleanupStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            } else if groups.isEmpty {
                                Text(storage.cleanupDone ? String(localized: "Nothing important to clean up was found") : String(localized: "Smart Cleanup")).font(.title3.weight(.semibold))
                                Text("Caches, logs, leftovers of removed apps, old downloads, installers, developer leftovers and more.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(Fmt.bytes(storage.cleanupTotal)) can be cleaned up").font(.title3.weight(.semibold))
                                Text("\(Fmt.bytes(storage.safeCleanupTotal)) of this is completely safe (it recreates itself or is no longer used).").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if storage.cleanupRunning { ProgressView().controlSize(.small) }
                        else {
                            Button(groups.isEmpty ? String(localized: "Analyze") : String(localized: "Analyze Again")) { storage.runCleanupAnalysis() }
                        }
                    }
                }
                if !groups.isEmpty {
                    HStack(spacing: 10) {
                        Button("Select the Safe Ones") { selected = Set(allItems.filter { $0.risk == .safe && $0.kind != .trash }.map(\.path)) }
                        Button("Clear Selection") { selected.removeAll() }.disabled(selected.isEmpty)
                        if app.ai.isAvailable {
                            Button {
                                let inputs = allItems.prefix(200).map { storage.triageInput(path: $0.path, isDir: true, size: $0.size, modified: $0.lastModified, accessed: $0.lastUsed, hint: "\($0.kind.title): \($0.detail)") }
                                Task { await storage.runAITriage(ai: app.ai, items: Array(inputs), note: storage.aiNote) }
                            } label: { Label(storage.aiRunning ? String(localized: "AI is reviewing…") : String(localized: "Have AI Score It"), systemImage: "sparkles") }
                            .disabled(storage.aiRunning)
                            Button(showNote ? String(localized: "Hide Note") : String(localized: "Add Note")) { showNote.toggle() }.buttonStyle(.borderless)
                        }
                        Spacer()
                        Text("\(selItems.count) items · \(Fmt.bytes(selTotal))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Move to Trash") { confirm = true }.buttonStyle(.borderedProminent).tint(selItems.isEmpty ? Color.gray.opacity(0.5) : .purple).disabled(selItems.isEmpty)
                    }
                    if showNote && app.ai.isAvailable {
                        @Bindable var s = storage
                        TextField("Note for the AI: e.g. \"Treat gaming-related ones as important\", \"Delete Xcode leftovers\"", text: $s.aiNote, axis: .vertical)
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
        .confirmationDialog("Move \(selItems.count) items to the Trash?", isPresented: $confirm) {
            Button("Move to Trash (\(Fmt.bytes(selTotal)))") {
                let fails = storage.trash(selItems.map(\.path))
                selected.subtract(selItems.map(\.path))
                app.flash(fails.isEmpty ? String(localized: "\(Fmt.bytes(selTotal)) moved to the Trash") : String(localized: "\(fails.count) items could not be moved (\(fails.first?.1 ?? ""))"), ok: fails.isEmpty)
            }
        } message: { Text("Apps recreate their caches when needed. You can get them back from the Trash.") }
        .confirmationDialog("Empty the Trash?", isPresented: $confirmEmptyTrash) {
            Button("Empty Trash", role: .destructive) {
                Task {
                    await storage.emptyTrash()
                    storage.cleanupGroups.removeAll { $0.kind == .trash }
                    app.flash(String(localized: "Trash emptied"))
                }
            }
        } message: { Text("Files in the Trash are deleted permanently and can't be brought back.") }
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
                        Text("\(g.items.count) items\(selCount > 0 ? String(localized: " · \(selCount) selected") : "")").font(.caption2).foregroundStyle(.secondary)
                    }
                    Pill(text: g.risk.title, color: g.risk.color, symbol: g.risk.symbol)
                    Spacer()
                    Text(Fmt.bytes(g.total)).font(.callout.weight(.semibold).monospacedDigit())
                    if isTrash {
                        Button("Empty") { emptyTrash() }.controlSize(.small)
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
                    if g.items.count > 200 { Text("… and \(g.items.count - 200) more items").font(.caption).foregroundStyle(.secondary) }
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
                        Pill(text: it.appInstalled == false ? String(localized: "\(o) · not installed") : o, color: it.appInstalled == false ? .orange : .secondary)
                    }
                    if it.regenerates { Pill(text: String(localized: "Recreates itself"), color: .green, symbol: "arrow.triangle.2.circlepath") }
                    if let v = app.storage.aiVerdicts[it.path] { AIVerdictChip(verdict: v) }
                }
                Text(it.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text(AIPrivacy.path(it.path)).lineLimit(1).truncationMode(.middle)
                    if let a = it.ageDays { Text(a == 0 ? String(localized: "used today") : String(localized: "untouched for \(a) days")).lineLimit(1).fixedSize() }
                }
                .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            Text(Fmt.bytes(it.size)).font(.callout.monospacedDigit()).lineLimit(1).fixedSize()
            Button { inspect(it.path) } label: { Image(systemName: "info.circle") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Details")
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
    @ViewState private var kindFilter = String(localized: "All")
    @ViewState private var sort = [KeyPathComparator(\LargeRow.size, order: .reverse)]
    @ViewState private var selection: Int32?

    static let kinds: [(String, Set<String>)] = [
        ("Video", ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "mts"]),
        (String(localized: "Image"), ["jpg", "jpeg", "png", "heic", "tiff", "raw", "cr2", "nef", "dng", "psd", "gif"]),
        (String(localized: "Audio"), ["mp3", "wav", "aiff", "flac", "m4a", "aac"]),
        (String(localized: "Document"), ["pdf", "docx", "pptx", "xlsx", "key", "pages", "numbers"]),
        (String(localized: "Archive"), ["zip", "rar", "7z", "tar", "gz", "xz", "bz2", "tgz", "zst", "zstd", "lz4", "lzma"]),
        (String(localized: "Disk image"), ["dmg", "iso", "img", "pkg", "vmdk", "vdi", "qcow2", "ipsw", "sparseimage"]),
        (String(localized: "AI model"), ["gguf", "safetensors", "onnx", "mlmodel", "pt", "pth", "ckpt", "h5", "tflite"]),
        (String(localized: "Database"), ["sqlite", "sqlite3", "db", "realm", "ldb"]),
        // Recognised by where they live rather than by extension (they usually have none).
        (String(localized: "Browser data"), []),
        (String(localized: "Cache"), [])
    ]

    static func kind(of name: String, path: String = "") -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let k = kinds.first(where: { $0.1.contains(ext) })?.0 { return k }
        let p = path.lowercased()
        if p.contains("/huggingface/") || p.contains("/models--") || p.contains("/.ollama/models") || p.contains("/.lmstudio/") { return String(localized: "AI model") }
        if p.contains("/google/chrome/") || p.contains("/bravesoftware/") || p.contains("/firefox/")
            || p.contains("/microsoft edge/") || p.contains("/arc/user data/") || p.contains("/com.apple.safari/") { return String(localized: "Browser data") }
        if p.contains("/pg/base/") || p.contains("/postgres") || p.contains("/mysql/") || p.contains("/mongodb/") { return String(localized: "Database") }
        if p.contains("cache") { return String(localized: "Cache") }
        return String(localized: "Other")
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
                guard kindFilter == String(localized: "All") || k == kindFilter else { return nil }
                return LargeRow(id: i, name: n, path: path, size: s, modified: tree.modified(i) ?? .distantPast, accessed: tree.accessed(i) ?? .distantPast, kind: k)
            }.sorted(using: sort)
        }()
        let total = rows.reduce(Int64(0)) { $0 + $1.size }
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 8) {
                HStack {
                    Picker("At least", selection: $minSize) {
                        Text("50 MB").tag(Int64(50_000_000)); Text("100 MB").tag(Int64(100_000_000)); Text("500 MB").tag(Int64(500_000_000)); Text("1 GB").tag(Int64(1_000_000_000))
                    }.frame(width: 150)
                    Picker("Type", selection: $kindFilter) {
                        Text("All").tag(String(localized: "All"))
                        ForEach(LargeFilesTab.kinds, id: \.0) { k in Text(k.0).tag(k.0) }
                        Text("Other").tag(String(localized: "Other"))
                    }.frame(width: 190)
                    Spacer()
                    if app.ai.isAvailable {
                        Button {
                            Task { await storage.runAITriage(ai: app.ai, items: storage.inputs(forTreeIndices: rows.prefix(150).map(\.id)), note: storage.aiNote) }
                        } label: { Label(storage.aiRunning ? String(localized: "Checking…") : String(localized: "Have AI Score It"), systemImage: "sparkles") }
                        .disabled(storage.aiRunning || rows.isEmpty)
                    }
                    Text("\(rows.count) files · \(Fmt.bytes(total))").font(.caption).foregroundStyle(.secondary)
                }
                Table(rows, selection: Binding(get: { selection }, set: { selection = $0; storage.select($0) }), sortOrder: $sort) {
                    TableColumn(String(localized: "File"), value: \.name) { r in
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
                    TableColumn(String(localized: "Type"), value: \.kind) { r in Text(r.kind).foregroundStyle(.secondary).lineLimit(1) }.width(118)
                    TableColumn(String(localized: "Size"), value: \.size) { r in Text(Fmt.bytes(r.size)).monospacedDigit() }.width(80)
                    TableColumn(String(localized: "Modified"), value: \.modified) { r in Text(TR.ago(r.modified == .distantPast ? nil : r.modified)).foregroundStyle(.secondary) }.width(110)
                    TableColumn(String(localized: "Last opened"), value: \.accessed) { r in Text(TR.ago(r.accessed == .distantPast ? nil : r.accessed)).foregroundStyle(.secondary) }.width(110)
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
                            Text("Looking for duplicates…").font(.title3.weight(.semibold))
                            ProgressView(value: storage.duplicatesProgress).frame(maxWidth: 360)
                        } else if storage.duplicates.isEmpty {
                            Text("Copies of the same file").font(.title3.weight(.semibold))
                            Text("Files larger than 1 MB are found by comparing their contents (by fingerprint), even if their names differ.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("\(storage.duplicates.count) groups · \(Fmt.bytes(storage.duplicatesWasted)) wasted").font(.title3.weight(.semibold))
                            Text("The oldest copy in each group is kept; the extras you mark are moved to the Trash.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if storage.duplicatesRunning { Button("Stop") { storage.cancelDuplicates() } }
                    else { Button(storage.duplicates.isEmpty && !storage.duplicatesSearched ? String(localized: "Find Duplicates") : String(localized: "Search Again")) { marked.removeAll(); storage.findDuplicates() } }
                }
            }
            if storage.duplicates.isEmpty {
                if storage.duplicatesRunning {
                    EmptyStateView(symbol: "doc.on.doc", title: String(localized: "Comparing files"),
                                   message: String(localized: "The contents of files of the same size are compared on this Mac. The largest files come first; the first part goes slower."))
                } else if storage.duplicatesSearched {
                    EmptyStateView(symbol: "checkmark.seal", title: String(localized: "No duplicates found"),
                                   message: String(localized: "No files larger than 1 MB have exactly the same content. Your disk is clean in this respect."))
                } else {
                    EmptyStateView(symbol: "doc.on.doc", title: String(localized: "Ready to find duplicates"),
                                   message: String(localized: "Press \"Find Duplicates\". Files are compared only on this Mac; nothing is deleted or sent anywhere."))
                }
            }
            if !storage.duplicates.isEmpty {
                HStack {
                    Button("Mark the Extras") {
                        var m: Set<String> = []
                        for g in storage.duplicates {
                            let sorted = g.paths.sorted { (created($0) ?? .distantFuture) < (created($1) ?? .distantFuture) }
                            for p in sorted.dropFirst() where !StorageModel.isProtected(p) { m.insert(p) }
                        }
                        marked = m
                    }
                    Button("Clear Marks") { marked.removeAll() }.disabled(marked.isEmpty)
                    Spacer()
                    Text("\(marked.count) copies · \(Fmt.bytes(markedSize))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Move to Trash") { confirm = true }.buttonStyle(.borderedProminent).tint(marked.isEmpty ? Color.gray.opacity(0.5) : .purple).disabled(marked.isEmpty)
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
                                        Pill(text: String(localized: "\(Fmt.bytes(g.wasted)) extra"), color: .orange)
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
                                        Label("All copies are marked — keep at least one.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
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
        .confirmationDialog("Move \(marked.count) copies to the Trash?", isPresented: $confirm) {
            Button("Move to Trash (\(Fmt.bytes(markedSize)))") {
                // Never remove the last remaining copy of a group.
                var paths: [String] = []
                for g in storage.duplicates {
                    let m = g.paths.filter { marked.contains($0) }
                    paths += m.count == g.paths.count ? Array(m.dropFirst()) : m
                }
                let fails = storage.trash(paths)
                marked.subtract(paths)
                app.flash(fails.isEmpty ? String(localized: "Copies moved to the Trash") : String(localized: "\(fails.count) files could not be moved"), ok: fails.isEmpty)
            }
        } message: { Text("At least one copy from each group is always kept.") }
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
                TextField("Search apps", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                if storage.appsLoading { ProgressView().controlSize(.small); Text("Calculating sizes…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text("\(rows.count) apps · \(Fmt.bytes(rows.reduce(Int64(0)) { $0 + $1.size }))").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, sortOrder: $sort) {
                TableColumn(String(localized: "App"), value: \.name) { a in
                    HStack(spacing: 8) {
                        AppIconView(path: a.path, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.name).lineLimit(1)
                            // Outside /Applications the folder is shown too, so two copies of one app can be told apart.
                            let folder = (a.path as NSString).deletingLastPathComponent
                            let place = folder == "/Applications" ? nil : AIPrivacy.path(folder)
                            Text([a.version.map { String(localized: "Version \($0)") } ?? a.bundleID, place].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }.width(min: 220, ideal: 300)
                TableColumn(String(localized: "Size"), value: \.size) { a in Text(a.size > 0 ? Fmt.bytes(a.size) : "…").monospacedDigit() }.width(80)
                TableColumn(String(localized: "Last used")) { a in
                    if running.contains(URL(fileURLWithPath: a.path).standardizedFileURL.path) {
                        Text("Open now").foregroundStyle(.green)
                    } else if let used = a.lastUsed {
                        Text(TR.ago(used)).foregroundStyle(Date().timeIntervalSince(used) > 90 * 86400 ? Color.orange : .secondary)
                    } else {
                        Text("No entries").foregroundStyle(.orange)
                            .help("macOS hasn't recorded this app being opened. It may never have been opened; apps opened at login or by another app (e.g. a game launcher) aren't recorded either.")
                    }
                }.width(130)
                TableColumn(String(localized: "Launch")) { a in Text(a.useCount.map { String(localized: "\($0) times") } ?? "—").foregroundStyle(.secondary) }.width(70)
                TableColumn("") { a in
                    HStack {
                        Button("Remove…") { uninstalling = a }.controlSize(.small)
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
                        EmptyStateView(symbol: "square.grid.2x2", title: String(localized: "Listing apps…"), message: String(localized: "Scanning the application folders; the list arrives in a few seconds."))
                    } else if !search.isEmpty {
                        EmptyStateView(symbol: "magnifyingglass", title: String(localized: "No matching apps"), message: String(localized: "Change the search and try again."))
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
                    Text("Remove \(target.name)?").font(.title3.weight(.semibold))
                    Text("The app and the support files you chose are moved to the Trash. You can get them back if needed.").font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            if let l = leftovers {
                Text(l.isEmpty ? String(localized: "No support files would be left behind.") : String(localized: "Files the app left on the Mac:")).font(.callout.weight(.semibold))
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
                HStack { ProgressView().controlSize(.small); Text("Looking for support files…").foregroundStyle(.secondary) }
            }
            if let e = error { Text(e).foregroundStyle(.red).font(.callout) }
            HStack {
                Text("Total \(Fmt.bytes(total))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Remove") {
                    if let e = app.storage.uninstall(target, leftovers: Array(chosen)) { error = e }
                    else { app.flash(String(localized: "\(target.name) removed · \(Fmt.bytes(total))")); dismiss() }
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
                    CardHeader(title: String(localized: "Using the disk right now"), symbol: "internaldrive", tint: .pink, subtitle: String(localized: "Read + write speed"))
                    if writers.isEmpty { Text("No notable disk activity right now.").font(.callout).foregroundStyle(.secondary) }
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
                    CardHeader(title: String(localized: "File activity (live)"), symbol: "eye", tint: .pink, subtitle: String(localized: "Which app opens, writes and deletes which file")) {
                        Button(helper.fsWatching ? String(localized: "Stop") : String(localized: "Start Watching")) { Task { await helper.setFSWatch(!helper.fsWatching) } }
                            .disabled(!helper.isConnected)
                    }
                    if !helper.isConnected { HelperRequiredNote(feature: String(localized: "Live file activity")) }
                    TextField("Filter app or path", text: $filter).textFieldStyle(.roundedBorder)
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
                                           title: helper.fsWatching ? String(localized: "Waiting for file activity…") : String(localized: "Watching is off"),
                                           message: helper.fsWatching
                                               ? String(localized: "When an app opens, writes or deletes a file, it shows up here instantly.")
                                               : String(localized: "Press \"Start Watching\": which app opens, writes and deletes which file is listed live. File contents are not read."))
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
        if o.contains("write") || o.contains("wrdata") { return String(localized: "Write") }
        if o.contains("read") || o.contains("rddata") { return String(localized: "Read") }
        if o.contains("unlink") || o.contains("rmdir") { return String(localized: "Delete") }
        if o.contains("rename") { return String(localized: "Rename") }
        if o.contains("open") { return String(localized: "Open") }
        if o.contains("mkdir") || o.contains("create") { return String(localized: "Create") }
        if o.contains("stat") || o.contains("getattr") { return String(localized: "Look") }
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
