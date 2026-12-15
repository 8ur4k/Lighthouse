import SwiftUI
import Charts

struct PerformanceView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let s = app.system.snapshot
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: String(localized: "Performance"), subtitle: String(localized: "CPU, memory, graphics and energy — which app works the Mac how hard"), symbol: "gauge.with.dots.needle.67percent", tint: .orange) {
                HStack(spacing: 8) {
                    Pill(text: app.system.thermalText, color: s.thermal == .nominal ? .green : (s.thermal == .fair ? .yellow : .red), symbol: "thermometer.medium")
                    Pill(text: String(localized: "\(app.processes.processes.count) processes · \(app.processes.threadCount)\(app.processes.restrictedCount > 0 ? "+" : "") threads"), color: .secondary)
                        .help(app.processes.restrictedCount > 0 ? String(localized: "Threads of administrator processes are counted once the helper service is installed") : "")
                }
            }
            HStack(spacing: 12) {
                StatTile(title: String(localized: "CPU"), value: TR.percent(s.cpuTotal), subtitle: String(localized: "User \(TR.percent(s.cpuUser)) · System \(TR.percent(s.cpuSystem))"), symbol: "cpu", tint: .orange,
                         history: app.system.cpuHistory.map { $0.a + $0.b }, historyMax: 100)
                StatTile(title: String(localized: "Memory"), value: Fmt.memory(s.memory.used), subtitle: String(localized: "of \(Fmt.memory(s.memory.total, decimals: 0)) · \(app.system.memoryPressureText)"), symbol: "memorychip", tint: .green,
                         history: app.system.memHistory.map(\.a), historyMax: 100)
                StatTile(title: String(localized: "GPU"), value: TR.percent(s.gpu.utilization), subtitle: s.gpu.model, symbol: "cube.transparent", tint: .purple,
                         history: app.system.gpuHistory.map(\.a), historyMax: 100)
                StatTile(title: String(localized: "Disk"), value: Fmt.rate(s.diskReadRate + s.diskWriteRate), subtitle: String(localized: "read \(Fmt.rate(s.diskReadRate)) · write \(Fmt.rate(s.diskWriteRate))"), symbol: "internaldrive", tint: .pink,
                         history: app.system.diskHistory.map(\.a), secondary: app.system.diskHistory.map(\.b))
            }
            .frame(height: 118)
            TabStrip(items: PerformanceTab.allCases, selection: $app.performanceTab, title: \.title)
            Group {
                switch app.performanceTab {
                case .apps: PerfAppsTab()
                case .processes: ProcessesTab()
                case .cpu: CPUTab()
                case .memory: MemoryTab()
                case .gpu: GPUTab()
                case .energy: EnergyTab()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
    }
}

// MARK: - Apps

