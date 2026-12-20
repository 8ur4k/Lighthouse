import SwiftUI
import AppKit

struct StorageView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var storage = app.storage
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Storage"), subtitle: String(localized: "See what takes up space, understand what can be deleted, clean up safely"), symbol: "internaldrive.fill", tint: .purple) {
                HStack(spacing: 8) {
                    if storage.tree != nil && !storage.scanning {
                        Button { storage.rescan() } label: { Label("Scan Again", systemImage: "arrow.clockwise") }
                    }
                    ScanTargetMenu()
                }
            }
            VolumesStrip()
            TabStrip(items: StorageModel.Tab.allCases, selection: $storage.tab, title: \.title,
                     badge: { $0 == .cleanup ? (storage.cleanupGroups.isEmpty ? nil : storage.cleanupGroups.count) : nil })
            Group {
                switch storage.tab {
                case .map: needsTree { MapTab() }
                case .cleanup: CleanupTab()
                case .large: needsTree { LargeFilesTab() }
                case .duplicates: needsTree { DuplicatesTab() }
                case .apps: StorageAppsTab()
                case .activity: DiskActivityTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if !storage.collector.isEmpty { CollectorTray().transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
        .animation(.snappy, value: storage.collector.count)
        .onAppear { if storage.volumes.isEmpty { storage.refreshVolumes() } }
    }

    @ViewBuilder
    private func needsTree<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if app.storage.scanning { ScanProgressView() }
        else if app.storage.tree == nil { ScanLanding() }
        else { content() }
    }
}

struct ScanTargetMenu: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        Menu {
            ForEach(app.storage.suggestedTargets, id: \.self) { t in
                Button { app.storage.scan(t) } label: { Label(t.name, systemImage: t.symbol) }
            }
            Divider()
            Button("Choose Folder…") { pickFolder(app.storage) }
        } label: {
            Label("Scan", systemImage: "scope")
        }
        .fixedSize()
    }
}

@MainActor func pickFolder(_ storage: StorageModel) {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = false
    p.prompt = String(localized: "Scan")
    p.message = String(localized: "Choose the folder for Lighthouse to analyze")
    if p.runModal() == .OK, let u = p.url {
        storage.scan(ScanTarget(path: u.path, name: u.lastPathComponent, symbol: "folder"))
    }
}

struct VolumesStrip: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(app.storage.volumes) { v in VolumeCard(volume: v).frame(minWidth: 250) }
            }
        }
        .scrollClipDisabled()
    }
}

struct VolumeCard: View {
    var volume: VolumeInfo
    var body: some View {
        let v = volume
        let usedFrac: Double = Double(v.used) / Double(max(1, v.total))
        let freeFrac: Double = Double(v.available) / Double(max(1, v.total))
        let tint: Color = freeFrac < 0.1 ? .red : .purple
        Card(padding: 12) {
            HStack(spacing: 12) {
                RingGauge(value: usedFrac, tint: tint, lineWidth: 5, label: String(localized: "\(Int(usedFrac * 100))%"))
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: v.isInternal ? "internaldrive" : "externaldrive").foregroundStyle(.secondary)
                        Text(v.name).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    Text("\(Fmt.bytes(v.available)) free · \(Fmt.bytes(v.total))").font(.caption).foregroundStyle(.secondary)
                    if v.purgeable > 500_000_000 {
                        Text("+\(Fmt.bytes(v.purgeable)) macOS frees if needed").font(.caption2).foregroundStyle(.secondary)
                            .help("Purgeable space: files synced with iCloud, caches and local Time Machine snapshots. macOS deletes these itself when it needs room.")
                    }
                }
                if v.isRemovable {
                    Button { try? NSWorkspace.shared.unmountAndEjectDevice(at: v.url) } label: { Image(systemName: "eject.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Eject")
                }
            }
        }
    }
}

