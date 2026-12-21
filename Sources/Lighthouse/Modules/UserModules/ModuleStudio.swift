import Foundation
import AppKit
import SwiftUI

/// Studio: an AI agent (Claude Code, Claude Desktop… over MCP) works on ONE development module the user chose, until
/// the user stops it. Starting it is the approval (a card when the agent asks, or the user's own click); after that the
/// agent may read and write that module's files, see its screen and use its controls without a card per step. It never
/// reaches any other folder: paths are relative to the module folder, links and `..` are refused.
struct ModuleStudio: Equatable {
    var moduleID: String
    var agent: String?
    var started = Date()
    var writes = 0
}

extension UserModuleStore {
    /// The module the Studio works on, if the Studio is on.
    var studioModule: UserModule? { studio.flatMap { module($0.moduleID) } }

    func startStudio(_ m: UserModule, agent: String?) {
        studio = ModuleStudio(moduleID: m.id, agent: agent)
        m.logs.append(ModuleLogLine(level: "info", text: String(localized: "Studio on: \(agent ?? String(localized: "an AI assistant")) may change this module's files.")))
        AppModel.shared.log(.ai, String(localized: "Studio started for \(m.name)"), detail: AIPrivacy.path(m.folder.path), actor: agent)
    }

    func stopStudio() {
        guard let s = studio else { return }
        studio = nil
        if let m = module(s.moduleID) {
            m.logs.append(ModuleLogLine(level: "info", text: String(localized: "Studio off.")))
            AppModel.shared.log(.ai, String(localized: "Studio stopped for \(m.name)"), detail: String(localized: "\(s.writes) file changes"), actor: s.agent)
        }
    }
}

// MARK: - Files inside a module folder

enum ModuleFiles {
    static let maxFileSize = 1_000_000
    static let maxFiles = 200