struct PerfAppsTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var sort = [KeyPathComparator(\Slot<AppGroup>.item.cpu, order: .reverse)]
    @ViewState private var search = ""
    @ViewState private var hideApple = false

    var body: some View {
        let rows = app.processes.groups.filter { g in
            (search.isEmpty || g.name.localizedCaseInsensitiveContains(search)) && (!hideApple || !g.isApple)
        }.slots(sortedBy: sort)
        let selection = Binding.slotSelection(rows, key: \AppGroup.id, get: { app.selectedGroup }, set: { app.selectedGroup = $0 })
        HStack(spacing: 14) {
            VStack(spacing: 8) {
                HStack {
                    TextField("Search apps", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Toggle("Hide Apple system components", isOn: $hideApple).toggleStyle(.checkbox)
                    Spacer()
                    if app.processes.restrictedCount > 0 && !app.helper.isConnected {
                        Label("\(app.processes.restrictedCount) system processes can't be measured", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            .help("If the helper service is installed, root processes are measured too.")
                    }
                    Text("\(rows.count) apps").font(.caption).foregroundStyle(.secondary)
                }
                Table(rows, selection: selection, sortOrder: $sort) {
                    TableColumn(String(localized: "App"), value: \.item.name) { r in let g = r.item; GroupNameCell(group: g) }.width(min: 220, ideal: 280)
                    TableColumn(String(localized: "CPU"), value: \.item.cpu) { r in let g = r.item;
                        HStack(spacing: 6) {
                            Text(TR.percent(g.cpu)).monospacedDigit().foregroundStyle(g.cpu > 80 ? .orange : .primary).frame(width: 44, alignment: .trailing)
                            UsageBar(fraction: min(1, g.cpu / 100), tint: .orange, height: 4).frame(width: 40)
                        }
                    }.width(100)
                    TableColumn(String(localized: "Memory"), value: \.item.memory) { r in let g = r.item; Text(Fmt.memory(g.memory)).monospacedDigit() }.width(76)
                    TableColumn(String(localized: "GPU"), value: \.item.gpu) { r in let g = r.item; Text(g.gpu >= 0.1 ? TR.percent(g.gpu) : "—").monospacedDigit().foregroundStyle(g.gpu >= 0.1 ? .primary : .secondary) }.width(56)
                    TableColumn(String(localized: "Energy"), value: \.item.power) { r in let g = r.item; EnergyCell(mw: g.power) }.width(76)
                    TableColumn(String(localized: "Disk")) { r in let g = r.item;
                        let d = g.diskReadRate + g.diskWriteRate
                        Text(d > 1024 ? Fmt.rate(d) : "—").monospacedDigit().foregroundStyle(d > 1024 ? .primary : .secondary)
                    }.width(76)
                    TableColumn(String(localized: "Network")) { r in let g = r.item;
                        let n = g.netInRate + g.netOutRate
                        Text(n > 512 ? Fmt.rate(n) : "—").monospacedDigit().foregroundStyle(n > 512 ? Color.wtDown : .secondary)
                    }.width(76)
                    TableColumn(String(localized: "Process"), value: \.item.processCount) { r in let g = r.item; Text("\(g.processCount)").monospacedDigit().foregroundStyle(.secondary) }.width(48)
                }
                .contextMenu(forSelectionType: Int.self) { ids in
                    if let i = ids.first, i < rows.count, let g = app.processes.group(rows[i].item.id) { GroupContextMenu(group: g) }
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .scrollContentBackground(.hidden)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if let id = app.selectedGroup, let g = app.processes.group(id) {
                GroupDetail(group: g)
                    .frame(width: 400)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: app.selectedGroup)
    }
}

struct GroupNameCell: View {
    var group: AppGroup
    var body: some View {
        let g = group
        HStack(spacing: 8) {
            AppIconView(path: g.path, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(g.name).lineLimit(1)
                    if g.isTranslated { Pill(text: "Intel", color: .yellow).help("Runs translated by Rosetta 2; a native version would be more efficient.") }
                }
                Text(g.isApple ? String(localized: "Apple · \(g.processCount) processes") : String(localized: "\(g.processCount) processes")).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .agentHighlight(g.id)
    }
}

struct EnergyCell: View {
    var mw: Double
    var body: some View {
        let (t, c): (String, Color) = mw > 2000 ? (String(localized: "Very high"), .red) : mw > 800 ? (String(localized: "High"), .orange) : mw > 150 ? (String(localized: "Fair"), .yellow) : mw > 5 ? (String(localized: "Low"), .green) : ("—", .secondary)
        Text(t).font(.caption.weight(mw > 800 ? .semibold : .regular)).foregroundStyle(c)
            .help(mw > 5 ? String(localized: "About \(Fmt.power(milliwatts: mw))") : String(localized: "Uses almost no energy"))
    }
}

struct GroupContextMenu: View {
    private var app: AppModel { AppModel.shared }
    var group: AppGroup
    var body: some View {
        Button("Quit \(group.name)") { Task { if let e = await app.quit(group: group, force: false) { app.flash(e, ok: false) } } }
        Button("Force quit") { Task { if let e = await app.quit(group: group, force: true) { app.flash(e, ok: false) } } }
        Divider()
        Button("Pause") { Task { for p in group.pids { _ = await app.signal(pid: p, SIGSTOP) } } }
        Button("Resume") { Task { for p in group.pids { _ = await app.signal(pid: p, SIGCONT) } } }
        Button("Move to background mode (efficiency cores only)") { Task { for p in group.pids { _ = await app.setBackground(pid: p, on: true) } } }
        Divider()
        if let p = group.path { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }
        Button("Show network usage") { app.section = .network; app.networkTab = .apps; app.selectedNetApp = app.network.apps.first { $0.path == group.path || $0.name == group.name }?.id }
    }
}

struct GroupDetail: View {
    private var app: AppModel { AppModel.shared }
    var group: AppGroup
    @ViewState private var confirmForce = false

    var body: some View {
        let g = group
        let procs = app.processes.processes(in: g.id).sorted { $0.cpu > $1.cpu }
        let knowledge = g.pids.first.flatMap { KnownProcesses.lookup(IdentityCache.shared.identity(pid: $0).execName) }
        let stopped = !procs.isEmpty && procs.allSatisfy(\.isStopped)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AppIconView(path: g.path, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.name).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(g.path.map(AIPrivacy.path) ?? g.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let p = g.path { SignatureBadge(info: SignatureCache.shared.lookup(p)) }
                    }
                    Spacer()
                    Button { app.selectedGroup = nil } label: { Image(systemName: "xmark.circle.fill").font(.title3) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if let k = knowledge {
                    Card(padding: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(k.friendly, systemImage: k.safety == .critical ? "exclamationmark.shield.fill" : "info.circle.fill")
                                .font(.callout.weight(.semibold)).foregroundStyle(k.safety == .critical ? .orange : Color.wtAccent)
                            Text(k.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if let b = k.busyReason { Text("When busy: \(b)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            KVSmall(String(localized: "CPU"), TR.percent(g.cpu))
                            KVSmall(String(localized: "Memory"), Fmt.memory(g.memory))
                            KVSmall(String(localized: "GPU"), TR.percent(g.gpu))
                            KVSmall(String(localized: "Energy"), Fmt.power(milliwatts: g.power))
                        }
                        if let h = app.processes.groupHistory[g.id], h.count > 2 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("CPU (last 2 min)").font(.caption2).foregroundStyle(.secondary)
                                Sparkline(values: h, tint: .orange).frame(height: 36)
                            }
                        }
                        if let m = app.processes.groupMemHistory[g.id], m.count > 2 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Memory").font(.caption2).foregroundStyle(.secondary)
                                Sparkline(values: m, tint: .green).frame(height: 30)
                            }
                        }
                        HStack {
                            KVSmall(String(localized: "Disk reads"), Fmt.rate(g.diskReadRate))
                            KVSmall(String(localized: "Disk writes"), Fmt.rate(g.diskWriteRate))
                            KVSmall(String(localized: "Wakeups/s"), String(format: "%.0f", g.wakeups))
                            KVSmall(String(localized: "Threads"), "\(g.threads)")
                        }
                        if let st = g.startTime { Text("Running for: \(Fmt.duration(Date().timeIntervalSince(st)))").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "What would you like to do?"), symbol: "hand.tap", tint: .orange)
                        HStack {
                            Button("Quit") { Task { if let e = await app.quit(group: g, force: false) { app.flash(e, ok: false) } else { app.flash(String(localized: "Quitting \(g.name)")) } } }
                            Button("Force Quit", role: .destructive) { confirmForce = true }
                            Button(stopped ? String(localized: "Resume") : String(localized: "Pause")) {
                                Task { for p in g.pids { _ = await app.signal(pid: p, stopped ? SIGCONT : SIGSTOP) } }
                            }
                            .help("A paused app uses no CPU at all; when resumed it continues where it left off.")
                        }
                        HStack {
                            Menu("Priority") {
                                Button("Low (run slowly in the background)") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: 15) } } }
                                Button("Normal") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: 0) } } }
                                if app.helper.isConnected { Button("High") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: -10) } } } }
                            }
                            .fixedSize()
                            Button("Move to efficiency cores") { Task { for p in g.pids { if let e = await app.setBackground(pid: p, on: true) { app.flash(e, ok: false); break } }; app.flash(String(localized: "\(g.name) now runs only on the efficiency cores")) } }
                                .help("Spares the fan and battery; the app may get a bit slower.")
                        }
                        Text("Quitting and pausing can be undone; force quitting can lose unsaved data.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                AIExplainButton(kind: String(localized: "app / process group"), subject: g.name, facts: {
                    var f: [String: String] = ["ad": g.name, String(localized: "CPU"): TR.percent(g.cpu), String(localized: "memory"): Fmt.memory(g.memory), String(localized: "process count"): "\(g.processCount)",
                                               String(localized: "processes"): procs.prefix(12).map { $0.identity.execName }.joined(separator: ", ")]
                    if let p = g.path { f[String(localized: "location")] = AIPrivacy.path(p) }
                    if let b = g.bundleID { f[String(localized: "bundle ID")] = b }
                    if let s = g.path.flatMap({ SignatureCache.shared.lookup($0) }) { f[String(localized: "signature")] = s.label }
                    return f
                })
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        CardHeader(title: String(localized: "Processes"), symbol: "list.bullet.indent", tint: .secondary, subtitle: String(localized: "\(procs.count) processes"))
                        ForEach(procs.prefix(40)) { p in
                            HStack(spacing: 8) {
                                Text(p.identity.execName).font(.callout).lineLimit(1).truncationMode(.middle)
                                if p.isStopped { Pill(text: String(localized: "Paused"), color: .yellow) }
                                Spacer()
                                Text(TR.percent(p.cpu)).font(.caption.monospacedDigit()).frame(width: 46, alignment: .trailing)
                                Text(Fmt.memory(p.memory)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                            }
                            .contextMenu { ProcessContextMenu(proc: p) }
                        }
                    }
                }
            }
            .padding(.bottom, 10)
        }
        .confirmationDialog("Force quit \(g.name)?", isPresented: $confirmForce) {
            Button("Force Quit", role: .destructive) { Task { if let e = await app.quit(group: g, force: true) { app.flash(e, ok: false) } } }
        } message: { Text("Unsaved documents may be lost.") }
    }
}

