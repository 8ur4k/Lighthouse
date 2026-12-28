import AppKit
import LighthouseKit

/// Temperatures & Fans: reads the sensors while its screen is open, and tells the helper what the user wants of the fans.
/// Automatic: macOS steers them and nothing at all is written to them. A speed by hand ends with Lighthouse; chosen temperatures are kept (`heat.json`).
@MainActor
@Observable
final class HeatModel {
    struct Settings: Codable, Equatable {
        /// The temperatures below count; else macOS steers the fans by its own measure.
        var own = false
        var targets: [String: Int] = [:]
        var habit: FanHabit? = nil
    }

    private(set) var parts: [HeatPart: HeatSensors.Reading] = [:]
    private(set) var fans: [FanReading] = []
    /// How fast macOS would turn the fans now, as far as it was watched on this Mac.
    private(set) var usual: Double?
    /// macOS was already seen as warm as this.
    private(set) var usualSure = true
    /// The speed chosen by hand, nil: automatic.
    private(set) var hand: Double?
    private(set) var settings = Settings()
    private(set) var error: String?
    /// The sensors have answered at least once.
    private(set) var looked = false

    @ObservationIgnored private var started = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private let reader = Reader()
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var sent = FanWish.automatic
    /// Processor or graphics, the warmer one, followed slowly.
    @ObservationIgnored private var warmth: Double?
    @ObservationIgnored private var lastHeard = Date.distantPast
    /// macOS needs a moment until its own speed is back; nothing is learnt before.
    @ObservationIgnored private var learnFrom = Date.distantPast
    @ObservationIgnored private var habit = FanHabit()

    static var file: URL { WT.userDataDir.appendingPathComponent("heat.json") }
    nonisolated static let model = HeatSensors.text("hw.model")
    /// The map of this Mac; the demo shows a MacBook Pro, or the Mac named after `--demo-mac`.
    static let faces: [HeatFace]? = {
        guard WT.isDemo else { return HeatMaps.faces(model) }
        let args = CommandLine.arguments
        return HeatMaps.faces(args.firstIndex(of: "--demo-mac").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "Mac16,8")
    }()

    /// The sensors are asked away from the interface: some answer slowly.
    private final class Reader: @unchecked Sendable {
        private let queue = DispatchQueue(label: "wt.heat", qos: .utility)
        private lazy var sensors = HeatSensors()
        func read(_ done: @escaping @Sendable ([HeatPart: HeatSensors.Reading], [FanReading]) -> Void) {
            queue.async { [self] in done(sensors.read(), FanReading.all()) }
        }
    }

    // MARK: Life

