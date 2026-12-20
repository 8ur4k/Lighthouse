import Foundation
import AppKit

/// MCP (Model Context Protocol) server. The `lighthouse-mcp` bridge binary forwards an MCP client's stdio here,
/// over a private unix socket that only this user (and only our signed bridge) may connect to.
@MainActor
final class AgentServer {
    private let app: AppModel
    private var server: UnixSocketServer?
    private var connections: [ObjectIdentifier: (LineConnection, AgentSession)] = [:]
    private let ownLeaf = CodeSign.ownLeafCertificateHash()
    static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    init(app: AppModel) { self.app = app }

    func start() -> Bool {
        let path = WT.agentSocketPath
        try? FileManager.default.createDirectory(at: WT.userDataDir, withIntermediateDirectories: true)
        let s = UnixSocketServer(path: path, mode: 0o600)
        s.onAccept = { [weak self] conn in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.accept(conn) } }
        }
        guard s.start() else { return false }
        server = s
        return true
    }

    func stop() {
        server?.stop()
        server = nil
        for (_, (c, s)) in connections { c.close(); app.agent.closeSession(s) }
        connections.removeAll()
    }

    var clientCount: Int { connections.count }

    private func accept(_ conn: LineConnection) {
        guard conn.peerUID == getuid() else { conn.close(); return }
        // Only Lighthouse's own MCP bridge may connect; a client whose identity cannot be read is refused too.
        if let leaf = ownLeaf {
            guard let token = conn.peerAuditToken, CodeSign.validate(auditToken: token, leafHash: leaf, identifier: "io.lighthouse.mcp") else {
                app.log(.ai, String(localized: "An unknown program tried an AI connection; it was refused"), detail: ProcKit.path(of: conn.peerPID), severity: 2)
                conn.close()
                return
            }
        }
        let session = app.agent.openSession(name: String(localized: "MCP client"), kind: .mcp)
        let key = ObjectIdentifier(conn)
        connections[key] = (conn, session)
        conn.onLine = { [weak self] data in
            DispatchQueue.main.async { MainActor.assumeIsolated { SelfMeter.measure("ai") { self?.handle(data, conn: conn, session: session) } } }
        }
        conn.onClose = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.connections.removeValue(forKey: key)
                    self?.app.agent.closeSession(session)
                }
            }
        }
        conn.start()
    }

    private func reply(_ conn: LineConnection, id: JSONValue, result: JSONValue) {
        conn.send(json: ["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func fail(_ conn: LineConnection, id: JSONValue, code: Int, _ message: String) {
        conn.send(json: ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]])
    }

    private func handle(_ data: Data, conn: LineConnection, session: AgentSession) {
        guard let msg = JSONValue.parse(data) else {
            fail(conn, id: .null, code: -32700, "Parse error")
            return
        }
        if case .array(let batch) = msg {
            for m in batch { dispatch(m, conn: conn, session: session) }
        } else {
            dispatch(msg, conn: conn, session: session)
        }
    }

    private func dispatch(_ msg: JSONValue, conn: LineConnection, session: AgentSession) {
        let method = msg["method"]?.stringValue
        let id = msg["id"] ?? .null
        let isRequest = msg["id"] != nil && !(msg["id"]?.isNull ?? true)
        guard let method else { return }   // responses from the client (we send no requests) are ignored
        let params = msg["params"] ?? [:]
        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? AgentServer.protocolVersions[0]
            let version = AgentServer.protocolVersions.contains(requested) ? requested : AgentServer.protocolVersions[0]
            if let n = params["clientInfo"]?["name"]?.stringValue { session.name = AgentServer.prettyClientName(n) }
            app.log(.ai, String(localized: "\(session.name) connected to Lighthouse (MCP)"), severity: 1, actor: session.name)
            reply(conn, id: id, result: [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false], "logging": [:]],
                "serverInfo": ["name": "lighthouse", "title": "Lighthouse", "version": .string(UpdateManager.currentVersion)],
                "instructions": .string(AgentServer.instructions),
            ])
        case "notifications/initialized", "notifications/cancelled", "notifications/roots/list_changed":
            break
        case "ping":
            reply(conn, id: id, result: [:])
        case "logging/setLevel":
            reply(conn, id: id, result: [:])
        case "tools/list":
            let tools = AgentTools.all(app).map { t -> JSONValue in
                ["name": .string(t.name), "title": .string(t.title), "description": .string(t.description + (t.kind == .action ? " The user must approve this inside Lighthouse; if denied, respect it." : "")),
                 "inputSchema": t.schema,
                 "annotations": ["readOnlyHint": .bool(t.kind == .read), "destructiveHint": .bool(t.kind == .action), "openWorldHint": false]]
            }
            reply(conn, id: id, result: ["tools": .array(tools)])
        case "resources/list":
            reply(conn, id: id, result: ["resources": []])
        case "resources/templates/list":
            reply(conn, id: id, result: ["resourceTemplates": []])
        case "prompts/list":
            reply(conn, id: id, result: ["prompts": []])
        case "tools/call":
            let name = params["name"]?.stringValue ?? ""
            let args = params["arguments"] ?? [:]
            guard let tool = AgentTools.all(app).first(where: { $0.name == name }) else {
                fail(conn, id: id, code: -32602, "Unknown tool: \(name)")
                return
            }
            let step = session.begin(tool.title, tool: name, detail: AgentServer.argSummary(args))
            let ctx = AgentContext(agentName: session.name, session: session, app: app)
            Task { @MainActor in
                do {
                    var result = try await tool.handler(args, ctx)
                    let denied = result["status"]?.stringValue == "denied"
                    session.finish(step, status: denied ? .denied : .done)
                    // A picture (module_screenshot) goes as an image item, not inside the JSON text.

                    var content: [JSONValue] = []
                    if case .object(var o) = result, let png = o.removeValue(forKey: "_image_png")?.stringValue {
                        result = .object(o)
                        content.append(["type": "image", "data": .string(png), "mimeType": "image/png"])
                    }
                    content.insert(["type": "text", "text": .string(result.prettyString())], at: 0)
                    self.reply(conn, id: id, result: ["content": .array(content), "structuredContent": AgentServer.wrapStructured(result), "isError": false])
                } catch {
                    session.finish(step, status: .failed, detail: error.localizedDescription)
                    self.reply(conn, id: id, result: ["content": [["type": "text", "text": .string(String(localized: "Error: \(error.localizedDescription)"))]], "isError": true])
                }
            }
        default:
            if isRequest { fail(conn, id: id, code: -32601, "Method not found: \(method)") }
        }
    }

    static func wrapStructured(_ v: JSONValue) -> JSONValue {
        if case .object = v { return v }
        return ["result": v]
    }

    static func argSummary(_ args: JSONValue) -> String? {
        guard case .object(let o) = args, !o.isEmpty else { return nil }
        return o.sorted { $0.key < $1.key }.map { k, v in "\(k): \(v.stringValue ?? v.compactString())" }.joined(separator: " · ").prefix(160).description
    }

    static func prettyClientName(_ raw: String) -> String {
        let l = raw.lowercased()
        if l.contains("claude-code") || l.contains("claude code") { return "Claude Code" }
        if l.contains("claude") { return "Claude" }
        if l.contains("cursor") { return "Cursor" }
        if l.contains("codex") { return "Codex" }
        if l.contains("vscode") || l.contains("visual studio") { return "VS Code" }
        return raw
    }

    static let instructions = String(localized: """
    Lighthouse is the user's macOS control tower. Use its tools to observe network, performance, storage, devices and security.
    The user is not technical: explain findings simply, in the language the user writes in.
    Rules: never assume; read data first (get_system_overview is a good start). Every action tool (quit, block, limit, trash, disable…) shows an approval card inside the Lighthouse app and waits for the user — if the user declines, accept it and do not retry the same action.
    Use ask_user to ask clarifying questions inside the app, show_in_app to show the user what you mean, and report_progress for short status notes.
    You only ever receive metadata (names, sizes, dates), never file contents.
    Lighthouse modules: the user can extend Lighthouse with their own modules (JavaScript run inside Lighthouse, drawn with native controls; not web pages). To build or change one, read module_sdk_guide, then call studio_start (the user approves once); while the Studio is open you may read and write that one module's files (module_read_file, module_write_file), check it (module_status, module_screenshot) and use its controls (module_interact). Each write reloads the module at once.
    """)
}