struct ProcessContextMenu: View {
    private var app: AppModel { AppModel.shared }
    var proc: ProcStat
    var body: some View {
        let p = proc
        Button("Quit (gently)") { Task { if let e = await app.signal(pid: p.pid, SIGTERM) { app.flash(e, ok: false) } } }
        Button("Force quit") { Task { if let e = await app.signal(pid: p.pid, SIGKILL) { app.flash(e, ok: false) } } }
        Button(p.isStopped ? String(localized: "Resume") : String(localized: "Pause")) { Task { if let e = await app.signal(pid: p.pid, p.isStopped ? SIGCONT : SIGSTOP) { app.flash(e, ok: false) } } }
        Divider()
        Button("Lower priority") { Task { if let e = await app.setPriority(pid: p.pid, nice: 15) { app.flash(e, ok: false) } } }
        Button("Move to efficiency cores") { Task { if let e = await app.setBackground(pid: p.pid, on: true) { app.flash(e, ok: false) } } }
        Divider()
        if let path = p.identity.path, !path.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
        Button("Copy PID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(p.pid), forType: .string) }
    }
}

// MARK: - Processes

struct ProcessesTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var sort = [KeyPathComparator(\Slot<ProcStat>.item.cpu, order: .reverse)]
    @ViewState private var search = ""
    @ViewState private var scope = 0
    @ViewState private var selectedPid: Int32?