    func start() {
        guard !started else { return }
        started = true
        settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: Self.file))) ?? Settings()
        habit = settings.habit ?? FanHabit()
        look()   // finds out whether there are fans
        push()
    }

    /// The fans go back to macOS.
    func stop() {
        guard started else { return }
        started = false
        hand = nil
        push()
        pace()
    }

    func viewAppeared() {
        visible = true
        guard !WT.isDemo else { return }
        look()
        pace()
    }

    func viewDisappeared() {
        visible = false
        guard !WT.isDemo else { return }
        pace()
    }

    /// Every second while somebody looks; otherwise now and then, to watch how macOS steers the fans.
    private func pace() {
        timer?.invalidate(); timer = nil
        guard started, visible || !fans.isEmpty else { return }
        let every = visible ? 1.0 : 10
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = every / 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func look() {
        guard !reading else { return }
        reading = true
        reader.read { parts, fans in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppModel.shared.heat.heard(parts, fans) }
            }
        }
        if sent != .automatic { check() }
    }

    private func heard(_ parts: [HeatPart: HeatSensors.Reading], _ fans: [FanReading]) {
        reading = false
        looked = true
        watch(parts, fans)
        let first = self.fans.isEmpty && !fans.isEmpty
        defer { if first { pace() } }
        // whole degrees and revolutions in tens: what cannot be seen draws nothing anew
        let parts = parts.mapValues { HeatSensors.Reading(sensors: $0.sensors.mapValues { $0.rounded() }) }
        let fans = fans.map { FanReading(id: $0.id, now: ($0.now / 10).rounded() * 10, slowest: $0.slowest, fastest: $0.fastest, byHand: $0.byHand, asked: ($0.asked / 10).rounded() * 10) }
        if self.parts != parts { self.parts = parts }
        if self.fans != fans { self.fans = fans }
    }

    private func watch(_ parts: [HeatPart: HeatSensors.Reading], _ fans: [FanReading]) {
        guard !fans.isEmpty, let hot = [parts[.processor]?.now, parts[.graphics]?.now].compactMap({ $0 }).max() else { return }
        let now = Date(), since = now.timeIntervalSince(lastHeard)
        lastHeard = now
        let warm = warmth.map { $0 + (hot - $0) * min(1, since / FanLaw.warming) } ?? hot
        warmth = warm
        if sent == .automatic, wish == .automatic, now > learnFrom, !fans.contains(where: \.byHand) {
            habit.learn(warm, fans.map(\.askedLevel).reduce(0, +) / Double(fans.count))
            // the file only when it would make a difference one can see
            let kept = settings.habit?.seen ?? [:]
            if habit.seen.contains(where: { abs((kept[$0.key] ?? -1) - $0.value) >= 0.02 }) { settings.habit = habit; save() }
        }
        let known = habit.level(warm), new = known.map { ($0.level * 100).rounded() / 100 }
        if usual != new { usual = new }
        if usualSure != (known?.sure ?? true) { usualSure = known?.sure ?? true }
    }

    // MARK: Wishes

    private var helper: HelperClient { AppModel.shared.helper }
    /// The helper is there and knows the fans.
    var canSteer: Bool { WT.isDemo || helper.isConnected && (helper.helperBuild ?? 1) >= 7 }

    func target(_ part: HeatPart) -> Int { settings.targets[part.rawValue].map { min(part.most, max(HeatPart.coldest, $0)) } ?? part.most }

    /// The temperatures that count now.
    private var counting: [HeatPart: Int] {
        settings.own ? Dictionary(uniqueKeysWithValues: HeatPart.allCases.map { ($0, target($0)) }) : [:]
    }

    /// macOS steers, nothing is written.
    var automatic: Bool { hand == nil && !settings.own }

    /// The speed the fans have now, as a part of their way.
    var level: Double { fans.isEmpty ? 0 : fans.map(\.level).reduce(0, +) / Double(fans.count) }

    /// The real speed as a part of the fastest one. The slowest speed a Mac allows is not 0: that is a fan standing still.
    var turning: Double { fans.isEmpty ? 0 : fans.map { min(1, $0.now / $0.fastest) }.reduce(0, +) / Double(fans.count) }
    /// The slowest speed on the same scale.
    var slowest: Double { fans.isEmpty ? 0 : fans.map { $0.slowest / $0.fastest }.reduce(0, +) / Double(fans.count) }
    /// From the way between slowest and fastest to that scale and back.
    func shown(_ level: Double) -> Double { slowest + level * (1 - slowest) }
    func level(shown: Double) -> Double { (shown - slowest) / max(0.01, 1 - slowest) }

    func setHand(_ level: Double?) {
        let level = level.map { (min(1, max(0, $0)) * 100).rounded() / 100 }
        guard level != hand else { return }
        hand = level
        if level != nil { setOwn(false) }
        push()
    }

    func setAutomatic() {
        setHand(nil)
        setOwn(false)
    }

    func setOwn(_ on: Bool) {
        if on { hand = nil }
        change { $0.own = on }
    }
    func setTarget(_ part: HeatPart, _ degrees: Int) { change { $0.targets[part.rawValue] = degrees } }

    private func change(_ edit: (inout Settings) -> Void) {
        var s = settings
        edit(&s)
        guard s != settings else { return }
        settings = s
        save()
        push()
    }

    private func save() {
        guard !WT.isDemo, let d = try? JSONEncoder().encode(settings) else { return }
        try? d.write(to: Self.file, options: .atomic)
    }

    private var wish: FanWish {
        guard started else { return .automatic }
        if let hand { return .hand(hand) }
        return settings.own ? .targets(counting) : .automatic
    }

    /// Called again whenever the helper connects: a new one knows nothing yet.
    func connected() { sent = .automatic; push() }

    /// Tells the helper the newest wish, one at a time (a handle that is being moved makes many).
    private func push() {
        guard !WT.isDemo, canSteer, !sending, wish != sent else { return }
        let new = wish
        sending = true
        Task {
            do {
                _ = try await helper.request(HelperCmd.fans, new.json, timeout: 30)
                if new == .automatic { learnFrom = Date().addingTimeInterval(30) }
                sent = new
                if error != nil { error = nil }
            } catch {
                // a refusal: nothing is held, so the switches say so
                sent = .automatic
                self.error = error.localizedDescription
                hand = nil
                if settings.own { settings.own = false }
            }
            sending = false
            push()
        }
    }

    /// The helper gives the fans back by itself when something no longer answers.
    private func check() {
        guard canSteer, !sending else { return }
        let asked = sent
        Task {
            guard let state = try? await helper.request(HelperCmd.fans, timeout: 5), !sending, asked == sent,
                  FanWish(json: state) == .automatic else { return }
            sent = .automatic
            hand = nil
            if settings.own { settings.own = false }
            error = String(localized: "macOS steers the fans again: they no longer answered.")
        }
    }

    // MARK: Demo

    func showDemo(parts: [HeatPart: HeatSensors.Reading], fans: [FanReading], usual: Double) {
        self.parts = parts; self.fans = fans; self.usual = usual
        looked = true
    }
}
