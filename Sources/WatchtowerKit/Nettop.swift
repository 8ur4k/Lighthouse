import Foundation

/// One network flow (socket) as reported by `nettop`.
public struct NetFlowSample: Sendable, Hashable, Codable {
    public var pid: Int32
    public var procName: String
    public var proto: String          // tcp4 / tcp6 / udp4 / udp6
    public var localAddr: String
    public var localPort: Int
    public var remoteAddr: String     // "*" when unconnected
    public var remotePort: Int
    public var iface: String
    public var state: String
    public var bytesIn: Int64
    public var bytesOut: Int64
    public var rttMs: Double?
    public var retransmits: Int64
    public var trafficClass: String

    public var key: String { "\(pid)|\(proto)|\(localAddr):\(localPort)|\(remoteAddr):\(remotePort)" }
    public var isTCP: Bool { proto.hasPrefix("tcp") }
    public var isUDP: Bool { proto.hasPrefix("udp") }
    public var isIPv6: Bool { proto.hasSuffix("6") }
    public var isListening: Bool { state == "Listen" || (isUDP && remoteAddr == "*" && localPort > 0 && bytesIn == 0 && bytesOut == 0) }
    public var hasRemote: Bool { remoteAddr != "*" && !remoteAddr.isEmpty }
}

/// Per-process cumulative traffic counters from `nettop`.
public struct NetProcSample: Sendable, Hashable, Codable {
    public var pid: Int32
    public var name: String
    public var bytesIn: Int64
    public var bytesOut: Int64
}

public struct NettopSample: Sendable {
    public var time: Date
    public var procs: [NetProcSample]
    public var flows: [NetFlowSample]
}

/// Incremental parser for `nettop -L 0 -x -n` CSV output.
public final class NettopParser {
    private var columns: [String: Int] = [:]
    private var headerCount = 0
    private var procs: [NetProcSample] = []
    private var flows: [NetFlowSample] = []
    private var current: NetProcSample?
    private var sawData = false

    public var onSample: ((NettopSample) -> Void)?

    public init() {}

    public func feed(line rawLine: Substring) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return }
        if line.hasPrefix("time,") {
            flush()
            let header = line.split(separator: ",", omittingEmptySubsequences: false).map { String($0) }
            headerCount = header.count
            columns = [:]
            for (i, h) in header.enumerated() where !h.isEmpty { columns[h] = i }
            return
        }
        guard headerCount > 0 else { return }
        var fields = line.split(separator: ",", omittingEmptySubsequences: false).map { String($0) }
        // Process names may contain commas: merge overflow back into the identifier column.
        if fields.count > headerCount, fields.count > 2 {
            let extra = fields.count - headerCount
            let merged = fields[1...(1 + extra)].joined(separator: ",")
            fields.replaceSubrange(1...(1 + extra), with: [merged])
        }
        guard fields.count >= 2 else { return }
        sawData = true
        let ident = fields[1]
        func col(_ name: String) -> String {
            guard let i = columns[name], i < fields.count else { return "" }
            return fields[i]
        }
        let bin = Int64(col("bytes_in")) ?? 0
        let bout = Int64(col("bytes_out")) ?? 0

        if let space = ident.firstIndex(of: " "), ident.hasPrefix("tcp") || ident.hasPrefix("udp") || ident.hasPrefix("icmp") {
            guard let owner = current else { return }
            let proto = String(ident[..<space])
            let rest = String(ident[ident.index(after: space)...])
            let parts = rest.components(separatedBy: "<->")
            guard parts.count == 2 else { return }
            let v6 = proto.hasSuffix("6")
            let (la, lp) = NettopParser.splitEndpoint(parts[0], v6: v6)
            let (ra, rp) = NettopParser.splitEndpoint(parts[1], v6: v6)
            var rtt: Double? = nil
            let rttStr = col("rtt_avg")
            if !rttStr.isEmpty {
                rtt = Double(rttStr.replacingOccurrences(of: " ms", with: "").trimmingCharacters(in: .whitespaces))
            }
            let flow = NetFlowSample(
                pid: owner.pid, procName: owner.name, proto: proto,
                localAddr: la, localPort: lp, remoteAddr: ra, remotePort: rp,
                iface: col("interface"), state: col("state"),
                bytesIn: bin, bytesOut: bout, rttMs: rtt,
                retransmits: Int64(col("re-tx")) ?? 0,
                trafficClass: col("tc_class"))
            flows.append(flow)
        } else {
            // "name.pid"
            guard let dot = ident.lastIndex(of: ".") else { return }
            let name = String(ident[..<dot])
            let pid = Int32(ident[ident.index(after: dot)...]) ?? -1
            let p = NetProcSample(pid: pid, name: name, bytesIn: bin, bytesOut: bout)
            procs.append(p)
            current = p
        }
    }

    /// Emits the accumulated sample (called at each new header and on demand).
    public func flush() {
        if sawData {
            onSample?(NettopSample(time: Date(), procs: procs, flows: flows))
        }
        procs.removeAll(keepingCapacity: true)
        flows.removeAll(keepingCapacity: true)
        current = nil
        sawData = false
    }

    /// Splits "1.2.3.4:443", "*:*", "fe80::1%en0.5353", "*.*" into (address, port).
    public static func splitEndpoint(_ s: String, v6: Bool) -> (String, Int) {
        let sep: Character = v6 ? "." : ":"
        guard let idx = s.lastIndex(of: sep) else { return (s, 0) }
        let addr = String(s[..<idx])
        let portStr = s[s.index(after: idx)...]
        let port = Int(portStr) ?? 0
        return (addr.isEmpty ? "*" : addr, port)
    }
}