struct ScanLanding: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                ZStack {
                    RadarSweep(tint: .purple).frame(width: 150, height: 150)
                    Image(systemName: "internaldrive.fill").font(.system(size: 34)).foregroundStyle(.purple)
                }
                .padding(.top, 20)
                Text("Let's map your disk").font(.title2.weight(.bold))
                Text("Lighthouse scans the place you choose in a few seconds and shows every folder as a ring map. Click to go inside, preview, and see what can be deleted safely. File contents are not read.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                    ForEach(app.storage.suggestedTargets, id: \.self) { t in
                        Button { app.storage.scan(t) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: t.symbol).font(.title3).foregroundStyle(.purple).frame(width: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(t.name).font(.callout.weight(.semibold))
                                    Text(AIPrivacy.path(t.path)).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Button { pickFolder(app.storage) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.badge.plus").font(.title3).foregroundStyle(.secondary).frame(width: 28)
                            Text("Another folder…").font(.callout.weight(.semibold))
                            Spacer()
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke, style: StrokeStyle(lineWidth: 1, dash: [4])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: 720)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct ScanProgressView: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let p = app.storage.progress
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                RadarSweep(tint: .purple).frame(width: 190, height: 190)
                VStack(spacing: 2) {
                    Text(Fmt.bytes(p.bytes)).font(.title2.weight(.bold).monospacedDigit())
                    Text("found").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Scanning \(app.storage.target?.name ?? "")…").font(.title3.weight(.semibold))
            HStack(spacing: 22) {
                KVSmall(String(localized: "File"), p.files.formatted())
                KVSmall(String(localized: "Folder"), p.directories.formatted())
                KVSmall(String(localized: "Time"), String(format: "%.1f sn", p.elapsed))
                if p.restricted > 0 { KVSmall(String(localized: "Inaccessible"), p.restricted.formatted()) }
            }
            .frame(maxWidth: p.restricted > 0 ? 440 : 330)
            Text(AIPrivacy.path(p.currentPath)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 520)
            Button("Cancel") { app.storage.cancelScan() }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Map tab

struct MapTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let storage = app.storage
        if let tree = storage.tree {
            let _ = storage.sunburst.update(tree: tree, focus: storage.focus, revision: storage.revision, showHidden: storage.showHidden)
        }
        VStack(spacing: 10) {
            Breadcrumb()
            GeometryReader { geo in
                // Map, list and details don't all fit on a small window: the list keeps at least `listMin`, the
                // details panel narrows to 280, and the map steps aside (it comes back when there is room).
                let w = geo.size.width
                let inspecting = storage.selected != nil
                let inspectorW: CGFloat = inspecting ? (w >= 1100 ? 320 : 280) : 0
                let listMin: CGFloat = 340
                let rest = w - inspectorW - (inspecting ? 14 : 0) - listMin - 14
                let showMap = rest >= 300
                HStack(alignment: .top, spacing: 14) {
                    if showMap {
                        VStack(spacing: 8) {
                            DiskMapView()
                                .frame(minWidth: 300, maxWidth: 460)
                            MapLegend()
                        }
                        .frame(maxWidth: min(460, rest))
                        .transition(.opacity)
                    }
                    ChildrenList()
                        .frame(minWidth: min(listMin, w))
                    if inspecting {
                        FileInspector()
                            .frame(width: inspectorW)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(width: w, height: geo.size.height, alignment: .topLeading)
                .animation(.snappy, value: inspecting)
                .animation(.snappy, value: showMap)
            }
        }
    }
}

struct MapLegend: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("Each color is an item in the list beside it. The outer rings are what's inside that item.")
            HStack(spacing: 12) {
                Label("Click a ring: go inside", systemImage: "cursorarrow.click")
                Label("Click the center: back", systemImage: "arrow.up.circle")
                HStack(spacing: 4) { Circle().fill(Color.white.opacity(0.22)).frame(width: 8, height: 8); Text("small items") }
            }
            .labelStyle(TightLabelStyle())
        }
        .font(.caption2).foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
}

struct Breadcrumb: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let storage = app.storage
        @Bindable var s = storage
        HStack(spacing: 4) {
            Button { withAnimation(.snappy) { storage.up() } } label: { Image(systemName: "chevron.left") }
                .disabled(storage.focus == 0).buttonStyle(.borderless)
            if let tree = storage.tree {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(tree.ancestors(storage.focus), id: \.self) { i in
                            if i != 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                            Button { withAnimation(.snappy) { storage.drill(i) } } label: {
                                Text(i == 0 ? tree.rootDisplayName : tree.name(i)).font(.callout.weight(i == storage.focus ? .semibold : .regular)).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(i == storage.focus ? Color.primary : .secondary)
                        }
                    }
                }
            }
            Spacer()
            TextField("Search in this folder", text: $s.filterText).textFieldStyle(.roundedBorder).frame(width: 180)
            Picker("Sort", selection: $s.sortMode) {
                ForEach(StorageModel.SortMode.allCases.filter { $0 != .ai || app.ai.isAvailable }) { m in Text(m.title).tag(m) }
            }
            .frame(width: 190)
            Toggle("Show hidden", isOn: $s.showHidden).toggleStyle(.checkbox)
        }
    }
}

