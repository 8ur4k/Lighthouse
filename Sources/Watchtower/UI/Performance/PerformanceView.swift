import SwiftUI
import Charts

struct PerformanceView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        @Bindable var app = app
        let s = app.system.snapshot
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Performans", subtitle: "İşlemci, bellek, grafik ve enerji — hangi uygulama ne kadar yoruyor", symbol: "gauge.with.dots.needle.67percent", tint: .orange) {
                HStack(spacing: 8) {
                    Pill(text: app.system.thermalText, color: s.thermal == .nominal ? .green : (s.thermal == .fair ? .yellow : .red), symbol: "thermometer.medium")
                    Pill(text: "\(app.processes.processes.count) süreç · \(app.processes.threadCount)\(app.processes.restrictedCount > 0 ? "+" : "") iş parçacığı", color: .secondary)
                        .help(app.processes.restrictedCount > 0 ? "Yönetici süreçlerinin iş parçacıkları yardımcı servis kurulunca sayılır" : "")
                }
            }
            HStack(spacing: 12) {
                StatTile(title: "İşlemci", value: TR.percent(s.cpuTotal), subtitle: "Kullanıcı \(TR.percent(s.cpuUser)) · Sistem \(TR.percent(s.cpuSystem))", symbol: "cpu", tint: .orange,
                         history: app.system.cpuHistory.map { $0.a + $0.b }, historyMax: 100)
                StatTile(title: "Bellek", value: Fmt.memory(s.memory.used), subtitle: "\(Fmt.memory(s.memory.total, decimals: 0)) içinde · \(app.system.memoryPressureText)", symbol: "memorychip", tint: .green,
                         history: app.system.memHistory.map(\.a), historyMax: 100)
                StatTile(title: "Grafik", value: TR.percent(s.gpu.utilization), subtitle: s.gpu.model, symbol: "cube.transparent", tint: .purple,
                         history: app.system.gpuHistory.map(\.a), historyMax: 100)
                StatTile(title: "Disk", value: Fmt.rate(s.diskReadRate + s.diskWriteRate), subtitle: "okuma \(Fmt.rate(s.diskReadRate)) · yazma \(Fmt.rate(s.diskWriteRate))", symbol: "internaldrive", tint: .pink,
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
                    TextField("Uygulama ara", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Toggle("Apple sistem bileşenlerini gizle", isOn: $hideApple).toggleStyle(.checkbox)
                    Spacer()
                    if app.processes.restrictedCount > 0 && !app.helper.isConnected {
                        Label("\(app.processes.restrictedCount) sistem süreci ölçülemiyor", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            .help("Yardımcı servis kurulursa root süreçleri de ölçülür.")
                    }
                    Text("\(rows.count) uygulama").font(.caption).foregroundStyle(.secondary)
                }
                Table(rows, selection: selection, sortOrder: $sort) {
                    TableColumn("Uygulama", value: \.item.name) { r in let g = r.item; GroupNameCell(group: g) }.width(min: 220, ideal: 280)
                    TableColumn("İşlemci", value: \.item.cpu) { r in let g = r.item;
                        HStack(spacing: 6) {
                            Text(TR.percent(g.cpu)).monospacedDigit().foregroundStyle(g.cpu > 80 ? .orange : .primary).frame(width: 44, alignment: .trailing)
                            UsageBar(fraction: min(1, g.cpu / 100), tint: .orange, height: 4).frame(width: 40)
                        }
                    }.width(100)
                    TableColumn("Bellek", value: \.item.memory) { r in let g = r.item; Text(Fmt.memory(g.memory)).monospacedDigit() }.width(76)
                    TableColumn("Grafik", value: \.item.gpu) { r in let g = r.item; Text(g.gpu >= 0.1 ? TR.percent(g.gpu) : "—").monospacedDigit().foregroundStyle(g.gpu >= 0.1 ? .primary : .secondary) }.width(56)
                    TableColumn("Enerji", value: \.item.power) { r in let g = r.item; EnergyCell(mw: g.power) }.width(76)
                    TableColumn("Disk") { r in let g = r.item;
                        let d = g.diskReadRate + g.diskWriteRate
                        Text(d > 1024 ? Fmt.rate(d) : "—").monospacedDigit().foregroundStyle(d > 1024 ? .primary : .secondary)
                    }.width(76)
                    TableColumn("Ağ") { r in let g = r.item;
                        let n = g.netInRate + g.netOutRate
                        Text(n > 512 ? Fmt.rate(n) : "—").monospacedDigit().foregroundStyle(n > 512 ? Color.wtDown : .secondary)
                    }.width(76)
                    TableColumn("Süreç", value: \.item.processCount) { r in let g = r.item; Text("\(g.processCount)").monospacedDigit().foregroundStyle(.secondary) }.width(48)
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
                    if g.isTranslated { Pill(text: "Intel", color: .yellow).help("Rosetta 2 ile çevrilerek çalışıyor; yerel sürüm daha verimli olur.") }
                }
                Text(g.isApple ? "Apple · \(g.processCount) süreç" : "\(g.processCount) süreç").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .agentHighlight(g.id)
    }
}

struct EnergyCell: View {
    var mw: Double
    var body: some View {
        let (t, c): (String, Color) = mw > 2000 ? ("Çok yüksek", .red) : mw > 800 ? ("Yüksek", .orange) : mw > 150 ? ("Orta", .yellow) : mw > 5 ? ("Düşük", .green) : ("—", .secondary)
        Text(t).font(.caption.weight(mw > 800 ? .semibold : .regular)).foregroundStyle(c)
            .help(mw > 5 ? "Yaklaşık \(Fmt.power(milliwatts: mw))" : "Neredeyse hiç enerji kullanmıyor")
    }
}

struct GroupContextMenu: View {
    private var app: AppModel { AppModel.shared }
    var group: AppGroup
    var body: some View {
        Button("\(group.name) uygulamasından çık") { Task { if let e = await app.quit(group: group, force: false) { app.flash(e, ok: false) } } }
        Button("Zorla çık") { Task { if let e = await app.quit(group: group, force: true) { app.flash(e, ok: false) } } }
        Divider()
        Button("Duraklat") { Task { for p in group.pids { _ = await app.signal(pid: p, SIGSTOP) } } }
        Button("Devam ettir") { Task { for p in group.pids { _ = await app.signal(pid: p, SIGCONT) } } }
        Button("Arka plan moduna al (yalnız verimli çekirdekler)") { Task { for p in group.pids { _ = await app.setBackground(pid: p, on: true) } } }
        Divider()
        if let p = group.path { Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }
        Button("Ağ kullanımını göster") { app.section = .network; app.networkTab = .apps; app.selectedNetApp = app.network.apps.first { $0.path == group.path || $0.name == group.name }?.id }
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
                            if let b = k.busyReason { Text("Yoğunsa: \(b)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            KVSmall("İşlemci", TR.percent(g.cpu))
                            KVSmall("Bellek", Fmt.memory(g.memory))
                            KVSmall("Grafik", TR.percent(g.gpu))
                            KVSmall("Enerji", Fmt.power(milliwatts: g.power))
                        }
                        if let h = app.processes.groupHistory[g.id], h.count > 2 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("İşlemci (son 2 dk)").font(.caption2).foregroundStyle(.secondary)
                                Sparkline(values: h, tint: .orange).frame(height: 36)
                            }
                        }
                        if let m = app.processes.groupMemHistory[g.id], m.count > 2 {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bellek").font(.caption2).foregroundStyle(.secondary)
                                Sparkline(values: m, tint: .green).frame(height: 30)
                            }
                        }
                        HStack {
                            KVSmall("Disk okuma", Fmt.rate(g.diskReadRate))
                            KVSmall("Disk yazma", Fmt.rate(g.diskWriteRate))
                            KVSmall("Uyanma/sn", String(format: "%.0f", g.wakeups))
                            KVSmall("İş parç.", "\(g.threads)")
                        }
                        if let st = g.startTime { Text("Çalışma süresi: \(Fmt.duration(Date().timeIntervalSince(st)))").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Ne yapmak istersiniz?", symbol: "hand.tap", tint: .orange)
                        HStack {
                            Button("Çık") { Task { if let e = await app.quit(group: g, force: false) { app.flash(e, ok: false) } else { app.flash("\(g.name) kapatılıyor") } } }
                            Button("Zorla Çık", role: .destructive) { confirmForce = true }
                            Button(stopped ? "Devam Ettir" : "Duraklat") {
                                Task { for p in g.pids { _ = await app.signal(pid: p, stopped ? SIGCONT : SIGSTOP) } }
                            }
                            .help("Duraklatılan uygulama hiç işlemci kullanmaz; devam ettirince kaldığı yerden sürer.")
                        }
                        HStack {
                            Menu("Öncelik") {
                                Button("Düşük (arka planda yavaş çalışsın)") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: 15) } } }
                                Button("Normal") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: 0) } } }
                                if app.helper.isConnected { Button("Yüksek") { Task { for p in g.pids { _ = await app.setPriority(pid: p, nice: -10) } } } }
                            }
                            .fixedSize()
                            Button("Verimli çekirdeklere al") { Task { for p in g.pids { if let e = await app.setBackground(pid: p, on: true) { app.flash(e, ok: false); break } }; app.flash("\(g.name) artık yalnız verimli çekirdeklerde çalışıyor") } }
                                .help("Fanı ve pili korur; uygulama biraz yavaşlayabilir.")
                        }
                        Text("Kapatma ve duraklatma geri alınabilir işlemlerdir; zorla çıkmak kaydedilmemiş verileri kaybettirebilir.").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                AIExplainButton(kind: "uygulama / süreç grubu", subject: g.name, facts: {
                    var f: [String: String] = ["ad": g.name, "işlemci": TR.percent(g.cpu), "bellek": Fmt.memory(g.memory), "süreç sayısı": "\(g.processCount)",
                                               "süreçler": procs.prefix(12).map { $0.identity.execName }.joined(separator: ", ")]
                    if let p = g.path { f["konum"] = AIPrivacy.path(p) }
                    if let b = g.bundleID { f["paket kimliği"] = b }
                    if let s = g.path.flatMap({ SignatureCache.shared.lookup($0) }) { f["imza"] = s.label }
                    return f
                })
                Card(padding: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        CardHeader(title: "Süreçler", symbol: "list.bullet.indent", tint: .secondary, subtitle: "\(procs.count) süreç")
                        ForEach(procs.prefix(40)) { p in
                            HStack(spacing: 8) {
                                Text(p.identity.execName).font(.callout).lineLimit(1).truncationMode(.middle)
                                if p.isStopped { Pill(text: "Duraklatıldı", color: .yellow) }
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
        .confirmationDialog("\(g.name) zorla kapatılsın mı?", isPresented: $confirmForce) {
            Button("Zorla Çık", role: .destructive) { Task { if let e = await app.quit(group: g, force: true) { app.flash(e, ok: false) } } }
        } message: { Text("Kaydedilmemiş belgeler kaybolabilir.") }
    }
}

struct ProcessContextMenu: View {
    private var app: AppModel { AppModel.shared }
    var proc: ProcStat
    var body: some View {
        let p = proc
        Button("Kapat (nazikçe)") { Task { if let e = await app.signal(pid: p.pid, SIGTERM) { app.flash(e, ok: false) } } }
        Button("Zorla kapat") { Task { if let e = await app.signal(pid: p.pid, SIGKILL) { app.flash(e, ok: false) } } }
        Button(p.isStopped ? "Devam ettir" : "Duraklat") { Task { if let e = await app.signal(pid: p.pid, p.isStopped ? SIGCONT : SIGSTOP) { app.flash(e, ok: false) } } }
        Divider()
        Button("Önceliği düşür") { Task { if let e = await app.setPriority(pid: p.pid, nice: 15) { app.flash(e, ok: false) } } }
        Button("Verimli çekirdeklere al") { Task { if let e = await app.setBackground(pid: p.pid, on: true) { app.flash(e, ok: false) } } }
        Divider()
        if let path = p.identity.path, !path.isEmpty { Button("Finder'da göster") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } }
        Button("PID'yi kopyala") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(p.pid), forType: .string) }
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
                TextField("Süreç adı veya PID", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                SegPicker($scope, [(0, "Tümü"), (1, "Benim"), (2, "Sistem")])
                    .frame(width: 220)
                Spacer()
                Text("\(rows.count) süreç").font(.caption).foregroundStyle(.secondary)
            }
            Table(rows, selection: selection, sortOrder: $sort) {
                TableColumn("Süreç", value: \.item.identity.execName) { r in let p = r.item;
                    HStack(spacing: 6) {
                        AppIconView(path: p.identity.appBundlePath ?? p.identity.path, size: 16)
                        Text(p.identity.execName).lineLimit(1)
                        if p.isStopped { Image(systemName: "pause.circle.fill").foregroundStyle(.yellow) }
                        if p.isTranslated { Text("Intel").font(.caption2).foregroundStyle(.yellow) }
                    }
                }.width(min: 180, ideal: 220)
                TableColumn("Uygulama") { r in let p = r.item; Text(p.identity.groupName).foregroundStyle(.secondary).lineLimit(1) }.width(min: 100, ideal: 140)
                TableColumn("PID", value: \.item.pid) { r in let p = r.item; Text(String(p.pid)).monospacedDigit().foregroundStyle(.secondary) }.width(56)
                TableColumn("Kullanıcı", value: \.item.user) { r in let p = r.item; Text(p.user).foregroundStyle(.secondary).lineLimit(1) }.width(80)
                TableColumn("İşlemci", value: \.item.cpu) { r in let p = r.item; Text(p.isRestricted ? "🔒" : TR.percent(p.cpu)).monospacedDigit() }.width(60)
                TableColumn("Bellek", value: \.item.memory) { r in let p = r.item; Text(p.isRestricted ? "—" : Fmt.memory(p.memory)).monospacedDigit() }.width(72)
                TableColumn("İş parç.", value: \.item.threads) { r in let p = r.item; Text(p.isRestricted ? "—" : "\(p.threads)").monospacedDigit().foregroundStyle(.secondary) }.width(56)
                TableColumn("Disk") { r in let p = r.item; let d = p.diskReadRate + p.diskWriteRate; Text(d > 1024 ? Fmt.rate(d) : "—").monospacedDigit().foregroundStyle(.secondary) }.width(70)
                TableColumn("Enerji", value: \.item.power) { r in let p = r.item; EnergyCell(mw: p.power) }.width(70)
            }
            .contextMenu(forSelectionType: Int.self) { ids in
                if let i = ids.first, i < rows.count, let p = app.processes.process(rows[i].item.pid) { ProcessContextMenu(proc: p) }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if !app.helper.isConnected && app.processes.restrictedCount > 0 {
                HelperRequiredNote(feature: "Root süreçlerinin (🔒) işlemci ve bellek ölçümü")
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
                            CardHeader(title: "İşlemci yükü", symbol: "waveform.path.ecg", tint: .orange, subtitle: "Son 2 dakika · kullanıcı ve sistem")
                            Chart(hist) { p in
                                AreaMark(x: .value("Zaman", p.time), y: .value("Yük", p.a), stacking: .standard)
                                    .foregroundStyle(by: .value("Tür", "Uygulamalar"))
                                AreaMark(x: .value("Zaman", p.time), y: .value("Yük", p.b), stacking: .standard)
                                    .foregroundStyle(by: .value("Tür", "Sistem (çekirdek)"))
                            }
                            .chartForegroundStyleScale(["Uygulamalar": Color.orange.gradient, "Sistem (çekirdek)": Color.red.gradient])
                            .chartYScale(domain: 0...100)
                            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("%\(Int(d))") } } } }
                            .chartXAxis(.hidden)
                            .frame(height: 170)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: "Özet", symbol: "cpu", tint: .orange)
                            KV(key: "Çip", value: app.system.chipName)
                            KV(key: "Performans çekirdekleri", value: TR.percent(s.pCoreLoad))
                            KV(key: "Verimlilik çekirdekleri", value: TR.percent(s.eCoreLoad))
                            KV(key: "Yük ortalaması (1/5/15 dk)", value: String(format: "%.2f / %.2f / %.2f", s.loadAvg.0, s.loadAvg.1, s.loadAvg.2))
                            KV(key: "Isı durumu", value: app.system.thermalText)
                            KV(key: "Açık kalma", value: Fmt.duration(Date().timeIntervalSince(s.bootTime)))
                            Text(loadExplanation(s)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: 330)
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: "Çekirdekler", symbol: "square.grid.3x3.fill", tint: .orange, subtitle: "P = performans, E = verimlilik çekirdeği")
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
                TopList(title: "En çok işlemci kullananlar", symbol: "flame.fill", tint: .orange,
                        groups: app.processes.groups.sorted { $0.cpu > $1.cpu }, value: { TR.percent($0.cpu) }, fraction: { min(1, $0.cpu / Double(max(1, s.cores.count) * 100)) })
            }
        }
    }

    func loadExplanation(_ s: SystemSnapshot) -> String {
        let n = Double(max(1, s.cores.count))
        let l = s.loadAvg.0
        if l < n * 0.5 { return "İşlemci rahat: bekleyen iş, çekirdek sayısının yarısından az." }
        if l < n { return "İşlemci meşgul ama yetişiyor." }
        return "Çekirdek sayısından fazla iş sırada bekliyor; Mac yavaş hissettirebilir. Yoğun uygulamaları kapatmayı düşünün."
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
                            CardHeader(title: "Bellek nasıl kullanılıyor?", symbol: "memorychip", tint: .green, subtitle: "\(Fmt.memory(m.total, decimals: 0)) toplam")
                            Pill(text: app.system.memoryPressureText, color: m.pressureLevel >= 4 ? .red : (m.pressureLevel >= 2 ? .yellow : .green), symbol: "gauge.with.dots.needle.33percent")
                        }
                        SegmentedBar(segments: [
                            .init(value: Double(m.app), color: .green, label: "Uygulamalar"),
                            .init(value: Double(m.wired), color: .orange, label: "Sistem (sabit)"),
                            .init(value: Double(m.compressed), color: .purple, label: "Sıkıştırılmış"),
                            .init(value: Double(m.cached), color: .blue, label: "Önbellek (gerekirse boşalır)"),
                            .init(value: Double(m.free), color: Color.white.opacity(0.15), label: "Boş")
                        ], height: 16, format: { Fmt.memory($0) })
                        Text(memoryExplanation(m)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            KVSmall("Takas (swap)", "\(Fmt.memory(m.swapUsed)) / \(Fmt.memory(m.swapTotal))")
                            KVSmall("Diske takas (açılıştan beri)", "\(Fmt.count(m.swapouts)) sayfa")
                            KVSmall("Sıkıştırma (açılıştan beri)", "\(Fmt.count(m.compressions)) sayfa")
                            Spacer()
                            Button {
                                purging = true
                                Task { if let e = await app.purgeMemory() { app.flash(e, ok: false) } else { app.flash("Disk önbelleği boşaltıldı") }; purging = false }
                            } label: { purging ? AnyView(ProgressView().controlSize(.small)) : AnyView(Text("Önbelleği Boşalt")) }
                            .disabled(!app.helper.isConnected || purging)
                            .help(app.helper.isConnected ? "Disk önbelleğini boşaltır; çalışan uygulamalara dokunmaz." : "Yardımcı servis gerekli")
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Son 2 dakika", symbol: "chart.xyaxis.line", tint: .green, subtitle: "Toplam belleğe oranla")
                        Chart(hist) { p in
                            LineMark(x: .value("Zaman", p.time), y: .value("%", p.a)).foregroundStyle(by: .value("Tür", "Kullanılan bellek"))
                            LineMark(x: .value("Zaman", p.time), y: .value("%", p.b)).foregroundStyle(by: .value("Tür", "Sıkıştırılmış"))
                        }
                        .chartForegroundStyleScale(["Kullanılan bellek": Color.green, "Sıkıştırılmış": Color.purple])
                        .chartYScale(domain: 0...100)
                        .chartXAxis(.hidden)
                        .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("%\(Int(d))") } } } }
                        .frame(height: 140)
                    }
                }
                TopList(title: "En çok bellek kullananlar", symbol: "memorychip.fill", tint: .green,
                        groups: app.processes.groups.sorted { $0.memory > $1.memory }, value: { Fmt.memory($0.memory) }, fraction: { Double($0.memory) / Double(max(1, m.total)) })
            }
        }
    }

    func memoryExplanation(_ m: MemoryStats) -> String {
        if m.pressureLevel >= 4 { return "Bellek yetmiyor: macOS sürekli diske takas yapıyor, bu da her şeyi yavaşlatır. Aşağıdaki listeden büyük uygulamaları kapatın." }
        if m.pressureLevel >= 2 { return "Bellek sıkışık: macOS verileri sıkıştırarak idare ediyor. Çok sekmeli tarayıcılar ve büyük uygulamalar asıl yükü oluşturur." }
        return "Her şey yolunda. macOS boş belleği önbellek olarak kullanır; \"az boş bellek\" görmek normaldir — önemli olan baskı seviyesidir."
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
                            CardHeader(title: "Grafik işlemci kullanımı", symbol: "cube.transparent", tint: .purple, subtitle: "Son 2 dakika")
                            Chart(app.system.gpuHistory) { p in
                                AreaMark(x: .value("Zaman", p.time), y: .value("%", p.a))
                                    .foregroundStyle(LinearGradient(colors: [Color.purple.opacity(0.6), Color.purple.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                                    .interpolationMethod(.monotone)
                            }
                            .chartYScale(domain: 0...100)
                            .chartXAxis(.hidden)
                            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel { if let d = v.as(Double.self) { Text("%\(Int(d))") } } } }
                            .frame(height: 170)
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            CardHeader(title: g.model, symbol: "cpu.fill", tint: .purple)
                            HStack(spacing: 14) {
                                RingGauge(value: g.utilization / 100, tint: .purple, lineWidth: 7, label: TR.percent(g.utilization), caption: "toplam").frame(width: 80, height: 80)
                                VStack(alignment: .leading, spacing: 6) {
                                    KV(key: "Çizim (renderer)", value: TR.percent(g.renderer))
                                    KV(key: "Geometri (tiler)", value: TR.percent(g.tiler))
                                    KV(key: "Grafik belleği", value: Fmt.memory(g.memoryInUse))
                                    if g.coreCount > 0 { KV(key: "Çekirdek", value: "\(g.coreCount)") }
                                }
                            }
                            Text("Apple çiplerinde grafik belleği ana bellekle paylaşılır. Oyunlar, video düzenleme, tarayıcı animasyonları ve ekran kaydı grafik işlemciyi kullanır.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: 340)
                }
                TopList(title: "Grafik işlemciyi kullanan uygulamalar", symbol: "sparkles.tv", tint: .purple,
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
                            RingGauge(value: b.percent / 100, tint: b.percent < 20 ? .red : .green, lineWidth: 9, label: "%\(Int(b.percent))", caption: b.isCharging ? "şarj oluyor" : (b.externalConnected ? "prizde" : "pilde"))
                                .frame(width: 110, height: 110)
                            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                                GridRow { Text("Pil sağlığı").foregroundStyle(.secondary); Text("%\(Int(b.healthPercent)) · \(b.condition)"); Text("Döngü").foregroundStyle(.secondary); Text("\(b.cycleCount)") }
                                GridRow { Text("Sıcaklık").foregroundStyle(.secondary); Text(String(format: "%.1f °C", b.temperatureC)); Text("Güç").foregroundStyle(.secondary); Text(String(format: "%.1f W", abs(b.watts))) }
                                GridRow { Text("Kalan süre").foregroundStyle(.secondary); Text(b.timeRemainingMinutes.map { "\($0 / 60) sa \($0 % 60) dk" } ?? "hesaplanıyor"); Text("Adaptör").foregroundStyle(.secondary); Text(b.adapterWatts.map { "\($0) W" } ?? "—") }
                                GridRow { Text("Kapasite").foregroundStyle(.secondary); Text("\(b.maxCapacity) / \(b.designCapacity) mAh"); Text(""); Text("") }
                            }
                            .font(.callout)
                            Spacer()
                        }
                    }
                } else {
                    Card(padding: 12) {
                        Label("Bu Mac pil ile çalışmıyor; aşağıda uygulamaların enerji ve ısı üzerindeki etkisini görürsünüz.", systemImage: "powerplug.fill")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        CardHeader(title: "Enerji etkisi", symbol: "bolt.fill", tint: .yellow, subtitle: "macOS'un her uygulamaya yazdığı enerji · anlık")
                        ForEach(groups.prefix(15)) { g in
                            Button { app.performanceTab = .apps; app.selectedGroup = g.id } label: {
                                HStack(spacing: 10) {
                                    AppIconView(path: g.path, size: 20)
                                    Text(g.name).lineLimit(1).frame(width: 200, alignment: .leading)
                                    UsageBar(fraction: g.power / total, tint: .yellow, height: 5)
                                    Text(g.power > 5 ? Fmt.power(milliwatts: g.power) : "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        .frame(width: 60, alignment: .trailing)
                                    EnergyCell(mw: g.power).frame(width: 80, alignment: .trailing)
                                    Text("\(Int(g.wakeups)) uyanma/sn").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Text("\"Uyanma\" sayısı yüksek uygulamalar işlemciyi uyumaktan alıkoyar; pil ömrünü ve ısıyı en çok bunlar etkiler.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