    var body: some View {
        let me = getuid()
        let rows = app.processes.processes.filter { p in
            (scope == 0 || (scope == 1 && p.uid == me) || (scope == 2 && p.uid != me))
            && (search.isEmpty || p.identity.execName.localizedCaseInsensitiveContains(search) || p.name.localizedCaseInsensitiveContains(search) || String(p.pid) == search)
        }.slots(sortedBy: sort)
        let selection = Binding.slotSelection(rows, key: \ProcStat.pid, get: { selectedPid }, set: { selectedPid = $0 })
        VStack(spacing: 8) {
            HStack {
                TextField("Process name or PID", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                SegPicker($scope, [(0, String(localized: "All")), (1, String(localized: "Mine")), (2, String(localized: "System"))])
                    .frame(width: 220)
                Spacer()
                Text("\(rows.count) processes").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, selection: selection, sortOrder: $sort) {
                TableColumn(String(localized: "Process"), value: \.item.identity.execName) { r in let p = r.item;
                    HStack(spacing: 6) {
                        AppIconView(path: p.identity.appBundlePath ?? p.identity.path, size: 16)
                        Text(p.identity.execName).lineLimit(1)
                        if p.isStopped { Image(systemName: "pause.circle.fill").foregroundStyle(.yellow) }
                        if p.isTranslated { Text("Intel").font(.caption2).foregroundStyle(.yellow) }
                    }
                }.width(min: 180, ideal: 220)
                TableColumn(String(localized: "App")) { r in let p = r.item; Text(p.identity.groupName).foregroundStyle(.secondary).lineLimit(1) }.width(min: 100, ideal: 140)
                TableColumn("PID", value: \.item.pid) { r in let p = r.item; Text(String(p.pid)).monospacedDigit().foregroundStyle(.secondary) }.width(56)
                TableColumn(String(localized: "User"), value: \.item.user) { r in let p = r.item; Text(p.user).foregroundStyle(.secondary).lineLimit(1) }.width(80)
                TableColumn(String(localized: "CPU"), value: \.item.cpu) { r in let p = r.item; Text(p.isRestricted ? "🔒" : TR.percent(p.cpu)).monospacedDigit() }.width(60)
                TableColumn(String(localized: "Memory"), value: \.item.memory) { r in let p = r.item; Text(p.isRestricted ? "—" : Fmt.memory(p.memory)).monospacedDigit() }.width(72)
                TableColumn(String(localized: "Threads"), value: \.item.threads) { r in let p = r.item; Text(p.isRestricted ? "—" : "\(p.threads)").monospacedDigit().foregroundStyle(.secondary) }.width(56)
                TableColumn(String(localized: "Disk")) { r in let p = r.item; let d = p.diskReadRate + p.diskWriteRate; Text(d > 1024 ? Fmt.rate(d) : "—").monospacedDigit().foregroundStyle(.secondary) }.width(70)
                TableColumn(String(localized: "Energy"), value: \.item.power) { r in let p = r.item; EnergyCell(mw: p.power) }.width(70)
            }
            .contextMenu(forSelectionType: Int.self) { ids in
                if let i = ids.first, i < rows.count, let p = app.processes.process(rows[i].item.pid) { ProcessContextMenu(proc: p) }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if !app.helper.isConnected && app.processes.restrictedCount > 0 {
                HelperRequiredNote(feature: String(localized: "CPU and memory measurement of root processes (🔒)"))
            }
        }
    }
}

// MARK: - CPU

struct CPUTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let s = app.system.snapshot
        let hist = app.system.cpuHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "CPU load"), symbol: "waveform.path.ecg", tint: .orange, subtitle: String(localized: "Last 2 minutes · user and system"))
                            Chart(hist) { p in
                                AreaMark(x: .value(String(localized: "Time"), p.time), y: .value(String(localized: "Load"), p.a), stacking: .standard)
                                    .foregroundStyle(by: .value(String(localized: "Type"), String(localized: "Apps")))
                                AreaMark(x: .value(String(localized: "Time"), p.time), y: .value(String(localized: "Load"), p.b), stacking: .standard)
                                    .foregroundStyle(by: .value(String(localized: "Type"), String(localized: "System (kernel)")))
                            }
                            .chartForegroundStyleScale([String(localized: "Apps"): Color.orange.gradient, String(localized: "System (kernel)"): Color.red.gradient])
                            .chartYScale(domain: 0...100)
                            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%") } } } }
                            .chartXAxis(.hidden)
                            .frame(height: 170)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: String(localized: "Summary"), symbol: "cpu", tint: .orange)
                            KV(key: String(localized: "Chip"), value: app.system.chipName)
                            KV(key: String(localized: "Performance cores"), value: TR.percent(s.pCoreLoad))
                            KV(key: String(localized: "Efficiency cores"), value: TR.percent(s.eCoreLoad))
                            KV(key: String(localized: "Load average (1/5/15 min)"), value: String(format: "%.2f / %.2f / %.2f", s.loadAvg.0, s.loadAvg.1, s.loadAvg.2))
                            KV(key: String(localized: "Thermal state"), value: app.system.thermalText)
                            KV(key: String(localized: "Uptime"), value: Fmt.duration(Date().timeIntervalSince(s.bootTime)))
                            Text(loadExplanation(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: 330)
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: String(localized: "Cores"), symbol: "square.grid.3x3.fill", tint: .orange, subtitle: String(localized: "P = performance, E = efficiency core"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                            ForEach(Array(s.cores.enumerated()), id: \.offset) { i, c in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("\(c.isEfficiency ? "E" : "P")\(c.index)").font(.caption.weight(.semibold)).foregroundStyle(c.isEfficiency ? .teal : .orange)
                                        Spacer()
                                        Text(TR.percent(c.total)).font(.caption.monospacedDigit())
                                    }
                                    Sparkline(values: i < app.system.coreHistory.count ? app.system.coreHistory[i] : [], tint: c.isEfficiency ? .teal : .orange, maxValue: 100)
                                        .frame(height: 30)
                                }
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.03)))
                            }
                        }
                    }
                }
                TopList(title: String(localized: "Top CPU users"), symbol: "flame.fill", tint: .orange,
                        groups: app.processes.groups.sorted { $0.cpu > $1.cpu }, value: { TR.percent($0.cpu) }, fraction: { min(1, $0.cpu / Double(max(1, s.cores.count) * 100)) })
            }
        }
    }

    func loadExplanation(_ s: SystemSnapshot) -> String {
        let n = Double(max(1, s.cores.count))
        let l = s.loadAvg.0
        if l < n * 0.5 { return String(localized: "The CPU is relaxed: waiting work is less than half the number of cores.") }
        if l < n { return String(localized: "The CPU is busy but keeping up.") }
        return String(localized: "More work is waiting than there are cores; the Mac may feel slow. Consider quitting busy apps.")
    }
}

