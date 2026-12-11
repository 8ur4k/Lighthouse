import Foundation
import Darwin
import WatchtowerKit

// watchtower-mcp: stdio ⇄ Watchtower agent socket bridge for MCP clients (Claude Code, Claude Desktop).
// Every action tool still goes through Watchtower's in-app approval card; this bridge only relays messages.

signal(SIGPIPE, SIG_IGN)

final class Bridge: @unchecked Sendable {
    private let lock = NSLock()
    private var conn: LineConnection?
    private let outQueue = DispatchQueue(label: "wt.mcp.stdout")

    func writeLine(_ data: Data) {
        outQueue.async {
            var d = data
            if d.last != 0x0A { d.append(0x0A) }
            FileHandle.standardOutput.write(d)
        }
    }

    func flush() { outQueue.sync {} }

    /// Returns a live connection, launching Watchtower in the background and waiting up to 20 s if needed.
    func connection() -> LineConnection? {
        lock.lock()
        defer { lock.unlock() }
        if let c = conn, !c.isClosed { return c }
        conn = nil
        var fd = UnixSocket.connect(path: WT.agentSocketPath)
        if fd == nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-b", WT.appBundleID]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            let deadline = Date().addingTimeInterval(20)
            while fd == nil && Date() < deadline {
                usleep(500_000)
                fd = UnixSocket.connect(path: WT.agentSocketPath)
            }
        }
        guard let fd else { return nil }
        let c = LineConnection(fd: fd, queue: DispatchQueue(label: "wt.mcp.socket"))
        c.onLine = { [weak self] data in self?.writeLine(data) }
        c.onClose = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.conn === c { self.conn = nil }
            self.lock.unlock()
        }
        c.start()
        conn = c
        return c
    }
}

let bridge = Bridge()
let unreachable = "Watchtower'a ulaşılamadı. Uygulamayı açın ve Ayarlar › Yapay Zeka ve MCP bölümünden MCP bağlantısını etkinleştirin."

while let line = readLine(strippingNewline: true) {
    let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { continue }
    guard let msg = JSONValue.parse(text) else {
        bridge.writeLine(Data(JSONValue(dictionaryLiteral: ("jsonrpc", "2.0"), ("id", .null),
                                        ("error", ["code": -32700, "message": "Geçersiz JSON"])).compactString().utf8))
        continue
    }
    if let c = bridge.connection() {
        c.send(json: msg)
    } else if let id = msg["id"], !id.isNull {
        bridge.writeLine(Data(JSONValue(dictionaryLiteral: ("jsonrpc", "2.0"), ("id", id),
                                        ("error", ["code": -32000, "message": .string(unreachable)])).compactString().utf8))
    }
}
bridge.flush()
exit(0)
