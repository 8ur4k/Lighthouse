import SwiftUI
import WatchtowerKit

struct RulesView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var addingNet = false
    @ViewState private var addingAlert = false
    @ViewState private var newDomain = ""

    var body: some View {
        let r = app.rules
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScreenHeader(title: "Kurallar", subtitle: "İnternet engelleri, hız sınırları, alan adı engelleri ve otomatik uyarılar", symbol: "slider.horizontal.3", tint: .indigo)
                EnforcementCard()
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: "Uygulama kuralları", symbol: "network.badge.shield.half.filled", tint: .indigo, subtitle: "Bir uygulamanın internetini tamamen kesin veya hızını sınırlayın") {
                            Button { addingNet = true } label: { Label("Kural Ekle", systemImage: "plus") }
                        }
                        if r.netRules.isEmpty {
                            Text("Henüz kural yok. Ağ ekranında bir uygulamayı seçip \"Engelle\" ya da \"Hız sınırı\" diyerek de kural ekleyebilirsiniz.").font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(r.netRules, id: \.id) { rule in NetRuleRow(rule: rule) }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: "Engellenen alan adları", symbol: "nosign", tint: .red, subtitle: "Bu sitelere hiçbir uygulama ulaşamaz (alt alan adları dahil)")
                        HStack {
                            TextField("ör. reklam-sitesi.com", text: $newDomain).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                                .onSubmit(addDomain)
                            Button("Engelle", action: addDomain).disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                            Spacer()
                        }
                        if r.blockedDomains.isEmpty { Text("Engellenen alan adı yok.").font(.callout).foregroundStyle(.secondary) }
                        FlowLayout(spacing: 6) {
                            ForEach(r.blockedDomains, id: \.self) { d in
                                HStack(spacing: 5) {
                                    Image(systemName: "nosign").font(.caption2).foregroundStyle(.red)
                                    Text(d).font(.callout)
                                    Button { r.unblockDomain(d); app.log(.rule, "\(d) engeli kaldırıldı", actor: "Siz") } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill(Color.red.opacity(0.10)))
                            }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        CardHeader(title: "Uyarılar", symbol: "bell.badge.fill", tint: .orange, subtitle: "Watchtower bu durumlarda size bildirim gönderir") {
                            Button { addingAlert = true } label: { Label("Uyarı Ekle", systemImage: "plus") }
                        }
                        ForEach(r.alertRules, id: \.id) { a in
                            HStack(spacing: 10) {
                                Image(systemName: a.kind.symbol).foregroundStyle(.orange).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(a.summary).font(.callout)
                                    if let f = a.lastFired { Text("Son tetiklenme \(TR.ago(f))").font(.caption2).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(get: { a.enabled }, set: { var b = a; b.enabled = $0; r.upsertAlert(b) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
                                Button { r.removeAlert(a.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(.secondary)
                                    .help("Uyarıyı sil").accessibilityLabel("Uyarıyı sil")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 16)
        }
        .sheet(isPresented: $addingNet) { AddNetRuleSheet() }
        .sheet(isPresented: $addingAlert) { AddAlertSheet() }
    }

    func addDomain() {
        var d = newDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let u = URL(string: d), let h = u.host { d = h }
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard d.contains("."), !d.contains(" ") else { app.flash("Geçerli bir alan adı yazın (ör. ornek.com)", ok: false); return }
        app.rules.blockDomain(d)
        app.log(.rule, "\(d) engellendi", actor: "Siz")
        newDomain = ""
    }
}

struct EnforcementCard: View {
    private var app: AppModel { AppModel.shared }
    var body: some View {
        let h = app.helper
        Card(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: h.isConnected ? "checkmark.shield.fill" : "exclamationmark.shield.fill").font(.title2).foregroundStyle(h.isConnected ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    if h.isConnected {
                        Text("Kurallar etkin ve uygulanıyor").font(.callout.weight(.semibold))
                        Text("Şu an \(h.blockedFlows) bağlantı engelleniyor, \(h.limitedFlows) bağlantı sınırlandırılıyor. Kurallar Mac yeniden başlasa bile geçerli kalır.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Kuralları uygulamak için yardımcı servis gerekli").font(.callout.weight(.semibold))
                        Text("İnternet engelleme ve hız sınırı macOS'un güvenlik duvarıyla (pf) yapılır; bunun için bir kez yönetici izni gerekir.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let e = h.enforcementError { Text(e).font(.caption).foregroundStyle(.red) }
                }
                Spacer()
                if !h.isConnected {
                    Button("Yardımcı Servisi Kur") { Task { _ = await h.install() } }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct NetRuleRow: View {
    private var app: AppModel { AppModel.shared }
    var rule: NetPolicyRule
    var body: some View {
        let r = rule
        HStack(spacing: 10) {
            AppIconView(path: r.matchPaths.first.flatMap { ProcKit.outermostAppBundle(of: $0) ?? $0 }, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.appName).font(.callout.weight(.semibold))
                    if r.action == .block { Pill(text: "İnternet kapalı", color: .red, symbol: "nosign") }
                    else { Pill(text: "Sınırlı · ↓\(r.downKbps.map { Fmt.rate(Double($0) * 125) } ?? "∞") ↑\(r.upKbps.map { Fmt.rate(Double($0) * 125) } ?? "∞")", color: .yellow, symbol: "speedometer") }
                }
                Text([r.scopeLabel, r.hostSuffixes.map { "Yalnız: " + $0.joined(separator: ", ") }, "Eklenme \(TR.ago(r.createdAt))"].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { r.enabled }, set: { app.rules.setEnabled(r.id, $0) })).toggleStyle(.switch).labelsHidden().controlSize(.small)
            Button {
                app.rules.remove(ruleID: r.id)
                app.log(.rule, "\(r.appName) kuralı kaldırıldı", actor: "Siz")
            } label: { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(.secondary)
            .help("Kuralı kaldır").accessibilityLabel("Kuralı kaldır")
        }
        .opacity(r.enabled ? 1 : 0.55)
    }
}

struct AddNetRuleSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var appKey = ""
    @ViewState private var block = true
    @ViewState private var down: Double = 1000
    @ViewState private var up: Double = 500

    var body: some View {
        let apps = app.network.apps.filter { !$0.isVPNCarrier }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        VStack(alignment: .leading, spacing: 16) {
            Text("Uygulama kuralı ekle").font(.title3.weight(.semibold))
            Picker("Uygulama", selection: $appKey) {
                Text("Seçin…").tag("")
                ForEach(apps) { a in Text(a.name).tag(a.id) }
            }
            Picker("Ne yapılsın?", selection: $block) {
                Text("İnterneti tamamen kes").tag(true)
                Text("Hızını sınırla").tag(false)
            }
            .pickerStyle(.radioGroup)
            if !block {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("İndirme en fazla"); Spacer(); Text(Fmt.rate(down * 125)).monospacedDigit() }
                    Slider(value: $down, in: 64...100_000, step: 64)
                    HStack { Text("Yükleme en fazla"); Spacer(); Text(Fmt.rate(up * 125)).monospacedDigit() }
                    Slider(value: $up, in: 64...50_000, step: 64)
                }
                .font(.callout)
            }
            if !app.helper.isConnected { HelperRequiredNote(feature: "Kuralların uygulanması") }
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ekle") {
                    guard let a = app.network.app(appKey) else { return }
                    let paths = a.path.map { [$0] } ?? []
                    if block { app.blockApp(key: a.id, name: a.name, paths: paths) }
                    else { app.limitApp(key: a.id, name: a.name, paths: paths, downKbps: Int(down), upKbps: Int(up)) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(appKey.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct AddAlertSheet: View {
    private var app: AppModel { AppModel.shared }
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind: AlertRule.Kind = .appDataPerDay
    @ViewState private var appKey = ""
    @ViewState private var threshold: Double = 1000

    var body: some View {
        let netApps = app.network.apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let groups = app.processes.groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        VStack(alignment: .leading, spacing: 16) {
            Text("Uyarı ekle").font(.title3.weight(.semibold))
            Picker("Ne zaman?", selection: $kind) {
                ForEach(AlertRule.Kind.allCases, id: \.self) { k in Text(k.title).tag(k) }
            }
            if kind == .appDataPerDay || kind == .appCPU || kind == .appMemory {
                Picker("Uygulama", selection: $appKey) {
                    Text("Herhangi bir uygulama").tag("")
                    if kind == .appDataPerDay { ForEach(netApps) { a in Text(a.name).tag(a.id) } }
                    else { ForEach(groups) { g in Text(g.name).tag(g.id) } }
                }
            }
            if kind.needsThreshold {
                HStack {
                    Text("Eşik")
                    TextField("", value: $threshold, format: .number).textFieldStyle(.roundedBorder).frame(width: 110)
                    Text(kind.unit)
                }
            }
            HStack {
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ekle") {
                    let name = kind == .appDataPerDay ? app.network.app(appKey)?.name : app.processes.group(appKey)?.name
                    app.rules.upsertAlert(AlertRule(kind: kind, appKey: appKey.isEmpty ? nil : appKey, appName: appKey.isEmpty ? nil : name, threshold: threshold))
                    app.log(.rule, "Uyarı eklendi", detail: kind.title, actor: "Siz")
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onChange(of: kind) { _, k in
            switch k {
            case .appDataPerDay: threshold = 1000
            case .appCPU: threshold = 80
            case .appMemory: threshold = 2000
            case .diskFree: threshold = 15
            default: break
            }
            appKey = ""
        }
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    private var app: AppModel { AppModel.shared }
    @ViewState private var kind: ActivityEvent.Kind?
    @ViewState private var actor = 0
    @ViewState private var search = ""
    @ViewState private var confirmClear = false

    var body: some View {
        // Stored newest first (ActivityLog inserts at 0): keep that order, the latest event on top.
        let events = app.activity.events.filter { e in
            (kind == nil || e.kind == kind)
            && (actor == 0 || (actor == 1 && e.actor == "Siz") || (actor == 2 && (e.actor ?? "Watchtower") == "Watchtower") || (actor == 3 && e.actor != nil && e.actor != "Siz" && e.actor != "Watchtower"))
            && (search.isEmpty || e.title.localizedCaseInsensitiveContains(search) || (e.detail ?? "").localizedCaseInsensitiveContains(search))
        }
        let days = Dictionary(grouping: events) { Calendar.current.startOfDay(for: $0.time) }.sorted { $0.key > $1.key }
        VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(title: "Etkinlik", subtitle: "Watchtower'ın gördüğü ve yapılan her şey: ne, ne zaman, kim yaptı", symbol: "clock.arrow.circlepath", tint: .gray) {
                Button("Geçmişi Temizle") { confirmClear = true }.disabled(app.activity.events.isEmpty)
            }
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        KindChip(title: "Tümü", symbol: "square.grid.2x2", color: .secondary, on: kind == nil) { kind = nil }
                        ForEach(ActivityEvent.Kind.allCases, id: \.self) { k in
                            KindChip(title: k.title, symbol: k.symbol, color: k.color, on: kind == k) { kind = kind == k ? nil : k }
                        }
                    }
                }
                Picker("", selection: $actor) { Text("Herkes").tag(0); Text("Siz").tag(1); Text("Watchtower").tag(2); Text("Yapay zeka").tag(3) }
                    .pickerStyle(.segmented).frame(width: 330)
                TextField("Ara", text: $search).textFieldStyle(.roundedBorder).frame(width: 160)
            }
            if events.isEmpty {
                EmptyStateView(symbol: "clock", title: "Kayıt yok", message: "Yeni uygulamalar, değişiklikler, uyarılar ve yaptığınız işlemler burada zaman çizelgesi olarak birikir.")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                    ForEach(days, id: \.key) { day, list in
                        Section {
                            VStack(spacing: 0) {
                                ForEach(list) { e in ActivityRow(event: e) }
                            }
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
                        } header: {
                            Text(dayTitle(day)).font(.callout.weight(.semibold)).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).background(.background.opacity(0.9))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
        .confirmationDialog("Tüm etkinlik geçmişi silinsin mi?", isPresented: $confirmClear) {
            Button("Geçmişi Sil", role: .destructive) { app.activity.clear() }
        }
    }

    func dayTitle(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Bugün" }
        if Calendar.current.isDateInYesterday(d) { return "Dün" }
        return TR.day(d)
    }
}

struct KindChip: View {
    var title: String
    var symbol: String
    var color: Color
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.caption.weight(on ? .semibold : .regular))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(on ? color.opacity(0.25) : Color.white.opacity(0.05)))
                .foregroundStyle(on ? Color.primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}

struct ActivityRow: View {
    var event: ActivityEvent
    var body: some View {
        let e = event
        HStack(alignment: .top, spacing: 12) {
            Text(TR.time(e.time)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 52, alignment: .leading)
            ZStack {
                Circle().fill(e.kind.color.opacity(0.18)).frame(width: 26, height: 26)
                Image(systemName: e.kind.symbol).font(.caption).foregroundStyle(e.kind.color)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(e.title).font(.callout.weight(e.severity >= 2 ? .semibold : .regular))
                    if e.severity >= 2 { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(e.severity >= 3 ? .red : .orange) }
                }
                if let d = e.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            if let a = e.actor { Pill(text: a, color: a == "Siz" ? .blue : (a == "Watchtower" ? .secondary : .pink), symbol: a == "Siz" ? "person.fill" : (a == "Watchtower" ? "binoculars.fill" : "sparkles")) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider().opacity(0.3).padding(.leading, 76) }
    }
}
