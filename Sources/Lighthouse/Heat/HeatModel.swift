import AppKit
import LighthouseKit

/// Temperatures & Fans: reads the sensors while its screen is open, and tells the helper what the user wants of the fans.
/// Without a wish macOS steers them. A speed by hand ends with Lighthouse; chosen temperatures are kept (`heat.json`).
@MainActor
@Observable
final class HeatModel {
    struct Settings: Codable, Equatable {
        /// The temperatures below count; else macOS steers the fans by its own measure.
        var own = false
        var targets: [String: Int] = [:]
    }

    private(set) var parts: [HeatPart: HeatSensors.Reading] = [:]
    private(set) var fans: [FanReading] = []
    /// What the heat asks for, 0 … 1.
    private(set) var needed = 0.0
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
        private var law = FanLaw()
        private var last: Date?
        func read(_ targets: [HeatPart: Int], _ done: @escaping @Sendable ([HeatPart: HeatSensors.Reading], [FanReading], Double) -> Void) {
            queue.async { [self] in
                let now = Date(), since = last.map { now.timeIntervalSince($0) } ?? 0
                if since > 10 { law = FanLaw() }   // the screen was closed
                last = now
                let parts = sensors.read()
                let needed = law.demand(parts.mapValues(\.now), pressed: FanLaw.pressed(), targets: targets, since: since)
                done(parts, FanReading.all(), needed)
            }
        }
    }

    // MARK: Life

    func start() {
        guard !started else { return }
        started = true
        settings = (try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: Self.file))) ?? Settings()
        look()   // whether there are fans decides what the module needs
        push()
    }

    /// The fans go back to macOS.
    func stop() {
        guard started else { return }
        started = false
        hand = nil
        push()
        timer?.invalidate(); timer = nil
    }

    func viewAppeared() {
        visible = true
        guard !WT.isDemo else { return }
        look()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer?.invalidate()
        timer = t
    }

    func viewDisappeared() {
        visible = false
        timer?.invalidate(); timer = nil
    }

    private func look() {
        guard !reading else { return }
        reading = true
        reader.read(counting) { parts, fans, needed in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppModel.shared.heat.heard(parts, fans, needed) }
            }
        }
        if visible, sent != .automatic { check() }
    }

    private func heard(_ parts: [HeatPart: HeatSensors.Reading], _ fans: [FanReading], _ needed: Double) {
        reading = false
        looked = true
        // whole degrees and revolutions in tens: what cannot be seen draws nothing anew
        let parts = parts.mapValues { HeatSensors.Reading(sensors: $0.sensors.mapValues { $0.rounded() }) }
        let fans = fans.map { FanReading(id: $0.id, now: ($0.now / 10).rounded() * 10, slowest: $0.slowest, fastest: $0.fastest, byHand: $0.byHand) }
        let needed = (needed * 100).rounded() / 100
        if self.parts != parts { self.parts = parts }
        if self.fans != fans { self.fans = fans }
        if self.needed != needed { self.needed = needed }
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

    /// The speed the fans have now, as a part of their way.
    var level: Double { fans.isEmpty ? 0 : fans.map(\.level).reduce(0, +) / Double(fans.count) }

    func setHand(_ level: Double?) {
        let level = level.map { (min(1, max(0, $0)) * 100).rounded() / 100 }
        guard level != hand else { return }
        hand = level
        push()
    }

    func setOwn(_ on: Bool) { change { $0.own = on } }
    func setTarget(_ part: HeatPart, _ degrees: Int) { change { $0.targets[part.rawValue] = degrees } }

    private func change(_ edit: (inout Settings) -> Void) {
        var s = settings
        edit(&s)
        guard s != settings else { return }
        settings = s
        if !WT.isDemo, let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.file, options: .atomic) }
        push()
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

    func showDemo(parts: [HeatPart: HeatSensors.Reading], fans: [FanReading], needed: Double) {
        self.parts = parts; self.fans = fans; self.needed = needed
        looked = true
    }
}