struct ChildrenList: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let storage = app.storage
        if let tree = storage.tree {
            let kids = storage.children(of: storage.focus)
            let parentSize = Double(max(1, tree.size[Int(storage.focus)]))
            VStack(spacing: 0) {
                if app.ai.isAvailable { AITriageBar(indices: kids) }
                List(selection: Binding(get: { storage.selected }, set: { storage.select($0) })) {
                    ForEach(kids.prefix(1500), id: \.self) { i in
                        ChildRow(index: i, tree: tree, fraction: Double(tree.size[Int(i)]) / parentSize, color: storage.sunburst.listColor(i, isDir: tree.isDir(i) && !tree.isPackage(i)))
                            .tag(i)
                            .contextMenu { ItemContextMenu(path: storage.realPath(i), size: tree.size[Int(i)], isDir: tree.isDir(i), index: i) }
                    }
                    if kids.count > 1500 { Text("… and \(kids.count - 1500) more items").foregroundStyle(.secondary) }
                    if kids.isEmpty { Text(storage.filterText.isEmpty ? String(localized: "This folder is empty.") : String(localized: "No matching items.")).foregroundStyle(.secondary) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: Int32.self) { _ in } primaryAction: { ids in
                    if let i = ids.first { if tree.isDir(i) && !tree.isPackage(i) { withAnimation(.snappy) { storage.drill(i) } } else { NSWorkspace.shared.open(URL(fileURLWithPath: storage.realPath(i))) } }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
        }
    }
}

struct ChildRow: View {
    private var app: AppModel { AppModel.shared }
    var index: Int32
    var tree: FileTree
    var fraction: Double
    var color: Color = .purple
    var body: some View {
        let storage = app.storage
        let i = index
        let path = storage.realPath(i)
        let isDir = tree.isDir(i)
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 26)
            Image(nsImage: IconCache.shared.icon(forPath: path)).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tree.name(i)).lineLimit(1).truncationMode(.middle)
                    if StorageModel.isProtected(path) { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).help("Protected for the system") }
                    if storage.isCollected(path) { Image(systemName: "tray.full.fill").font(.caption2).foregroundStyle(.purple).help("In the delete list") }
                    if let v = storage.aiVerdicts[path] { AIVerdictChip(verdict: v) }
                }
                // One line that truncates: separate texts in an HStack broke into a letter per line when the list
                // got narrow (inspector open on a small window).
                Text(metaLine(i: i, isDir: isDir))
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.bytes(tree.size[Int(i)])).font(.callout.monospacedDigit())
                Text(Self.percent(fraction)).font(.caption2.monospacedDigit()).foregroundStyle(color)
            }
            .lineLimit(1)
            .fixedSize()
            .help(String(localized: "Share of this folder"))
            if isDir && !tree.isPackage(i) {
                Button { withAnimation(.snappy) { storage.drill(i) } } label: { Image(systemName: "chevron.right.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Go inside")
            }
        }
        .padding(.vertical, 2)
        .onHover { h in if h { storage.hovered = i } else if storage.hovered == i { storage.hovered = nil } }
    }

    private func metaLine(i: Int32, isDir: Bool) -> String {
        var parts: [String] = []
        if isDir { parts.append(String(localized: "\(tree.fileCount[Int(i)].formatted()) items")) }
        if let m = tree.modified(i) { parts.append(String(localized: "changed \(TR.ago(m))")) }
        if let a = tree.accessed(i), let m = tree.modified(i), a.timeIntervalSince(m) > 86400 { parts.append(String(localized: "opened \(TR.ago(a))")) }
        return parts.joined(separator: " · ")
    }

    static func percent(_ f: Double) -> String {
        let p = f * 100
        if p <= 0 { return "0 %" }
        if p < 0.1 { return "<0.1 %" }
        return p < 10 ? String(format: "%.1f %%", p) : String(format: "%.0f %%", p)
    }
}

