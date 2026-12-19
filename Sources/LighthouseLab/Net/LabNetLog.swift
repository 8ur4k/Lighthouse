import Foundation

/// One line of JSON per network event in `network.jsonl` of the run: what the guest looked up, where it connected,
/// what it sent and got (HTTP lines, sizes), what the lab refused. The app turns it into the report's network part.
final class LabNetLog {
    private let handle: FileHandle?
    private let start = Date()
    private let lock = NSLock()
    private(set) var count = 0

    init(url: URL?) {
        if let url {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try? FileHandle(forWritingTo: url)
        } else { handle = nil }
    }

    func write(_ kind: String, _ fields: [String: Any]) {
        var o = fields
        o["kind"] = kind
        o["t"] = (Date().timeIntervalSince1970 * 1000).rounded() / 1000
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        lock.lock(); defer { lock.unlock() }
        count += 1
        handle?.write(d + Data([10]))
        if handle == nil, ProcessInfo.processInfo.environment["LAB_NET_DEBUG"] != nil { print(String(decoding: d, as: UTF8.self)) }
    }

    func close() { lock.lock(); try? handle?.close(); lock.unlock() }
}

/// How the guest's internet behaves in a run.
struct LabNetConfig: Codable {
    enum Mode: String, Codable { case mediated, fake }
    enum TLS: String, Codable { case intercept, passthrough }
    var mode: Mode = .mediated
    var tls: TLS = .intercept
    /// Seconds added to the guest's clock through NTP answers (the "time jump").
    var timeOffset: Double = 0
}