struct TopList: View {
    private var app: AppModel { AppModel.shared }
    var title: String
    var symbol: String
    var tint: Color
    var groups: [AppGroup]
    var value: (AppGroup) -> String
    var fraction: (AppGroup) -> Double
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: title, symbol: symbol, tint: tint)
                ForEach(groups.prefix(8)) { g in
                    Button {
                        app.performanceTab = .apps; app.selectedGroup = g.id
                    } label: {
                        HStack(spacing: 10) {
                            AppIconView(path: g.path, size: 20)
                            Text(g.name).lineLimit(1).frame(width: 200, alignment: .leading)
                            UsageBar(fraction: fraction(g), tint: tint, height: 5)
                            Text(value(g)).font(.callout.monospacedDigit()).frame(width: 80, alignment: .trailing)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Memory

struct MemoryTab: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var purging = false
    var body: some View {
        let m = app.system.snapshot.memory
        let hist = app.system.memHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            CardHeader(title: String(localized: "How is memory used?"), symbol: "memorychip", tint: .green, subtitle: String(localized: "\(Fmt.memory(m.total, decimals: 0)) total"))
                            Pill(text: app.system.memoryPressureText, color: m.pressureLevel >= 4 ? .red : (m.pressureLevel >= 2 ? .yellow : .green), symbol: "gauge.with.dots.needle.33percent")
                        }
                        SegmentedBar(segments: [
                            .init(value: Double(m.app), color: .green, label: String(localized: "Apps")),
                            .init(value: Double(m.wired), color: .orange, label: String(localized: "System (wired)")),
                            .init(value: Double(m.compressed), color: .purple, label: String(localized: "Compressed")),
                            .init(value: Double(m.cached), color: .blue, label: String(localized: "Cache (freed when needed)")),
                            .init(value: Double(m.free), color: Color.white.opacity(0.15), label: String(localized: "Free"))
                        ], height: 16, format: { Fmt.memory($0) })
                        Text(memoryExplanation(m)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            KVSmall(String(localized: "Swap"), "\(Fmt.memory(m.swapUsed)) / \(Fmt.memory(m.swapTotal))")
                            KVSmall(String(localized: "Swapped to disk (since startup)"), String(localized: "\(Fmt.count(m.swapouts)) pages"))
                            KVSmall(String(localized: "Compression (since startup)"), String(localized: "\(Fmt.count(m.compressions)) pages"))
                            Spacer()
                            Button {
                                purging = true
                                Task { if let e = await app.purgeMemory() { app.flash(e, ok: false) } else { app.flash(String(localized: "Disk cache freed")) }; purging = false }
                            } label: { purging ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Free Cache")) }
                            .disabled(!app.helper.isConnected || purging)
                            .help(app.helper.isConnected ? String(localized: "Frees the disk cache; running apps are not touched.") : String(localized: "Helper service needed"))
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Last 2 minutes"), symbol: "chart.xyaxis.line", tint: .green, subtitle: String(localized: "Relative to total memory"))
                        Chart(hist) { p in
                            LineMark(x: .value(String(localized: "Time"), p.time), y: .value("%", p.a)).foregroundStyle(by: .value(String(localized: "Type"), String(localized: "Memory used")))
                            LineMark(x: .value(String(localized: "Time"), p.time), y: .value("%", p.b)).foregroundStyle(by: .value(String(localized: "Type"), String(localized: "Compressed")))
                        }
                        .chartForegroundStyleScale([String(localized: "Memory used"): Color.green, String(localized: "Compressed"): Color.purple])
                        .chartYScale(domain: 0...100)
                        .chartXAxis(.hidden)
                        .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%") } } } }
                        .frame(height: 140)
                    }
                }
                TopList(title: String(localized: "Top memory users"), symbol: "memorychip.fill", tint: .green,
                        groups: app.processes.groups.sorted { $0.memory > $1.memory }, value: { Fmt.memory($0.memory) }, fraction: { Double($0.memory) / Double(max(1, m.total)) })
            }
        }
    }

    func memoryExplanation(_ m: MemoryStats) -> String {
        if m.pressureLevel >= 4 { return String(localized: "Out of memory: macOS keeps swapping to disk, which slows everything down. Quit big apps from the list below.") }
        if m.pressureLevel >= 2 { return String(localized: "Memory is tight: macOS copes by compressing data. Browsers with many tabs and big apps make up most of the load.") }
        return String(localized: "All good. macOS uses free memory as cache; seeing \"little free memory\" is normal — what matters is the pressure level.")
    }
}