    /// A path the agent gave, resolved inside the folder; nil when it would leave it or pass through a link.
    static func resolve(_ rel: String, in folder: URL) -> URL? {
        let r = rel.trimmingCharacters(in: .whitespaces)
        guard !r.isEmpty, !r.hasPrefix("/"), !r.hasPrefix("~") else { return nil }
        let parts = r.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        var url = root
        for p in parts {
            url.appendPathComponent(String(p))
            // Every existing step must be a real file or folder, never a link.
            if let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]), v.isSymbolicLink == true { return nil }
        }
        guard url.standardizedFileURL.path.hasPrefix(root.path + "/") else { return nil }
        return url
    }

    static func list(_ folder: URL) -> [(path: String, size: Int)] {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        var out: [(String, Int)] = []
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                     options: [.skipsPackageDescendants]) else { return [] }
        for case let f as URL in e {
            if f.lastPathComponent == ".DS_Store" || f.lastPathComponent == "node_modules" || f.lastPathComponent == ".git" {
                if f.hasDirectoryPath || f.lastPathComponent != ".DS_Store" { e.skipDescendants() }
                continue
            }
            guard (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let rel = String(f.standardizedFileURL.path.dropFirst(root.path.count + 1))
            out.append((rel, (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            if out.count >= maxFiles { break }
        }
        return out.sorted { $0.0 < $1.0 }
    }
}

// MARK: - A picture of the module's screen (for the agent)

@MainActor
enum ModuleSnapshot {
    /// Draws the module's screen (header + what render() returned, not scrolled) into a PNG, off screen.
    static func png(_ m: UserModule, width: CGFloat = 900) async -> Data? {
        let root = SnapshotRoot(module: m).frame(width: width)
        let host = NSHostingView(rootView: root.liveLanguage())
        host.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        let h = min(max(host.fittingSize.height, 200), 4000)
        host.frame = NSRect(x: 0, y: 0, width: width, height: h)
        let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.appearance = NSApp.effectiveAppearance
        win.backgroundColor = .windowBackgroundColor
        win.contentView = host
        win.alphaValue = 0
        win.orderBack(nil)
        defer { win.orderOut(nil); win.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 350_000_000)   // let charts and controls draw
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    private struct SnapshotRoot: View {
        let module: UserModule
        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    UserModuleIcon(module: module, size: 36)
                    Text(module.name).font(.title2.weight(.bold))
                    if let v = module.manifest?.version { Text("v\(v)").font(.callout.monospaced()).foregroundStyle(.secondary) }
                }
                switch module.status {
                case .failed(let msg): ModuleErrorBox(text: msg)
                default:
                    if let n = module.node { ModuleNodeView(node: n, runtime: nil) }
                    else { Text("The module drew nothing.").foregroundStyle(.secondary) }
                }
                if let o = module.overview {
                    Divider()
                    Text("Overview card").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ModuleNodeView(node: o, runtime: nil).frame(width: 300)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

// MARK: - MCP / Assistant tools

@MainActor
enum StudioTools {
    static func all(_ app: AppModel) -> [AgentTool] {
        [
            AgentTool(name: "module_sdk_guide", title: String(localized: "Reading the module guide"),
                      description: "Returns the Lighthouse module SDK: the rules (CLAUDE.md of every module folder) and the complete API with types (lighthouse.d.ts). Read it before writing or changing a Lighthouse module. A module is JavaScript run inside Lighthouse, not a web page or Node.js.",
                      schema: J.schema(), kind: .read) { _, _ in
                ["guide": .string(ModuleTemplate.guide), "lighthouse_d_ts": .string(ModuleTemplate.dts), "module_schema": .string(ModuleTemplate.schema),
                 "example_main_js": .string(ModuleTemplate.mainJS),
                 "worker_sdk_swift": .string(WorkerSDK.source),
                 "native_note": "Only for modules with \"native\": true: write native/main.swift; Lighthouse compiles it together with worker_sdk_swift (never write that file yourself). Building can take a while the first time; module_write_file waits for it."]
            },
            AgentTool(name: "list_user_modules", title: String(localized: "Listing the user's modules"),
                      description: "Lists the user's own script modules (not the official ones): id, name, version, state, permissions, whether it is a development folder, and which one the Studio is open on.",
                      schema: J.schema(), kind: .read) { _, ctx in
                let s = ctx.app.userModules
                return ["studio": s.studio.map { st in ["module_id": .string(st.moduleID), "since": J.date(st.started)] } ?? .null,
                        "modules": J.arr(s.modules) { m in
                            ["id": .string(m.id), "name": .string(m.name), "version": J.s(m.manifest?.version), "development": J.b(m.isDev),
                             "folder": .string(AIPrivacy.path(m.folder.path)), "state": .string(stateText(m)), "errors": J.n(m.errorCount),
                             "permissions": J.arr(m.manifest?.perms.tags ?? []) { .string($0.title) }]
                        }]
            },
            AgentTool(name: "studio_start", title: String(localized: "Asking to work on a module"),
                      description: "Opens the Studio on one module so you can work on it: read/write its files, see its screen, use its controls. Give module_id of a development module, or new_module_name to create a new module from the template (in ~/Lighthouse Modules). The user approves once inside Lighthouse; the Studio stays open until the user stops it. Only one module at a time.",
                      schema: J.schema(["module_id": J.str("Id of an existing development module"), "new_module_name": J.str("Name for a new module (instead of module_id)"),
                                        "plan": J.str("One or two sentences: what you are going to build or change, shown to the user")]), kind: .action) { args, ctx in
                let store = ctx.app.userModules
                if let st = store.studio, st.moduleID == args.str("module_id") ?? "", let m = store.module(st.moduleID) {
                    return ["status": "already_open", "module": moduleInfo(m)]
                }
                var target: UserModule?
                var newName: String?
                if let id = args.str("module_id"), !id.isEmpty {
                    guard let m = store.module(id) else { throw ToolError(message: String(localized: "No module with id \(id). Use list_user_modules.")) }
                    guard m.isDev else { throw ToolError(message: String(localized: "\(m.name) is an installed copy, not a development folder. Ask the user to create a module or link its folder for development.")) }
                    target = m
                } else if let n = args.str("new_module_name")?.trimmingCharacters(in: .whitespaces), !n.isEmpty {
                    newName = String(n.prefix(60))
                } else {
                    throw ToolError(message: "Give module_id or new_module_name.")
                }
                let what = target?.name ?? newName ?? ""
                let detail = (args.str("plan").map { String(localized: "Plan: \($0)\n\n") } ?? "")
                    + (target != nil
                       ? String(localized: "\(ctx.agentName) will be able to read and change the files of this module (\(AIPrivacy.path(target!.folder.path))), see its screen and press its buttons, until you stop the Studio. Nothing outside that folder.")
                       : String(localized: "A new module folder is made in ~/Lighthouse Modules. \(ctx.agentName) will be able to read and change its files, see its screen and press its buttons, until you stop the Studio. Nothing outside that folder."))
                let r = await ctx.approve(target != nil ? String(localized: "Let \(ctx.agentName) work on \(what)?") : String(localized: "Let \(ctx.agentName) create the module \(what)?"),
                                          detail, risk: 1, symbol: "hammer.fill")
                guard r.isApproved else { return denied(r) }
                if target == nil, let newName {
                    let parent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Lighthouse Modules", isDirectory: true)
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    target = try store.create(name: newName, in: parent)
                }
                guard let m = target else { throw ToolError(message: "No module.") }
                store.startStudio(m, agent: ctx.agentName)
                ctx.app.userModuleID = m.id
                ctx.app.section = .custom
                return ["status": "open", "note": J.s(r.note), "module": moduleInfo(m),
                        "next": "Read module_sdk_guide if you have not, then module_read_file main.js / module.json. Every module_write_file reloads the module; check module_status and module_screenshot after changes."]
            },
            AgentTool(name: "studio_stop", title: String(localized: "Closing the Studio"),
                      description: "Closes the Studio when you are done (the user can also close it).",
                      schema: J.schema(), kind: .ui) { _, ctx in
                ctx.app.userModules.stopStudio()
                return ["status": "closed"]
            },
            AgentTool(name: "module_list_files", title: String(localized: "Listing the module's files"),
                      description: "Lists the files of the module the Studio is open on (paths relative to its folder, sizes).",
                      schema: J.schema(), kind: .read) { _, ctx in
                let m = try studioModule(ctx)
                return ["module_id": .string(m.id), "files": J.arr(ModuleFiles.list(m.folder)) { f in ["path": .string(f.path), "bytes": J.n(f.size)] }]
            },
            AgentTool(name: "module_read_file", title: String(localized: "Reading a module file"),
                      description: "Reads a text file of the Studio's module, e.g. main.js or module.json.",
                      schema: J.schema(["path": J.str("Path relative to the module folder, e.g. main.js")], required: ["path"]), kind: .read) { args, ctx in
                let m = try studioModule(ctx)
                guard let url = ModuleFiles.resolve(args.str("path") ?? "", in: m.folder) else { throw ToolError(message: "The path must be relative to the module folder, without .. or links.") }
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { throw ToolError(message: "No such file.") }
                guard ((attrs[.size] as? NSNumber)?.intValue ?? 0) <= ModuleFiles.maxFileSize else { throw ToolError(message: "The file is larger than 1 MB.") }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw ToolError(message: "Not a UTF-8 text file.") }
                return ["path": .string(args.str("path") ?? ""), "content": .string(text)]
            },
            AgentTool(name: "module_write_file", title: String(localized: "Writing a module file"),
                      description: "Creates or replaces a text file of the Studio's module (whole content). Lighthouse reloads the module right after; then check module_status. Changing module.json permissions is allowed: the user sees them as tags.",
                      schema: J.schema(["path": J.str("Path relative to the module folder"), "content": J.str("The whole new file content (UTF-8)")], required: ["path", "content"]), kind: .ui) { args, ctx in
                let m = try studioModule(ctx)
                let rel = args.str("path") ?? ""
                guard let url = ModuleFiles.resolve(rel, in: m.folder) else { throw ToolError(message: "The path must be relative to the module folder, without .. or links.") }
                let content = args.str("content") ?? ""
                guard content.utf8.count <= ModuleFiles.maxFileSize else { throw ToolError(message: "Files are limited to 1 MB.") }
                let existed = FileManager.default.fileExists(atPath: url.path)
                if !existed && ModuleFiles.list(m.folder).count >= ModuleFiles.maxFiles { throw ToolError(message: "The module already has 200 files.") }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: url, atomically: true, encoding: .utf8)
                ctx.app.userModules.studio?.writes += 1
                m.logs.append(ModuleLogLine(level: "info", text: String(localized: "\(ctx.agentName) wrote \(rel)")))
                let status = await reloadAndWait(m, ctx.app)
                return ["status": "written", "path": .string(rel), "module": status]
            },
            AgentTool(name: "module_delete_file", title: String(localized: "Removing a module file"),
                      description: "Moves a file of the Studio's module to the Trash (module.json and the main file cannot be removed).",
                      schema: J.schema(["path": J.str("Path relative to the module folder")], required: ["path"]), kind: .ui) { args, ctx in
                let m = try studioModule(ctx)
                let rel = args.str("path") ?? ""
                guard let url = ModuleFiles.resolve(rel, in: m.folder), FileManager.default.fileExists(atPath: url.path) else { throw ToolError(message: "No such file in the module.") }
                guard rel != ModuleManifest.fileName, rel != m.manifest?.mainFile else { throw ToolError(message: "module.json and the main file stay.") }
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                ctx.app.userModules.studio?.writes += 1
                m.logs.append(ModuleLogLine(level: "info", text: String(localized: "\(ctx.agentName) moved \(rel) to the Trash")))
                return ["status": "trashed", "module": await reloadAndWait(m, ctx.app)]
            },
            AgentTool(name: "module_status", title: String(localized: "Checking the module"),
                      description: "State of the Studio's module: running or the error, the last console lines (console.log, warnings, errors with line numbers), counters (requests, blocked addresses, CPU time) and the screen as a tree of elements with ids (use those ids with module_interact).",
                      schema: J.schema(["log_lines": J.int("How many console lines (default 40)")]), kind: .read) { args, ctx in
                let m = try studioModule(ctx)
                return status(m, logLines: args.int("log_lines") ?? 40)
            },
            AgentTool(name: "module_screenshot", title: String(localized: "Looking at the module's screen"),
                      description: "A PNG picture of the Studio module's screen as Lighthouse draws it (and its Overview card if it has one). Use it to check layout and looks after changes.",
                      schema: J.schema(["width": J.int("Width in points, 600-1400 (default 900)")]), kind: .read) { args, ctx in
                let m = try studioModule(ctx)
                let w = CGFloat(max(600, min(1400, args.int("width") ?? 900)))
                guard let png = await ModuleSnapshot.png(m, width: w) else { throw ToolError(message: "The picture could not be made.") }
                return ["module_id": .string(m.id), "state": .string(stateText(m)), "_image_png": .string(png.base64EncodedString())]
            },
            AgentTool(name: "module_interact", title: String(localized: "Using the module's controls"),
                      description: "Uses a control on the Studio module's screen, like the user would: a button or list row (no value), a toggle (true/false), a slider (number), a picker or text field (string). Element ids come from module_status. Returns the new state.",
                      schema: J.schema(["element_id": J.str("Element id from module_status, e.g. 0.2.1"), "value": ["description": "Value for toggles, sliders, pickers and text fields"],
                                        "row": J.int("For a list: index of the row to click")], required: ["element_id"]), kind: .ui) { args, ctx in
                let m = try studioModule(ctx)
                guard let n = find(args.str("element_id") ?? "", in: m.node) ?? find(args.str("element_id") ?? "", in: m.overview) else { throw ToolError(message: "No element with that id. Read module_status again: ids change when the screen changes.") }
                var action = n.string("action")
                if n.type == "list" {
                    guard let row = args.int("row"), case .array(let items)? = n.props["items"], row >= 0, row < items.count else { throw ToolError(message: "Give row: the index of the list row.") }
                    action = items[row]["action"]?.stringValue
                }
                guard let action else { throw ToolError(message: "\(n.type) has no action.") }
                m.runtime?.invoke(action, args["value"] ?? .null)
                try? await Task.sleep(nanoseconds: 400_000_000)
                return status(m, logLines: 10)
            },
            AgentTool(name: "module_review_code", title: String(localized: "Asking for a module's code to review"),
                      description: "Security review of a user module: after the user approves inside Lighthouse, returns the module's own code (module.json, JavaScript, native Swift; numbered lines) and what to judge. Use module_id from list_user_modules, or \"pending\" for the module the user is about to install. Then call module_submit_review with your verdict.",
                      schema: J.schema(["module_id": J.str("Module id, or \"pending\" for the one in Lighthouse's install review")], required: ["module_id"]), kind: .action) { args, ctx in
                let store = ctx.app.userModules
                let key = args.str("module_id") ?? ""
                let target: ReviewTarget
                if key == UserModuleStore.pendingKey {
                    guard let c = store.pendingReview else { throw ToolError(message: "No module is waiting in Lighthouse's install review.") }
                    target = ReviewTarget(candidate: c)
                } else {
                    guard let m = store.module(key) else { throw ToolError(message: "No module with that id. Use list_user_modules.") }
                    target = ReviewTarget(m)
                }
                let code = ModuleCode.collect(target.folder)
                let r = await ctx.approve(String(localized: "Send the code of \(target.name) to \(ctx.agentName) for a review?"),
                                          String(localized: "\(code.files.count) files (\(Fmt.bytes(Int64(code.bytes)))): \(code.files.map(\.path).joined(separator: ", ")). Only this module's own code is sent; nothing else from your Mac."),
                                          risk: 0, symbol: "sparkle.magnifyingglass")
                guard r.isApproved else { return denied(r) }
                store.reviewsRequested.insert(key)
                return ["module_id": .string(key), "name": .string(target.name), "code_hash": .string(code.hash), "truncated": J.b(code.truncated),
                        "what_to_judge": .string(ModuleCode.reviewBrief),
                        "answer_with": "module_submit_review(module_id, code_hash, risk, summary, findings[{file,line,category,severity,text}]). Write summary and findings in the user's language, for a non-technical reader.",
                        "code": .string(ModuleCode.payload(name: target.name, manifest: target.manifest, files: code.files))]
            },
            AgentTool(name: "module_submit_review", title: String(localized: "Handing in a module review"),
                      description: "Stores your security review of a module whose code you got from module_review_code; Lighthouse shows it on the module's trust card (or in the install review).",
                      schema: J.schema(["module_id": J.str("Same id as in module_review_code"), "code_hash": J.str("code_hash from module_review_code"),
                                        "risk": J.oneOf(["low", "medium", "high"], "Overall risk"), "summary": J.str("2-4 sentences for a non-technical user"),
                                        "findings": ["type": "array", "description": "Concrete findings with file and line",
                                                     "items": ["type": "object", "properties": ["file": J.str("File"), "line": J.int("Line"),
                                                                                              "category": J.oneOf(["send_out", "run_received", "delete", "accumulate", "resources", "other"], "Risk area"),
                                                                                              "severity": J.oneOf(["low", "medium", "high"], "Severity"), "text": J.str("What and why")]]]],
                                       required: ["module_id", "code_hash", "risk", "summary"]), kind: .ui) { args, ctx in
                let store = ctx.app.userModules
                let key = args.str("module_id") ?? ""
                guard store.reviewsRequested.contains(key) else { throw ToolError(message: "Call module_review_code for this module first.") }
                guard let review = ModuleReview.from(args, reviewer: ctx.agentName, hash: args.str("code_hash") ?? "") else { throw ToolError(message: "risk must be low, medium or high.") }
                if key == UserModuleStore.pendingKey {
                    store.pendingReviewResult = review
                } else if let m = store.module(key) {
                    m.review = review
                    if !WT.isDemo { review.save(m.id) }
                }
                ctx.app.log(.ai, String(localized: "A module was reviewed by \(ctx.agentName)"), detail: review.summary, actor: ctx.agentName)
                return ["status": "stored", "shown_on": key == UserModuleStore.pendingKey ? "install review" : "trust card"]
            },
            AgentTool(name: "module_reload", title: String(localized: "Reloading the module"),
                      description: "Restarts the Studio's module (start() runs again; lh.storage is kept).",
                      schema: J.schema(), kind: .ui) { _, ctx in
                let m = try studioModule(ctx)
                return await reloadAndWait(m, ctx.app)
            },
        ]
    }

    // MARK: Helpers

    private static func studioModule(_ ctx: AgentContext) throws -> UserModule {
        guard let m = ctx.app.userModules.studioModule else {
            throw ToolError(message: "The Studio is not open. Call studio_start (the user approves it in Lighthouse), or ask the user to press \"Connect an AI\" in Lighthouse's Modules window.")
        }
        return m
    }

    private static func denied(_ r: ApprovalResult) -> JSONValue {
        ["status": "denied", "message": "The user did not allow it. Do not ask again unless the user wants it.", "note": J.s(r.note)]
    }

    static func stateText(_ m: UserModule) -> String {
        switch m.status {
        case .building: return "building the native part"
        case .starting: return "starting"
        case .running: return "running"
        case .stopped: return "stopped"
        case .failed(let e): return "error: " + e
        }
    }

    private static func moduleInfo(_ m: UserModule) -> JSONValue {
        ["id": .string(m.id), "name": .string(m.name), "folder": .string(AIPrivacy.path(m.folder.path)),
         "files": J.arr(ModuleFiles.list(m.folder)) { .string($0.path) }]
    }

    /// Reloads, waits until the module started (or failed), then reports.
    private static func reloadAndWait(_ m: UserModule, _ app: AppModel) async -> JSONValue {
        let before = m.logs.count
        app.userModules.reload(m)
        var waited = 0.0
        while waited < 300 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 0.1
            if case .running = m.status, m.node != nil { break }
            if case .failed = m.status { break }
            if waited > 3, m.status != .building { break }   // building the native part may take minutes the first time
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        var s = status(m, logLines: 0)
        if case .object(var o) = s {
            o["new_console_lines"] = J.arr(Array(m.logs.suffix(max(0, m.logs.count - before)).suffix(30))) { .string("[\($0.level)] \($0.text)") }
            s = .object(o)
        }
        return s
    }

    private static func status(_ m: UserModule, logLines: Int) -> JSONValue {
        var o: [String: JSONValue] = [
            "module_id": .string(m.id), "name": .string(m.name), "version": J.s(m.manifest?.version), "state": .string(stateText(m)),
            "problem": J.s(m.problem),
            "counters": ["requests": J.n(m.counters.requests), "blocked": J.n(m.counters.blocked), "bytes_out": J.n(m.counters.bytesOut),
                         "bytes_in": J.n(m.counters.bytesIn), "hosts": J.arr(m.counters.hosts.sorted()) { .string($0) },
                         "cpu_ms": J.n(Double(m.counters.cpuNanos) / 1e6)],
            "native": m.manifest?.perms.native == true
                ? ["running": J.b(m.counters.workerPID != nil), "memory": J.bytes(m.counters.workerMemory),
                   "cpu_ms": J.n(Double(m.counters.workerCPUNanos) / 1e6), "prebuilt": J.b(m.prebuilt)] : .null,
            "screen": m.node.map(tree) ?? .null,
            "overview_card": m.overview.map(tree) ?? .null,
        ]
        if logLines > 0 {
            o["console"] = J.arr(Array(m.logs.suffix(min(200, logLines)))) { .string("[\($0.level)] \($0.text)") }
        }
        return .object(o)
    }

    /// The screen without callback ids (they change every render); interactive elements are marked.
    private static func tree(_ n: ModuleNode) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(n.id), "type": .string(n.type)]
        for (k, v) in n.props where k != "action" && k != "type" {
            if k == "items", case .array(let items) = v {
                o[k] = .array(items.map { i in
                    guard case .object(var io) = i else { return i }
                    if io.removeValue(forKey: "action").map({ !$0.isNull }) == true { io["clickable"] = true }
                    return .object(io)
                })
            } else if (k == "values" || k == "history"), case .array(let a) = v, a.count > 12 {
                o[k] = .string("\(a.count) values, last \(a.last?.doubleValue.map { String(format: "%.1f", $0) } ?? "-")")
            } else {
                o[k] = v
            }
        }
        if n.props["action"].map({ !$0.isNull }) == true { o["interactive"] = true }
        if !n.children.isEmpty { o["children"] = .array(n.children.map(tree)) }
        return .object(o)
    }

    private static func find(_ id: String, in n: ModuleNode?) -> ModuleNode? {
        guard let n else { return nil }
        if n.id == id { return n }
        for c in n.children { if let f = find(id, in: c) { return f } }
        return nil
    }
}