struct AITriageBar: View {
    private var app: AppModel { AppModel.shared }
    var indices: [Int32]
    @ViewState private var showNote = false
    var body: some View {
        let storage = app.storage
        @Bindable var s = storage
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.pink)
                Text(storage.aiRunning ? String(localized: "AI is reviewing…") : String(localized: "Have the AI score what's in this folder")).font(.caption.weight(.semibold))
                if storage.aiRunning { ProgressView().controlSize(.mini) }
                Spacer()
                Button(showNote ? String(localized: "Hide note") : String(localized: "Add note")) { showNote.toggle() }.buttonStyle(.borderless).font(.caption)
                Button("Score") {
                    let idx = Array(indices.prefix(150))
                    Task { await storage.runAITriage(ai: app.ai, items: storage.inputs(forTreeIndices: idx), note: storage.aiNote) ; if storage.aiError == nil { storage.sortMode = .ai } }
                }
                .controlSize(.small).disabled(storage.aiRunning || indices.isEmpty)
                .help("Only names, paths, sizes and dates are sent; file contents are never sent.")
            }
            if showNote {
                TextField("E.g.: Find the gaming-related ones · Mark Adobe leftovers · Don't touch photos", text: $s.aiNote, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.caption).lineLimit(1...3)
            }
            if let e = storage.aiError { Text(e).font(.caption).foregroundStyle(.red) }
            if let sum = storage.aiSummary, !sum.isEmpty { Text(sum).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(10)
        .background(LinearGradient(colors: [Color.pink.opacity(0.08), Color.purple.opacity(0.05)], startPoint: .leading, endPoint: .trailing))
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }
}

/// Shared context menu for any file or folder row.
struct ItemContextMenu: View {
    private var app: AppModel { AppModel.shared }
    var path: String
    var size: Int64
    var isDir: Bool
    var index: Int32? = nil
    var body: some View {
        let storage = app.storage
        let protected = StorageModel.isProtected(path)
        Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        Button("Show in Finder") { storage.reveal(path) }
        if let i = index { Button("Details and preview") { storage.select(i) } }
        Divider()
        if storage.isCollected(path) {
            Button("Remove from delete list") { storage.uncollect(path) }
        } else {
            Button("Add to delete list") { storage.collect(path: path, size: size) }.disabled(protected)
        }
        Button("Move to Trash") {
            let f = storage.trash([path])
            if let e = f.first { app.flash("\((e.0 as NSString).lastPathComponent): \(e.1)", ok: false) } else { app.flash(String(localized: "Moved to the Trash · \(Fmt.bytes(size))")) }
        }
        .disabled(protected)
        Divider()
        Button("Copy path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
    }
}

// MARK: - Collector

struct CollectorTray: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var confirmTrash = false
    @ViewState private var confirmDelete = false
    @ViewState private var confirmDelete2 = false
    @ViewState private var working = false
    var body: some View {
        let storage = app.storage
        HStack(spacing: 12) {
            Image(systemName: "tray.full.fill").font(.title3).foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 1) {
                Text("Delete list: \(storage.collector.count) items · \(Fmt.bytes(storage.collectorTotal))").font(.callout.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(storage.collector) { c in
                            HStack(spacing: 4) {
                                Image(systemName: c.isDir ? "folder.fill" : "doc.fill").font(.caption2)
                                Text(c.name).font(.caption).lineLimit(1)
                                Text(Fmt.bytes(c.size)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                Button { storage.uncollect(c.path) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                    }
                }
            }
            Spacer()
            Button("Empty List") { storage.collector.removeAll() }.buttonStyle(.borderless)
            Menu {
                Button("Delete Permanently…", role: .destructive) { confirmDelete = true }
            } label: {
                Text("Move to Trash")
            } primaryAction: { confirmTrash = true }
            .fixedSize()
            .disabled(working)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .confirmationDialog("Move \(storage.collector.count) items to the Trash?", isPresented: $confirmTrash) {
            Button("Move to Trash (\(Fmt.bytes(storage.collectorTotal)))") {
                let total = storage.collectorTotal
                let fails = storage.trash(storage.collector.map(\.path))
                app.flash(fails.isEmpty ? String(localized: "\(Fmt.bytes(total)) moved to the Trash") : String(localized: "\(fails.count) items could not be moved: \(fails.first?.1 ?? "")"), ok: fails.isEmpty)
            }
        } message: { Text("You can get them back from the Trash. The space is freed when the Trash is emptied.") }
        .confirmationDialog("Permanent deletion can't be undone", isPresented: $confirmDelete) {
            Button("Continue", role: .destructive) { confirmDelete2 = true }
        } message: { Text("\(storage.collector.count) items (\(Fmt.bytes(storage.collectorTotal))) will be deleted without going through the Trash.") }
        .alert("Are you sure?", isPresented: $confirmDelete2) {
            Button("Delete Permanently", role: .destructive) {
                working = true
                Task {
                    let total = storage.collectorTotal
                    let fails = await storage.deletePermanently(storage.collector.map(\.path), helper: app.helper.isConnected ? app.helper : nil)
                    app.flash(fails.isEmpty ? String(localized: "\(Fmt.bytes(total)) permanently deleted") : String(localized: "\(fails.count) items could not be deleted: \(fails.first?.1 ?? "")"), ok: fails.isEmpty)
                    working = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("These files can't be brought back from anywhere.") }
    }
}