/// Runs `/usr/bin/nettop` continuously and delivers parsed samples (about one per second).
public final class NettopRunner: @unchecked Sendable {
    private var process: Process?
    /// nettop watches stdin for key presses. /dev/null is always "readable" (end of file), which makes it spin at
    /// 100%+ CPU; a pipe that never receives data keeps it idle. Held here so its write end stays open.
    private var stdinPipe: Pipe?
    private let parser = NettopParser()
    private var pending = Data()
    private let queue = DispatchQueue(label: "wt.nettop")
    private var running = false
    private var intervalSeconds: Int

    public var onSample: ((NettopSample) -> Void)?
    public var onError: ((String) -> Void)?

    public init(intervalSeconds: Int = 1) {
        self.intervalSeconds = max(1, intervalSeconds)
        parser.onSample = { [weak self] s in self?.onSample?(s) }
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.launch()
        }
    }

    /// Seconds between nettop's reports; a running nettop is restarted with the new value.
    public func setInterval(_ seconds: Int) {
        queue.async { [weak self] in
            guard let self, self.intervalSeconds != max(1, seconds) else { return }
            self.intervalSeconds = max(1, seconds)
            // The termination handler starts it again (with the new interval) while running.
            self.process?.terminate()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.process?.terminate()
            self.process = nil
            self.stdinPipe = nil
        }
    }

    private func launch() {
        guard running else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        p.arguments = ["-L", "0", "-s", "\(intervalSeconds)", "-x", "-n"]
        let out = Pipe()
        let input = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = input
        stdinPipe = input
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self else { return }
            if d.isEmpty { h.readabilityHandler = nil; return }
            self.queue.async { SelfMeter.measure("network") { self.consume(d) } }
        }
        p.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.asyncAfter(deadline: .now() + 2) {
                guard self.running else { return }
                self.pending.removeAll()
                self.launch()
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            onError?("nettop could not be started: \(error.localizedDescription)")
        }
    }

    private func consume(_ d: Data) {
        pending.append(d)
        guard let lastNL = pending.lastIndex(of: 0x0A) else { return }
        let complete = pending.subdata(in: pending.startIndex..<pending.index(after: lastNL))
        pending.removeSubrange(pending.startIndex...lastNL)
        let text = String(decoding: complete, as: UTF8.self)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            parser.feed(line: line)
        }
    }
}
