import Foundation
import LighthouseKit

/// `Lighthouse --module-selftest`: the script module engine without the window. Writes the template to a temporary
/// folder, runs it, and checks rendering, controls, storage, permission errors, the time limit and blocked hosts.
@MainActor
enum ModuleSelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "ok   " : "FAIL ", what)
            if !ok { failures += 1 }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lh-module-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        ModuleHostData.shared.set(system: #"{"cpu":12.5,"memoryUsed":8000000000,"memoryTotal":16000000000,"battery":null}"#,
                                  processes: #"[{"name":"Safari","bundleId":"com.apple.Safari","cpu":4,"memory":500000000,"energy":30,"processes":3}]"#)

        // 1. The template as written for a new module.
        let tpl = root.appendingPathComponent("Template")
        do { try ModuleTemplate.write(to: tpl, id: "local.test.template", name: "Template Test") } catch { check(false, "template written: \(error)"); return false }
        let man: ModuleManifest
        switch ModuleManifest.load(folder: tpl) {
        case .success(let m): man = m; check(true, "template module.json valid")
        case .failure(let p): check(false, "template module.json: \(p.message)"); return false
        }
        let r = Harness(manifest: man, folder: tpl, data: root.appendingPathComponent("data"))
        r.wait { r.status == .running && r.node != nil }
        check(r.status == .running, "template runs (\(r.status))")
        check(r.node?.type == "vstack", "template renders a vstack")
        check(r.overview?.type == "stat", "template has an overview card")
        check(r.find("toggle") != nil, "template shows its toggle")
        check(r.errors.isEmpty, "template logs no error \(r.errors)")
        if let t = r.find("toggle"), let a = t.string("action") {
            r.rt.invoke(a, .bool(false))
            r.wait { r.find("toggle")?.bool("value") == false }
            check(r.find("toggle")?.bool("value") == false, "toggle callback changes state and redraws")
        }
        r.rt.stop()
        r.wait { r.status == .stopped }
        let stored = (try? String(contentsOf: root.appendingPathComponent("data/storage.json"), encoding: .utf8)) ?? ""
        check(stored.contains("\"warn\"") && stored.contains("\"opened\""), "storage saved on stop")

        // 2. Rules: undeclared permission, endless loop, undeclared host, https only.
        func module(_ name: String, perms: String, code: String) -> Harness? {
            let f = root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            try? #"{"id":"local.test.\#(name)","name":"\#(name)","version":"1.0","category":"tools","lighthouse":1,"permissions":\#(perms)}"#
                .write(to: f.appendingPathComponent("module.json"), atomically: true, encoding: .utf8)
            try? code.write(to: f.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            guard case .success(let m) = ModuleManifest.load(folder: f) else { check(false, "\(name) manifest"); return nil }
            return Harness(manifest: m, folder: f, data: root.appendingPathComponent("data-\(name)"))
        }

        if let h = module("noperm", perms: "{}", code: """
            lh.define({ render() { try { lh.system(); return lh.ui.text('no error'); } catch (e) { return lh.ui.text(e.message); } } });
            """) {
            h.wait { h.node != nil }
            check(h.node?.string("text")?.contains("\"system\": true") == true, "undeclared permission throws a helpful error: \(h.node?.string("text") ?? "-")")
            h.rt.stop()
        }

        if let h = module("loop", perms: "{}", code: """
            lh.define({ render() { return lh.ui.button('spin', () => { while (true) {} }); } });
            """) {
            h.wait { h.node != nil }
            if let a = h.find("button")?.string("action") {
                let t0 = Date()
                h.rt.invoke(a)
                h.wait(8) { if case .failed = h.status { return true }; return false }
                if case .failed(let m) = h.status { check(Date().timeIntervalSince(t0) < 6, "endless loop stopped after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(m)") }
                else { check(false, "endless loop stopped (status \(h.status))") }
            }
        }

        if let h = module("net", perms: #"{"network":["example.com"]}"#, code: """
            lh.define({
              start() {
                lh.state.r = [];
                const note = (k) => (v) => lh.setState({ r: [...lh.state.r, k + ':' + v] });
                lh.fetch('https://evil.test/x').then(() => note('evil')('ok'), e => note('evil')(e.message));
                lh.fetch('http://example.com/').then(() => note('http')('ok'), e => note('http')(e.message));
              },
              render() { return lh.ui.text(lh.state.r.join(' | ')); }
            });
            """) {
            h.wait { (h.node?.string("text") ?? "").components(separatedBy: " | ").count >= 2 }
            let t = h.node?.string("text") ?? ""
            check(t.contains("evil:lh.fetch: evil.test is not in permissions.network"), "undeclared host blocked")
            check(t.contains("http:lh.fetch: only https://"), "plain http refused")
            check(h.counters.blocked == 1, "blocked request counted")
            h.rt.stop()
        }

        if let h = module("bad", perms: "{}", code: "lh.define({ render() { return lh.ui.text(undefinedThing); } });") {
            h.wait { h.node != nil }
            check(h.node?.type == "error" && (h.node?.string("text") ?? "").contains("undefinedThing"), "render error shown on screen: \(h.node?.string("text") ?? "-")")
            h.rt.stop()
        }

        // 3. Saving a file in a development folder is seen (hot reload).
        var seen: [String] = []
        let watcher = FolderWatcher(paths: [tpl.resolvingSymlinksInPath().path]) { seen += $0 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        try? "// changed\n".write(to: tpl.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let end = Date().addingTimeInterval(3)
        while !seen.contains(where: { $0.hasSuffix("/main.js") }) && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check(seen.contains(where: { $0.hasSuffix("/main.js") }), "saving main.js is seen by the folder watcher")
        _ = watcher

        // 4. Native part: build, call, event, print, crash and restart, build error.
        if !ModuleBuilder.compilerAvailable {
            print("skip  native part (no Command Line Tools)")
        } else {
            let f = root.appendingPathComponent("native")
            try? FileManager.default.createDirectory(at: f.appendingPathComponent("native"), withIntermediateDirectories: true)
            try? #"{"id":"local.test.native","name":"Native","version":"1.0","category":"tools","lighthouse":1,"permissions":{"native":true}}"#
                .write(to: f.appendingPathComponent("module.json"), atomically: true, encoding: .utf8)
            try? """
            lh.define({
              start() {
                lh.state.r = [];
                lh.worker.on('tick', (d) => lh.setState({ tick: d.n }));
                lh.worker.call('add', { a: 2, b: 40 }).then(v => lh.setState({ sum: v.sum, pid: v.pid }), e => lh.setState({ sum: 'err ' + e.message }));
              },
              render() { return lh.ui.text(`sum=${lh.state.sum} tick=${lh.state.tick}`); }
            });
            """.write(to: f.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
            let swift = """
            import Foundation
            Lighthouse.handle("add") { p in
                let a = p["a"] as? Int ?? 0, b = p["b"] as? Int ?? 0
                print("adding", a, b)
                return ["sum": a + b, "pid": Int(getpid())]
            }
            Lighthouse.handle("crash") { _ in exit(3) }
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
                struct C { static var n = 0 }
                C.n += 1
                Lighthouse.emit("tick", ["n": C.n])
            }
            Lighthouse.run()
            """
            try? swift.write(to: f.appendingPathComponent("native/main.swift"), atomically: true, encoding: .utf8)
            let t0 = Date()
            let outcome = ModuleBuilder.ensure(f)
            var bin: URL?
            switch outcome {
            case .built(let u, let s): bin = u; check(true, "native part built in \(String(format: "%.1f", s)) s")
            case .failed(let m, let lines): check(false, "native build: \(m) \(lines.prefix(5))")
            default: check(false, "native build: unexpected outcome")
            }
            if case .upToDate = ModuleBuilder.ensure(f) { check(true, "second build skipped (sources unchanged)") } else { check(false, "second build skipped") }
            _ = t0
            if let bin, case .success(let man) = ModuleManifest.load(folder: f) {
                let h = Harness(manifest: man, folder: f, data: root.appendingPathComponent("data-native"), worker: bin)
                h.wait(6) { (h.node?.string("text") ?? "").contains("sum=42") && !(h.node?.string("text") ?? "").contains("tick=undefined") }
                let t = h.node?.string("text") ?? ""
                check(t.contains("sum=42"), "lh.worker.call answered: \(t)")
                check(!t.contains("tick=undefined"), "worker events reach lh.worker.on")
                check(h.logs.contains { $0.contains("adding 2 40") }, "print() in the worker lands in the console")
                h.wait(3) { h.counters.workerPID != nil }
                check(h.counters.workerPID != nil && h.counters.workerMemory > 0, "worker CPU/memory measured (\(h.counters.workerMemory / 1024) KB)")
                // crash → restarted
                let oldPID = h.counters.workerPID
                h.rt.invokeWorkerForTest("crash")
                h.wait(5) { h.counters.workerPID != nil && h.counters.workerPID != oldPID }
                check(h.counters.workerPID != nil && h.counters.workerPID != oldPID, "crashed worker started again (pid \(oldPID.map(String.init) ?? "-") → \(h.counters.workerPID.map(String.init) ?? "-"))")
                let pid = h.counters.workerPID
                h.rt.stop()
                h.wait(5) { pid.map { kill($0, 0) != 0 } ?? true }
                check(pid.map { kill($0, 0) != 0 } ?? false, "worker ends when the module stops")
            }
            // A compile error is reported with its line.
            try? (swift + "\nlet broken: Int = \"text\"\n").write(to: f.appendingPathComponent("native/main.swift"), atomically: true, encoding: .utf8)
            if case .failed(let m, let lines) = ModuleBuilder.ensure(f) {
                check(m.contains("main.swift") && lines.contains { $0.contains("error:") }, "build error shown: \(m.prefix(140))")
            } else { check(false, "build error reported") }
        }
        // Received text can never become code: eval and every Function constructor throw, and the attempt is counted.
        if let h = module("evalblock", perms: "{}", code: """
            lh.define({
              start() {
                const r = [];
                const tryIt = (k, f) => { try { f(); r.push(k + ':ran'); } catch (e) { r.push(k + ':blocked'); } };
                tryIt('eval', () => eval('1+1'));
                tryIt('indirect', () => (0, globalThis.eval)('1+1'));
                tryIt('Function', () => new Function('return 1')());
                tryIt('ctor', () => (function () {}).constructor('return 1')());
                tryIt('async', () => (async function () {}).constructor('return 1')());
                tryIt('gen', () => (function* () {}).constructor('yield 1')());
                lh.state.r = r.join(' ');
                lh.state.fn = (function () {}) instanceof Function;
              },
              render() { return lh.ui.text(lh.state.r + ' fn=' + lh.state.fn); }
            });
            """) {
            h.wait { h.node != nil && h.counters.codeRunBlocked > 0 }
            let t = h.node?.string("text") ?? ""
            check(!t.contains(":ran") && t.components(separatedBy: ":blocked").count == 7, "eval / Function constructors blocked: \(t)")
            check(t.contains("fn=true"), "instanceof Function still works")
            check(h.counters.codeRunBlocked == 6, "code-run attempts counted (\(h.counters.codeRunBlocked))")
            h.rt.stop()
        }

        // Trust card: a session's counts add up onto what was kept.
        do {
            var c = ModuleCounters()
            c.requests = 3; c.bytesOut = 300; c.blocked = 1; c.notifications = 2
            c.hostStats = ["api.example.com": HostStat(requests: 3, blocked: 0, bytesOut: 300, bytesIn: 9000)]
            let a = ModuleTrustRecord().adding(c, seconds: 60)
            let b = a.adding(c, seconds: 60)
            check(b.requests == 6 && b.bytesOut == 600 && b.notifications == 4 && b.runSeconds == 120
                  && b.hosts["api.example.com"]?.bytesIn == 18000, "trust record adds sessions up")
            let r = ModuleReview.parse(#"{"risk":"medium","summary":"Sends the CPU to a server.","findings":[{"file":"main.js","line":12,"category":"send_out","severity":"medium","text":"Posts CPU usage."}]}"#,
                                       reviewer: "Test", hash: "h")
            check(r?.risk == .medium && r?.findings.first?.line == 12 && r?.findings.first?.category == "send_out", "AI review answer understood")
            check(ModuleReview.parse(#"{"risk":"none"}"#, reviewer: "Test", hash: "h") == nil, "AI review with an unknown risk refused")
            let code = ModuleCode.collect(tpl)
            check(code.files.map(\.path).sorted() == ["main.js", "module.json"], "review sends only module.json and code (\(code.files.map(\.path)))")
        }

        // Library index: entries without a checksum or https download are dropped by the reader; the model decodes.
        do {
            let json = #"{"version":1,"modules":[{"id":"a.b.c","name":"A","version":"1.0","download":"https://raw.githubusercontent.com/x/y/main/p.lhmodule","sha256":"\#(String(repeating: "a", count: 64))","permissions":{"storage":true}}]}"#
            let idx = try? JSONDecoder().decode(LibraryIndex.self, from: Data(json.utf8))
            check(idx?.modules.first?.perms.storage == true, "library index decodes")
        }

        // 3. Manifest checks.
        let bad = root.appendingPathComponent("badmanifest")
        try? FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try? #"{"id":"io.lighthouse.fake","name":"x","version":"1"}"#.write(to: bad.appendingPathComponent("module.json"), atomically: true, encoding: .utf8)
        try? "".write(to: bad.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        if case .failure = ModuleManifest.load(folder: bad) { check(true, "reserved id refused") } else { check(false, "reserved id refused") }
        // Category: required for new and development modules, tolerated for copies installed before it existed.
        let nocat = root.appendingPathComponent("nocategory")
        try? FileManager.default.createDirectory(at: nocat, withIntermediateDirectories: true)
        try? #"{"id":"local.test.nocat","name":"x","version":"1"}"#.write(to: nocat.appendingPathComponent("module.json"), atomically: true, encoding: .utf8)
        try? "".write(to: nocat.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        if case .failure(let p) = ModuleManifest.load(folder: nocat) { check(p.message.contains("category"), "missing category refused") } else { check(false, "missing category refused") }
        if case .success(let m) = ModuleManifest.load(folder: nocat, requireCategory: false) { check(m.kind == .other, "old copy without category lands in Other") } else { check(false, "old copy without category loads") }
        check(man.kind == .tools, "template has a category (\(man.kind.rawValue))")

        // A community module cannot pass itself off as Lighthouse's own.
        check(ModuleManifest.claimsLighthouse("Lighthouse") && ModuleManifest.claimsLighthouse("LİGHTHOUSE team")
              && ModuleManifest.claimsLighthouse("Light-House") && !ModuleManifest.claimsLighthouse("8ur4k")
              && !ModuleManifest.claimsLighthouse(nil), "author Lighthouse is refused")

        // The publisher shown for a library module is the GitHub account in its id.
        check(ModuleLibrary.githubUser(fromID: "io.github.ada-example.pomodoro") == "ada-example"
              && ModuleLibrary.githubUser(fromID: "com.example.x") == nil
              && ModuleLibrary.githubUser(fromID: "io.github.-bad.x") == nil, "publisher from the id")

        // Vault: only places that hold something are asked about; sizes and counts are measured.
        do {
            let v = root.appendingPathComponent("vault", isDirectory: true)
            try? FileManager.default.createDirectory(at: v.appendingPathComponent("sub"), withIntermediateDirectories: true)
            try? Data(count: 5000).write(to: v.appendingPathComponent("a.bin"))
            try? Data(count: 10).write(to: v.appendingPathComponent("sub/b.txt"))
            let empty = root.appendingPathComponent("vault-empty", isDirectory: true)
            try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            func place(_ id: String, _ k: ModuleVaultPlace.Kind) -> ModuleVaultPlace {
                ModuleVaultPlace(id: id, owner: "x", ownerTitle: "X", title: id, symbol: "tray", kind: k)
            }
            let items = ModuleFootprint.measure([place("full", .files([v])), place("empty", .files([empty])),
                                                 place("missing", .files([root.appendingPathComponent("nope")])),
                                                 place("rules0", .rules)], rules: 0)
            check(items.map(\.id) == ["full"], "only places holding something are asked (\(items.map(\.id)))")
            check(items.first?.count == 2 && (items.first?.size ?? 0) >= 5000, "vault counts files and size")
            check(ModuleFootprint.measure([place("r", .rules)], rules: 3).first?.count == 3, "rules count as a vault")
        }

        // Sidebar categories: auto categories, rename makes it the user's own, delete moves modules to Other.
        do {
            let l = ModuleSidebarLayout(persist: false)
            l.sync([(key: "network", kind: .network), (key: "storage", kind: .tools), (key: "module:a.b", kind: .other)])
            check(l.categories.map { $0.kind } == [.network, .tools, .other], "auto categories in kind order, Other last")
            let net = l.categories[0].id
            l.rename(net, to: "Mine")
            l.sync([(key: "network", kind: .network), (key: "storage", kind: .tools), (key: "module:a.b", kind: .other), (key: "dpi", kind: .network)])
            check(l.categories.count == 4 && l.categories[0].items == ["network"] && l.categories[2].kind == .network && l.categories[2].items == ["dpi"],
                  "a renamed category is not joined; a new automatic one is made before Other")
            l.delete(net)
            check(l.categories.last?.items == ["module:a.b", "network"], "deleting a category moves its modules to Other")
            let tools = l.categories[0].id
            l.move(item: "storage", to: l.categories.last!.id, at: 0)
            check(l.categories[0].items.isEmpty && l.categories.first?.id == tools, "a category stays when it becomes empty")
            l.moveCategory(tools, to: l.categories.count)
            check(l.categories.last?.id == tools, "categories move")
            l.sync([(key: "dpi", kind: .network)])
            check(l.categories.flatMap(\.items) == ["dpi"] && l.categories.count == 3, "removed modules leave, empty categories stay")
            let other = l.categories.first { $0.kind == .other }!
            check(l.canDelete(other), "empty Other can be deleted")
        }
        check(ModuleManifest.compare("1.10", "1.9") == .orderedDescending, "version compare 1.10 > 1.9")
        check(UserModuleStore.hosts(in: "fetch('https://api.x.com/a'); 'wss://live.y.io'") == ["api.x.com", "live.y.io"], "hosts found in code")

        print(failures == 0 ? "module selftest passed" : "module selftest: \(failures) failed")
        return failures == 0
    }

    /// Runs one module and keeps what it reports.
    final class Harness {
        let rt: ModuleRuntime
        var status: ModuleRuntime.Status = .starting
        var node: ModuleNode?
        var overview: ModuleNode?
        var errors: [String] = []
        var counters = ModuleCounters()

        var logs: [String] = []
        init(manifest: ModuleManifest, folder: URL, data: URL, worker: URL? = nil) {
            rt = ModuleRuntime(manifest: manifest, folder: folder, dataDir: data, workerURL: worker)
            rt.onStatus = { [weak self] in self?.status = $0 }
            rt.onRender = { [weak self] n, o in self?.node = n; self?.overview = o }
            rt.onLog = { [weak self] l in self?.logs.append(l.text); if l.level == "error" { self?.errors.append(l.text) }; print("     [\(l.level)] \(l.text.prefix(200))") }
            rt.onCounters = { [weak self] in self?.counters = $0 }
            rt.start()
        }

        func wait(_ seconds: Double = 4, until: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        func find(_ type: String, in n: ModuleNode? = nil) -> ModuleNode? {
            guard let n = n ?? node else { return nil }
            if n.type == type { return n }
            for c in n.children { if let f = find(type, in: c) { return f } }
            return nil
        }
    }
}
