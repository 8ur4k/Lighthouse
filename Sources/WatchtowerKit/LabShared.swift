import Foundation

/// The Analysis Lab, shared by the app and `Watchtower Lab.app`: a throwaway macOS virtual machine for one suspicious
/// file at a time. Folders, the lab's state and one analysis ("run") are plain JSON files in the lab folder.
public enum Lab {
    /// Apple's own server domains (macOS's background traffic; the lab passes pinned ones through).
    public static let appleDomains = ["apple.com", "icloud.com", "apple-cloudkit.com", "mzstatic.com", "cdn-apple.com", "aaplimg.com",
                                      "apple-dns.net", "icloud-content.com", "apple.news", "itunes.com"]
    public static func isAppleHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return appleDomains.contains { h == $0 || h.hasSuffix("." + $0) } || h.hasSuffix(".apple")
    }

    public static let bundleID = "io.watchtower.lab"

    /// ~/Library/Application Support/Watchtower/Lab
    public static var dir: URL { WT.userDataDir.appendingPathComponent("Lab", isDirectory: true) }
    public static var ipsw: URL { dir.appendingPathComponent("restore.ipsw") }
    public static var ipswPart: URL { dir.appendingPathComponent("restore.ipsw.part") }
    /// The clean lab Mac every analysis starts from.
    public static var base: URL { dir.appendingPathComponent("base", isDirectory: true) }
    /// The clean lab Mac plus the recorder of the detailed mode (an APFS clone of `base`: only the difference takes space).
    public static var detailedBase: URL { dir.appendingPathComponent("base-detailed", isDirectory: true) }
    /// Where the recorder inside a detailed lab Mac sends what it sees (the lab's router).
    public static let agentPort: UInt16 = 7001
    public static var runs: URL { dir.appendingPathComponent("runs", isDirectory: true) }
    public static var stateFile: URL { dir.appendingPathComponent("state.json") }
    public static var caDir: URL { dir.appendingPathComponent("ca", isDirectory: true) }
    public static func run(_ id: String) -> URL { runs.appendingPathComponent(id, isDirectory: true) }

    /// The lab Mac's made-up owner (also its account name in the lab).
    public static let defaultFullName = "Emre Yıldız"
    public static let defaultAccount = "emre"
}

/// Where the clean lab Mac stands. Written by the lab process, read by the app.
public struct LabState: Codable, Equatable {
    public enum Phase: String, Codable {
        case none            // nothing set up
        case downloading     // macOS restore image
        case installing      // macOS going onto the lab disk
        case needsSetup      // installed; the one-time setup (account, made-up life) is next
        case settingUp
        case ready
        case failed
    }
    public var phase: Phase = .none
    public var progress: Double = 0          // 0…1 of the current phase
    public var message: String = ""
    public var macOS: String = ""            // e.g. "27.3 (26C62)"
    public var account: String = ""
    public var fullName: String = ""
    public var password: String = ""         // of the made-up lab account (nothing real)
    public var hasRootCertificate = false
    public var updated = Date()
    public init() {}

    public static func load() -> LabState {
        guard let d = try? Data(contentsOf: Lab.stateFile), let s = try? JSONDecoder.lab.decode(LabState.self, from: d) else { return LabState() }
        return s
    }
    public func save() {
        try? FileManager.default.createDirectory(at: Lab.dir, withIntermediateDirectories: true)
        var s = self
        s.updated = Date()
        if let d = try? JSONEncoder.lab.encode(s) { try? d.write(to: Lab.stateFile, options: .atomic) }
    }
}

/// One analysis: which file, how the lab's internet behaves, how it is watched. `run.json` in the run's folder.
public struct LabRunConfig: Codable, Equatable {
    public enum Internet: String, Codable, CaseIterable { case mediated, fake }
    public enum HTTPS: String, Codable, CaseIterable { case read, untouched }
    public enum Watch: String, Codable, CaseIterable { case invisible, detailed }
    public var id: String
    public var file: String                  // path on the Mac (copied into the lab Mac's Downloads)
    public var internet: Internet = .mediated
    public var https: HTTPS = .read
    public var watch: Watch = .invisible
    public var created = Date()
    public init(id: String, file: String) { self.id = id; self.file = file }
}

/// What the lab process reports about a running analysis (`status.json` in the run's folder).
public struct LabRunStatus: Codable, Equatable {
    public enum Phase: String, Codable { case preparing, booting, running, stopping, analysing, finished, failed }
    public var phase: Phase = .preparing
    public var message = ""
    public var started: Date?
    public var ended: Date?
    /// Seconds the lab Mac's clock was moved forward (time jump), with when it happened.
    public var timeJumps: [TimeJump] = []
    public var networkEvents = 0
    public init() {}
    public struct TimeJump: Codable, Equatable { public var at: Date; public var seconds: Double
        public init(at: Date, seconds: Double) { self.at = at; self.seconds = seconds } }

    public static func load(_ id: String) -> LabRunStatus? {
        guard let d = try? Data(contentsOf: Lab.run(id).appendingPathComponent("status.json")) else { return nil }
        return try? JSONDecoder.lab.decode(LabRunStatus.self, from: d)
    }
    public func save(_ id: String) {
        if let d = try? JSONEncoder.lab.encode(self) { try? d.write(to: Lab.run(id).appendingPathComponent("status.json"), options: .atomic) }
    }
}

public extension JSONEncoder {
    static var lab: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }
}
public extension JSONDecoder {
    static var lab: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}
