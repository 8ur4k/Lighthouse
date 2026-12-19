import Foundation

/// The Analysis Lab's part of a report: how the lab Mac was run and what it did on its network.
struct InstallLabInfo: Codable, Hashable, Sendable {
    var runID: String
    var internet: String                 // "mediated" | "fake"
    var https: String                    // "read" | "untouched"
    var watch: String                    // "invisible" | "detailed"
    var macOS: String
    var account: String
    var file: String                     // name of the file tried
    var filePath: String?                // where it is on this Mac
    var hosts: [LabHost] = []
    var http: [LabHTTP] = []
    var dnsNames: [String] = []
    var refused: [LabRefusal] = []
    var certificateRefusedBy: [String] = []
    var timeJumps: [Double] = []
    var userFiles: [LabUserFolder] = []
    var guestEvents: [LabGuestEvent] = []
    var noiseDropped = 0
    /// Changes that look like macOS's own background work (Apple service names, com.apple folders): shown apart, never hidden.
    var systemItems: [LabSystemItem]?
    /// Detailed mode: programs that ran in the lab Mac (paths, home shown as this Mac's), and how they were recorded.
    var executed: [String] = []
    var agentMode: String?               // "es" (Endpoint Security) | "fs" (fs_usage)
    var notes: [String] = []

    var bytesOut: Int64 { hosts.reduce(0) { $0 + $1.up } }
    var bytesIn: Int64 { hosts.reduce(0) { $0 + $1.down } }
}

struct LabHost: Codable, Hashable, Sendable, Identifiable {
    var id: String { name + ":" + ports.map(String.init).joined(separator: ",") }
    var name: String                     // the name it asked for, else the address
    var addresses: [String]
    var ports: [Int]
    var connections: Int
    var up: Int64
    var down: Int64
    var tls: String?                     // "intercepted" | "passthrough" | "refusedByProgram"
    var first: Date
}

struct LabHTTP: Codable, Hashable, Sendable {
    var t: Date
    var method: String
    var host: String
    var path: String
    var status: Int?
    var tls: Bool
    var requestBytes: Int?
    var responseBytes: Int?
    var userAgent: String?
    var bodyPreview: String?
}

struct LabRefusal: Codable, Hashable, Sendable {
    var t: Date
    var target: String
    var reason: String                   // refusedLocal | refusedMail | refusedRate | quicDropped
}

/// A folder of the made-up person's own files (Documents, Pictures…) that the program touched.
struct LabSystemItem: Codable, Hashable, Sendable, Identifiable {
    var id: String { path }
    var path: String
    var status: InstallItemStatus
    var reason: String                   // "appleService" | "appleFolder" | "systemDatabase"
}

struct LabUserFolder: Codable, Hashable, Sendable {
    var path: String
    var created: Int
    var modified: Int
    var deleted: Int
}

/// A line of the lab Mac's own log worth showing (a program started, asked for a permission, added a login item…).
struct LabGuestEvent: Codable, Hashable, Sendable {
    var t: Date
    var process: String
    var kind: String
    var text: String
}