// MARK: - GPU

struct GPUTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let g = app.system.snapshot.gpu
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardHeader(title: String(localized: "GPU usage"), symbol: "cube.transparent", tint: .purple, subtitle: String(localized: "Last 2 minutes"))
                            Chart(app.system.gpuHistory) { p in
                                AreaMark(x: .value(String(localized: "Time"), p.time), y: .value("%", p.a))
                                    .foregroundStyle(LinearGradient(colors: [Color.purple.opacity(0.6), Color.purple.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                                    .interpolationMethod(.monotone)
                            }
                            .chartYScale(domain: 0...100)
                            .chartXAxis(.hidden)
                            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))%") } } } }
                            .frame(height: 170)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: g.model, symbol: "cpu.fill", tint: .purple)
                            HStack(spacing: 14) {
                                RingGauge(value: g.utilization / 100, tint: .purple, lineWidth: 7, label: TR.percent(g.utilization), caption: String(localized: "total")).frame(width: 80, height: 80)
                                VStack(alignment: .leading, spacing: 6) {
                                    KV(key: String(localized: "Renderer"), value: TR.percent(g.renderer))
                                    KV(key: String(localized: "Geometry (tiler)"), value: TR.percent(g.tiler))
                                    KV(key: String(localized: "Graphics memory"), value: Fmt.memory(g.memoryInUse))
                                    if g.coreCount > 0 { KV(key: String(localized: "Cores"), value: "\(g.coreCount)") }
                                }
                            }
                            Text("On Apple chips graphics memory is shared with main memory. Games, video editing, browser animations and screen recording use the GPU.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: 340)
                }
                TopList(title: String(localized: "Apps using the GPU"), symbol: "sparkles.tv", tint: .purple,
                        groups: app.processes.groups.filter { $0.gpu > 0.05 }.sorted { $0.gpu > $1.gpu }, value: { TR.percent($0.gpu) }, fraction: { min(1, $0.gpu / 100) })
            }
        }
    }
}

