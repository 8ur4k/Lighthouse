import SwiftUI
import WatchtowerKit

extension Array {
    var nilIfEmpty: [Element]? { isEmpty ? nil : self }
}

// MARK: - Speed limits

enum LimitText {
    /// A rule's limit in words: nil = no limit, 0 = that direction stopped.
    static func kbps(_ v: Int?) -> String {
        guard let v else { return "sınırsız" }
        return v <= 0 ? "durduruldu" : Fmt.rate(Double(v) * 125)
    }
}

enum LimitSteps {
    /// Kbit/s. 0 stops the direction entirely (the helper turns it into a block rule).
    static let steps: [Double] = [0, 8, 16, 32, 64, 128, 256, 512, 1000, 2000, 5000, 10000, 25000, 50000, 100000]
    static let defaultDown: Double = 2000
    static let defaultUp: Double = 1000
}

struct LimitSlider: View {
    var title: String
    @Binding var kbps: Double

    var body: some View {
        let steps = LimitSteps.steps
        let idx = Binding<Double>(get: { Double(steps.firstIndex { $0 >= kbps } ?? steps.count - 1) },
                                  set: { kbps = steps[max(0, min(steps.count - 1, Int($0.rounded())))] })
        HStack {
            Text(title).font(.caption).frame(width: 56, alignment: .leading)
            Slider(value: idx, in: 0...Double(steps.count - 1), step: 1)
            Text(kbps <= 0 ? "0 · durdur" : Fmt.rate(kbps * 125))
                .font(.caption.monospacedDigit()).foregroundStyle(kbps <= 0 ? Color.orange : Color.primary)
                .frame(width: 78, alignment: .trailing)
        }
    }
}

/// Download + upload sliders with a reset to the default values.
struct LimitEditor: View {
    @Binding var down: Double
    @Binding var up: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LimitSlider(title: "İndirme", kbps: $down)
            LimitSlider(title: "Yükleme", kbps: $up)
            HStack(alignment: .top) {
                if down <= 0 || up <= 0 {
                    Label("0 seçilen yönde hiç veri geçmez; bağlantıların çoğu tamamen durur.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Varsayılana sıfırla") {
                    down = LimitSteps.defaultDown
                    up = LimitSteps.defaultUp
                }
                .controlSize(.small)
                .disabled(down == LimitSteps.defaultDown && up == LimitSteps.defaultUp)
                .help("İndirme \(Fmt.rate(LimitSteps.defaultDown * 125)), yükleme \(Fmt.rate(LimitSteps.defaultUp * 125))")
            }
        }
    }
}

// MARK: - Signature filter (Apps tab)

enum SigFilterKind: String, CaseIterable, Identifiable {
    case apple, appStore, notarized, developer, otherCertificate, adhoc, unsigned, invalid, unknown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: return "Apple"
        case .appStore: return "App Store"
        case .notarized: return "Doğrulanmış geliştirici"
        case .developer: return "Geliştirici imzalı"
        case .otherCertificate: return "Özel sertifika"
        case .adhoc: return "Geçici imza"
        case .unsigned: return "İmzasız"
        case .invalid: return "İmza bozuk"
        case .unknown: return "Bilinmiyor (yol yok)"
        }
    }

    static func of(_ info: SigningInfo?) -> SigFilterKind {
        guard let info else { return .unknown }
        switch info.kind {
        case .apple: return .apple
        case .appStore: return .appStore
        case .developerID: return info.notarized == true ? .notarized : .developer
        case .otherCertificate: return .otherCertificate
        case .adhoc: return .adhoc
        case .unsigned: return .unsigned
        case .invalid: return .invalid
        }
    }
}

/// Which signature kinds the Apps list shows. Kept in UserDefaults so it survives tab switches and restarts.
struct SigFilter: Equatable {
    enum Mode: Int { case only = 0, hide = 1 }
    var mode: Mode = .hide
    var kinds: Set<SigFilterKind> = []

    var isActive: Bool { !kinds.isEmpty }

    func allows(_ k: SigFilterKind) -> Bool {
        guard isActive else { return true }
        return mode == .only ? kinds.contains(k) : !kinds.contains(k)
    }

    static func load() -> SigFilter {
        let d = UserDefaults.standard
        let kinds = (d.string(forKey: "netSigFilterKinds") ?? "").split(separator: ",").compactMap { SigFilterKind(rawValue: String($0)) }
        return SigFilter(mode: Mode(rawValue: d.integer(forKey: "netSigFilterMode")) ?? .hide, kinds: Set(kinds))
    }

    func save() {
        UserDefaults.standard.set(kinds.map(\.rawValue).sorted().joined(separator: ","), forKey: "netSigFilterKinds")
        UserDefaults.standard.set(mode.rawValue, forKey: "netSigFilterMode")
    }
}

struct SignatureFilterMenu: View {
    @Binding var filter: SigFilter
    var counts: [SigFilterKind: Int]

    var body: some View {
        Menu {
            Picker("Seçilenleri", selection: Binding(get: { filter.mode }, set: { filter.mode = $0 })) {
                Text("Yalnız seçilenleri göster").tag(SigFilter.Mode.only)
                Text("Seçilenleri gizle").tag(SigFilter.Mode.hide)
            }
            .pickerStyle(.inline)
            Divider()
            ForEach(SigFilterKind.allCases) { k in
                Toggle(isOn: Binding(get: { filter.kinds.contains(k) }, set: { on in
                    if on { filter.kinds.insert(k) } else { filter.kinds.remove(k) }
                })) {
                    Text("\(k.title) (\(String(counts[k] ?? 0)))")
                }
            }
            Divider()
            Button("Filtreyi temizle") { filter.kinds.removeAll() }.disabled(!filter.isActive)
        } label: {
            Label(label, systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Uygulamaları imza türüne göre süz: örneğin Apple uygulamalarını gizle ya da yalnız özel sertifikalıları göster")
    }

    var label: String {
        guard filter.isActive else { return "İmza: tümü" }
        let names = SigFilterKind.allCases.filter { filter.kinds.contains($0) }.map(\.title)
        let list = names.count > 2 ? "\(names.count) tür" : names.joined(separator: ", ")
        return filter.mode == .only ? "Yalnız: \(list)" : "Gizli: \(list)"
    }
}
