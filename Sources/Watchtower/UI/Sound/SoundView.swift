import SwiftUI
import AppKit

/// The mixer inside Watchtower: the same controls as the menu bar panel, with more room and detail.
struct SoundView: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let m = app.mixer
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: "Ses Mikseri", subtitle: "Her uygulamanın sesi ayrı: kıs, sustur, %300'e kadar yükselt, başka bir çıkışa gönder.",
                             symbol: AppSection.sound.symbol, tint: AppSection.sound.tint) {
                    Toggle("Menü çubuğunda", isOn: Binding(get: { m.showsMenuBarItem }, set: { m.showsMenuBarItem = $0 }))
                        .toggleStyle(.switch).controlSize(.small)
                }
                if m.permission == .denied {
                    Card { PermissionNote() }
                }
                HStack(alignment: .top, spacing: 16) {
                    systemCard
                    devicesCard
                }
                micPriorityCard
                appsCard
                infoCard
            }
            .padding(24)
        }
        .onAppear { m.viewAppeared() }
        .onDisappear { m.viewDisappeared() }
    }

    private var systemCard: some View {
        let m = app.mixer
        let out = m.outputs.first { $0.uid == m.defaultOutputUID }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: "Sistem Sesi", symbol: "speaker.wave.3.fill", tint: .pink)
                HStack(spacing: 12) {
                    Button { m.setMasterMuted(!m.masterMuted) } label: {
                        Image(systemName: m.masterMuted ? "speaker.slash.fill" : (out?.symbol ?? "speaker.wave.2.fill"))
                            .font(.title3).frame(width: 28)
                    }.buttonStyle(.plain).help(m.masterMuted ? "Sesi aç" : "Sessize al")
                    CCSlider(value: m.masterMuted ? 0 : m.masterVolume, dimmed: !m.masterSettable, height: 8) { m.setMasterVolume($0) }
                    Text(m.masterMuted ? "Sessiz" : percentText(m.masterVolume)).font(.callout.monospacedDigit()).frame(width: 56, alignment: .trailing)
                }
                if !m.masterSettable {
                    Text("Bu çıkışın sesi buradan değiştirilemiyor (ör. HDMI); sesini aygıtın kendisinden ayarlayın.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var devicesCard: some View {
        let m = app.mixer
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: "Aygıtlar", symbol: "hifispeaker.2.fill", tint: .blue)
                HStack {
                    Text("Çıkış").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { m.defaultOutputUID }, set: { m.setDefaultOutput($0) })) {
                        ForEach(m.outputs) { d in Label(d.name, systemImage: d.symbol).tag(d.uid) }
                    }.labelsHidden()
                }
                HStack {
                    Text("Mikrofon").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Picker("", selection: Binding(get: { m.defaultInputUID }, set: { m.setDefaultInput($0) })) {
                        ForEach(m.inputs) { d in Label(d.name, systemImage: d.symbol).tag(d.uid) }
                    }.labelsHidden()
                }
            }
        }
    }

    private var micPriorityCard: some View {
        let m = app.mixer
        let p = m.micPriority
        let preferred = m.preferredInput()
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: "Mikrofon Önceliği", symbol: "mic.badge.plus", tint: .red,
                           subtitle: "Bir mikrofon takıldığında ya da çıkarıldığında sistem mikrofonu bu sıraya göre seçilir") {
                    Toggle("Otomatik", isOn: Binding(get: { p.enabled }, set: { m.setMicPriorityEnabled($0) }))
                        .toggleStyle(.switch).controlSize(.small)
                }
                if p.list.isEmpty {
                    Text("Henüz liste boş. Önce en çok istediğiniz mikrofonu ekleyin, sonra ikinciyi. Listede olmayan bir mikrofon (ör. AirPods) bağlandığında sistem ona geçmeye çalışsa bile listedeki bağlı mikrofon seçili kalır.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(p.list.enumerated()), id: \.element.id) { i, e in
                    let connected = m.isConnected(e)
                    let isPreferred = preferred.map { $0.uid == e.uid || $0.name == e.name } ?? false
                    let inUse = m.inputs.first { $0.uid == m.defaultInputUID }.map { $0.uid == e.uid || $0.name == e.name } ?? false
                    HStack(spacing: 10) {
                        Text("\(String(i + 1)).").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
                        Image(systemName: e.symbol).frame(width: 20).foregroundStyle(connected ? Color.primary : Color.secondary)
                        Circle().fill(connected ? Color.green : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                        Text(e.name).font(.callout).foregroundStyle(connected ? Color.primary : Color.secondary).lineLimit(1)
                        if inUse { Pill(text: "Sistem mikrofonu", color: .red, symbol: "mic.fill") }
                        else if !connected { Text("bağlı değil").font(.caption).foregroundStyle(.tertiary) }
                        else if isPreferred && p.enabled { Text("bir sonraki takma/çıkarmada seçilecek").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button { m.moveMicPriority(i, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0).help("Yukarı taşı")
                        Button { m.moveMicPriority(i, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(i == p.list.count - 1).help("Aşağı taşı")
                        Button { m.removeMicPriority(at: i) } label: { Image(systemName: "minus.circle.fill") }.foregroundStyle(.secondary).help("Listeden çıkar")
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                let addable = m.inputs.filter { d in !p.list.contains { $0.uid == d.uid } }
                HStack {
                    Menu {
                        if addable.isEmpty { Text("Eklenecek başka bağlı mikrofon yok") }
                        ForEach(addable) { d in Button { m.addMicPriority(d) } label: { Label(d.name, systemImage: d.symbol) } }
                    } label: { Label("Mikrofon ekle", systemImage: "plus.circle.fill") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Spacer()
                    if let last = m.lastMicSwitch {
                        Text("Son otomatik geçiş: \(last.name), \(last.at.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !p.list.isEmpty {
                    Text(p.enabled
                         ? "Listedekilerin hiçbiri bağlı değilse sistem mikrofonuna dokunulmaz. Elle başka bir mikrofon seçerseniz, bir sonraki takma/çıkarmaya kadar o kalır. Yalnızca Watchtower açıkken çalışır."
                         : "Kapalı: sistem mikrofonu kendiliğinden değiştirilmiyor.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var appsCard: some View {
        let m = app.mixer
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader(title: "Uygulamalar", symbol: "app.badge.fill", tint: .orange) {
                    if !m.settings.isEmpty {
                        Button("Hepsini Sıfırla") { m.resetAll() }.controlSize(.small)
                    }
                }
                if m.apps.isEmpty {
                    EmptyStateView(symbol: "speaker.zzz", title: "Ses çalan uygulama yok",
                                   message: "Bir uygulama ses çalmaya başladığında burada belirir; son 30 dakikada ses çalanlar ve ayar yaptıklarınız listede kalır.")
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                } else {
                    ForEach(m.apps) { a in
                        SoundAppRow(appItem: a)
                        if a.id != m.apps.last?.id { Divider().opacity(0.5) }
                    }
                }
            }
        }
    }

    private var infoCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: "Nasıl çalışır?", symbol: "info.circle.fill", tint: .gray)
                Text("Sesini değiştirdiğiniz uygulamanın sesi macOS'tan alınır ve Watchtower tarafından seçtiğiniz seviyede, seçtiğiniz çıkışta yeniden çalınır. %100 ve sistem çıkışında bırakılan uygulamalara hiç dokunulmaz. %100'ün üstünde yumuşak bir sınırlayıcı sesin cızırdamasını önler.")
                Text("Ayarlar uygulama bazında hatırlanır: uygulamayı kapatıp açsanız da aynı seviyede çalar. Watchtower kapanırsa tüm sesler otomatik olarak normale döner.")
                Text("Uygulama başına mikrofon seçimi şu an mümkün değil: macOS bir uygulamanın hangi mikrofonu kullanacağını dışarıdan değiştirmeye izin vermiyor. Bunun için Watchtower'ın sanal bir ses sürücüsü kurması gerekir.")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }
}

struct SoundAppRow: View {
    private var app: AppModel { AppModel.shared }
    var appItem: MixerApp

    var body: some View {
        let m = app.mixer
        let s = m.setting(appItem.key)
        HStack(spacing: 14) {
            Button { m.toggleMute(appItem.key) } label: {
                ZStack(alignment: .bottomTrailing) {
                    AppIconView(path: appItem.path, size: 34).opacity(s.muted ? 0.45 : 1)
                    if s.muted {
                        Image(systemName: "speaker.slash.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .padding(3).background(Circle().fill(Color.red)).offset(x: 4, y: 4)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(s.muted ? "Sesi aç" : "Sessize al")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(appItem.name).font(.body.weight(.semibold)).lineLimit(1)
                    if appItem.playing && !s.muted {
                        Image(systemName: "waveform").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor)
                            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: true)
                    }
                }
                Text(status(s)).font(.caption).foregroundStyle(m.routeErrors[appItem.key] != nil ? Color.orange : Color.secondary).lineLimit(1)
            }
            .frame(width: 190, alignment: .leading)

            CCSlider(value: s.muted ? 0 : s.volume, boost: true, dimmed: s.muted, level: m.levels[appItem.key], height: 8) { m.setVolume(appItem.key, $0) }

            Text(s.muted ? "Sessiz" : percentText(s.volume))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(s.muted ? Color.red : (s.volume > 1.001 ? Color.orange : Color.primary))
                .frame(width: 56, alignment: .trailing)

            Menu {
                Button { m.setOutput(appItem.key, nil) } label: {
                    Label("Sistemle aynı (\(m.outputName(nil)))", systemImage: s.outputUID == nil ? "checkmark" : "arrow.triangle.branch")
                }
                Divider()
                ForEach(m.outputs) { d in
                    Button { m.setOutput(appItem.key, d.uid) } label: {
                        Label(d.name, systemImage: s.outputUID == d.uid ? "checkmark" : d.symbol)
                    }
                }
            } label: {
                Label(s.outputUID == nil ? "Sistem çıkışı" : m.outputName(s.outputUID), systemImage: "airplayaudio")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 170, alignment: .leading)

            Menu {
                ForEach([0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 3.0] as [Float], id: \.self) { v in
                    Button(percentText(v)) { m.setVolume(appItem.key, v) }
                }
                Divider()
                Button("Varsayılana Dön") { m.reset(appItem.key) }.disabled(s.isDefault)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }

    private func status(_ s: MixerAppSetting) -> String {
        let m = app.mixer
        if let e = m.routeErrors[appItem.key] { return e }
        var parts: [String] = []
        parts.append(appItem.playing ? "Ses çalıyor" : "Sessiz bekliyor")
        if s.outputUID != nil { parts.append("→ \(m.outputName(s.outputUID))") }
        if s.volume > 1.001 && !s.muted { parts.append("yükseltilmiş") }
        return parts.joined(separator: " · ")
    }
}