// MARK: - Energy

struct EnergyTab: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let b = app.system.snapshot.battery
        let groups = app.processes.groups.sorted { $0.power > $1.power }
        let total = max(1, groups.reduce(0) { $0 + $1.power })
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if b.present {
                    Card {
                        HStack(spacing: 20) {
                            RingGauge(value: b.percent / 100, tint: b.percent < 20 ? .red : .green, lineWidth: 9, label: String(localized: "\(Int(b.percent))%"), caption: b.isCharging ? String(localized: "charging") : (b.externalConnected ? "prizde" : "pilde"))
                                .frame(width: 110, height: 110)
                            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                                GridRow { Text("Battery health").foregroundStyle(.secondary); Text("\(Int(b.healthPercent))% · \(b.condition)"); Text("Cycles").foregroundStyle(.secondary); Text("\(b.cycleCount)") }
                                GridRow { Text("Temperature").foregroundStyle(.secondary); Text(String(format: "%.1f °C", b.temperatureC)); Text("Power").foregroundStyle(.secondary); Text(String(format: "%.1f W", abs(b.watts))) }
                                GridRow { Text("Time left").foregroundStyle(.secondary); Text(b.timeRemainingMinutes.map { String(localized: "\($0 / 60) h \($0 % 60) min") } ?? String(localized: "calculating")); Text("Adapter").foregroundStyle(.secondary); Text(b.adapterWatts.map { "\($0) W" } ?? "—") }
                                GridRow { Text("Capacity").foregroundStyle(.secondary); Text("\(b.maxCapacity) / \(b.designCapacity) mAh"); Text(""); Text("") }
                            }
                            .font(.callout)
                            Spacer()
                        }
                    }
                } else {
                    Card(padding: 12) {
                        Label("This Mac doesn't run on a battery; below you see the apps' impact on energy and heat.", systemImage: "powerplug.fill")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: String(localized: "Energy impact"), symbol: "bolt.fill", tint: .yellow, subtitle: String(localized: "Energy macOS attributes to each app · right now"))
                        ForEach(groups.prefix(15)) { g in
                            Button { app.performanceTab = .apps; app.selectedGroup = g.id } label: {
                                HStack(spacing: 10) {
                                    AppIconView(path: g.path, size: 20)
                                    Text(g.name).lineLimit(1).frame(width: 200, alignment: .leading)
                                    UsageBar(fraction: g.power / total, tint: .yellow, height: 5)
                                    Text(g.power > 5 ? Fmt.power(milliwatts: g.power) : "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        .frame(width: 60, alignment: .trailing)
                                    EnergyCell(mw: g.power).frame(width: 80, alignment: .trailing)
                                    Text("\(Int(g.wakeups)) wakeups/s").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Text("Apps with many \"wakeups\" keep the CPU from sleeping; they affect battery life and heat the most.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
