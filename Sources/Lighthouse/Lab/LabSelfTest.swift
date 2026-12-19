import Foundation
import LighthouseKit

/// `Lighthouse --lab-selftest`: the Analysis Lab's report pieces on made-up data (no virtual Mac needed): the disk
/// comparison, the network record summary, the recorder's eslogger and fs_usage lines, the AI's path trimming.
enum LabSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ cond: Bool) { print((cond ? "ok   " : "FAIL ") + name); if !cond { ok = false } }
        let home = InstallPaths.home
        func e(_ size: Int64, _ m: Double, dir: Bool = false) -> LabDisk.Entry { LabDisk.Entry(size: size, modified: m, born: m, dir: dir) }

        // Disk comparison.
        let base: [String: LabDisk.Entry] = [
            "/Users/emre": e(0, 1, dir: true), "/Users/emre/.zshrc": e(10, 1), "/Users/emre/Documents": e(0, 1, dir: true),
            "/Users/emre/Documents/a.txt": e(5, 1), "/Users/emre/Documents/old": e(0, 1, dir: true), "/Users/emre/Documents/old/x": e(3, 1),
            "/Applications": e(0, 1, dir: true),
        ]
        var run = base
        run["/Users/emre/.zshrc"] = e(40, 9)
        run["/Users/emre/Documents/a.txt"] = nil
        run["/Users/emre/Documents/old"] = nil; run["/Users/emre/Documents/old/x"] = nil
        run["/Applications/Evil.app"] = e(0, 9, dir: true); run["/Applications/Evil.app/Contents/MacOS/evil"] = e(1000, 9)
        run["/Users/emre/Library/LaunchAgents/com.evil.plist"] = e(300, 9)
        let ch = LabAnalysis.changes(run: run, base: base, account: "emre")
        func has(_ p: String, _ s: InstallItemStatus) -> Bool { ch.contains { $0.host == p && $0.status == s } }
        check("changed file found", has(home + "/.zshrc", .modified))
        check("deleted file found", has(home + "/Documents/a.txt", .deleted))
        check("deleted folder counted once", has(home + "/Documents/old", .deleted) && !ch.contains { $0.host == home + "/Documents/old/x" })
        check("new app found", has("/Applications/Evil.app", .created))
        check("guest home shown as this home", LabAnalysis.classify(home + "/Library/LaunchAgents/com.evil.plist").category == .launchAgent)
        check("user folder grouped", LabAnalysis.classify(home + "/Documents/deep/file.pdf").key == home + "/Documents")

        // Network record.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wt-lab-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let net = dir.appendingPathComponent("network.jsonl")
        let lines = [
            #"{"kind":"dns","t":1,"name":"api.example.com","answers":["203.0.113.5"]}"#,
            #"{"kind":"tcp","t":2,"dst":"203.0.113.5","port":443,"name":"api.example.com","sni":"api.example.com","outcome":"ok","tls":"intercepted","up":5000,"down":200}"#,
            #"{"kind":"tcp","t":3,"dst":"203.0.113.5","port":443,"name":"api.example.com","sni":"api.example.com","outcome":"ok","tls":"intercepted","up":1000,"down":100}"#,
            #"{"kind":"tcp","t":4,"dst":"198.51.100.9","port":587,"name":"smtp.example.com","outcome":"refusedMail"}"#,
            #"{"kind":"http","t":5,"method":"POST","host":"api.example.com","path":"/up?id=7&k=x","status":200,"tls":true,"requestBytes":4800}"#,
            #"{"kind":"tls","t":6,"dst":"203.0.113.77","port":443,"sni":"pinned.example.com","outcome":"certificateRefused"}"#,
        ]
        try? lines.joined(separator: "\n").write(to: net, atomically: true, encoding: .utf8)
        var info = InstallLabInfo(runID: "t", internet: "mediated", https: "read", watch: "invisible", macOS: "27", account: "emre", file: "x.dmg")
        LabNetSummary.fill(&info, log: net)
        check("connections summed per server", info.hosts.count == 1 && info.hosts[0].connections == 2 && info.bytesOut == 6000)
        check("mail refusal kept", info.refused.first?.reason == "refusedMail")
        check("web request kept", info.http.first?.method == "POST" && info.http.first?.requestBytes == 4800)
        check("pinning noticed", info.certificateRefusedBy == ["pinned.example.com"])
        check("query values left out for the AI", LabAI.pathOnly("/up?id=7&k=x") == "/up?id&k")

        // Recorder lines.
        let agent = dir.appendingPathComponent("agent.log")
        let es = [
            "#mode es",
            #"{"time":"2026-12-16T10:00:01.123456789Z","process":{"executable":{"path":"/Applications/Evil.app/Contents/MacOS/evil"},"audit_token":{"pid":500},"ppid":1},"event":{"create":{"destination":{"new_path":{"dir":{"path":"/Users/emre/Library/LaunchAgents"},"filename":"com.evil.plist"}}}}}"#,
            #"{"time":"2026-12-16T10:00:02Z","process":{"executable":{"path":"/bin/bash"},"audit_token":{"pid":501},"ppid":500},"event":{"exec":{"target":{"executable":{"path":"/bin/bash"}},"args":["bash","/Users/emre/.local/upd.sh"]}}}"#,
            #"{"time":"2026-12-16T10:00:03Z","process":{"executable":{"path":"/usr/bin/nc"},"audit_token":{"pid":90},"ppid":80},"event":{"close":{"target":{"path":"/x"},"modified":true}}}"#,
        ]
        try? es.joined(separator: "\n").write(to: agent, atomically: true, encoding: .utf8)
        let (mode, evs) = LabAgentLog.read(agent, day: Date())
        check("eslogger mode read", mode == "es")
        check("eslogger create read", evs.first?.op == "create" && evs.first?.path == "/Users/emre/Library/LaunchAgents/com.evil.plist")
        check("script path kept for bash", evs.contains { $0.op == "exec" && $0.path == "/Users/emre/.local/upd.sh" })
        check("recorder's own tools left out", !evs.contains { $0.process == "/usr/bin/nc" })
        let fs = ["#mode fs",
                  "10:00:01.000001  open              F=4        (_WC_T_____)  /Users/emre/Library/Application Support/Evil Stuff/cfg.json      0.000020   evil.512",
                  "10:00:01.000002  open              F=5        (R_________)  /System/Library/x                                                0.000010   evil.512",
                  "10:00:01.000003  unlink                                    /Users/emre/Documents/a.txt                                       0.000030   evil.512"]
        try? fs.joined(separator: "\n").write(to: agent, atomically: true, encoding: .utf8)
        let (m2, e2) = LabAgentLog.read(agent, day: Date())
        check("fs_usage mode read", m2 == "fs" && e2.count == 2)
        check("fs_usage path with spaces", e2.first?.path == "/Users/emre/Library/Application Support/Evil Stuff/cfg.json" && e2.first?.process == "evil")
        check("fs_usage delete", e2.last?.op == "delete")

        // macOS's own background work vs the program's.
        let sw = { (k: String, c: InstallCategory, st: InstallItemStatus, p: [String], pr: [String]) in LabSystemWork.reason(key: k, category: c, status: st, paths: p, processes: pr) }
        check("Apple service cache is macOS's own", sw(home + "/Library/Caches/familycircled", .cache, .created, [home + "/Library/Caches/familycircled/x"], []) == "appleService")
        check("com.apple folder inside is macOS's own", sw("/private/var/db/somestore", .other, .modified,
                                                          ["/private/var/db/somestore/Library/Caches/com.apple.AppleMediaServices/a"], []) == "appleFolder")
        check("modified system database is macOS's own", sw("/private/var/db/gkopaque.bundle/Contents/Resources", .other, .modified, [], []) == "systemDatabase")
        check("com.apple launch agent never dismissed", sw(home + "/Library/LaunchAgents/com.apple.update.plist", .launchAgent, .created, [], []) == nil)
        check("program data never dismissed", sw(home + "/Library/Application Support/Weather Pro", .support, .created,
                                                [home + "/Library/Application Support/Weather Pro/first-run"], []) == nil)
        check("a non-Apple writer is never dismissed", sw(home + "/Library/Caches/com.apple.fake", .cache, .created, [], ["evil"]) == nil)
        check("framework data folder is macOS's own", sw(home + "/Library/KeyboardServices", .other, .modified, [home + "/Library/KeyboardServices/x.db"], []) == "appleService")
        check("daemon-named folder is macOS's own", sw(home + "/Library/MediaAnalysis", .other, .modified, [home + "/Library/MediaAnalysis/a"], []) == "appleService")
        check("a short or look-alike name is not Apple's", sw(home + "/Library/Application Support/Weather", .support, .created,
                                                              [home + "/Library/Application Support/Weather/a"], []) == nil)
        check("System Settings' own cache is macOS's own", sw(home + "/Library/Group Containers/com.apple.systempreferences.cache", .container, .created,
                                                              [home + "/Library/Group Containers/com.apple.systempreferences.cache/a"], ["Settings"]) == "appleService")
        check("systemgroup preferences are macOS's own", sw(home + "/Library/Preferences/systemgroup.com.apple.icloud.x.plist", .preferences, .modified, [], []) == "appleService")
        print(ok ? "All lab checks passed." : "Some lab checks FAILED.")
        return ok
    }
}
