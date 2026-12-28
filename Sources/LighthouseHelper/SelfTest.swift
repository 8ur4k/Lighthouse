import Foundation
import Darwin
import CPcap
import LighthouseKit

/// `LighthouseHelper --selftest`: checks parsers, filters and rule syntax without root.
enum SelfTest {
    static func run() -> Bool {
        var allOK = true
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "  — " + detail()))
            if !ok { allOK = false }
        }

        FanSelfTest.run { check($0, $1, $2) }

        // Protected paths
        check("protected: /System", Paths.isProtected("/System/Library/Kernels"))
        check("protected: home folder", Paths.isProtected("/Users/someone"))
        check("protected: .. trick", Paths.isProtected("/Users/someone/../../etc"))
        check("protected: Data volume alias", Paths.isProtected("/System/Volumes/Data/private/etc/hosts"))
        check("deletable: user cache", !Paths.isProtected("/Users/someone/Library/Caches/com.example"))
        check("deletable: system cache", !Paths.isProtected("/Library/Caches/com.example.app"))

        // pktap + Ethernet + IPv4 + UDP + DNS query (delegated by mDNSResponder for Discord)
        let query = dnsQuery("api.example.com", type: 1)
        let p1 = pktap(dlt: 1, outbound: true, pid: 321, comm: "mDNSResponder", epid: 777, ecomm: "Discord")
            + ethernet(0x0800) + ipv4(proto: 17, src: [192, 168, 1, 10], dst: [1, 1, 1, 1], payload: 8 + query.count)
            + udp(53_000, 53, payload: query.count) + query
        p1.withUnsafeBufferPointer { buf in
            let b = PacketBytes(p: buf.baseAddress!, count: buf.count)
            let pk = PacketParser.parse(b)
            check("pktap/IPv4/UDP decoding", pk?.pid == 321 && pk?.appPid == 777 && pk?.appName == "Discord" && pk?.dport == 53 && pk?.outbound == true,
                  String(describing: pk))
            if let pk {
                let m = DNS.parse(b, start: pk.payloadStart, end: pk.payloadEnd)
                check("DNS query", m?.name == "api.example.com" && m?.response == false && m?.qtype == 1, String(describing: m))
            }
        }

        // DNS response with CNAME + compression, inbound over a utun (VPN) interface
        let response = dnsResponse()
        let p2 = pktap(dlt: 0, outbound: false, pid: 321, comm: "mDNSResponder", epid: 0, ecomm: "")
            + le32(2) + ipv4(proto: 17, src: [10, 8, 0, 1], dst: [10, 8, 0, 2], payload: 8 + response.count)
            + udp(53, 53_000, payload: response.count) + response
        p2.withUnsafeBufferPointer { buf in
            let b = PacketBytes(p: buf.baseAddress!, count: buf.count)
            let pk = PacketParser.parse(b)
            let m = pk.flatMap { DNS.parse(b, start: $0.payloadStart, end: $0.payloadEnd) }
            let values = m?.answers.map(\.value) ?? []
            check("DNS answer (VPN tunnel, CNAME)", m?.response == true && m?.name == "www.example.com"
                  && values.contains("edge.example.net") && values.contains("93.184.216.34"), String(describing: m))
        }

        // TLS ClientHello over IPv6 inside a utun frame
        let hello = clientHello(sni: "cdn.discordapp.com")
        let p3 = pktap(dlt: 0, outbound: true, pid: 777, comm: "Discord Helper", epid: 0, ecomm: "")
            + le32(30) + ipv6(next: 6, payload: 20 + hello.count) + tcp(51_000, 443, flags: 0x18) + hello
        p3.withUnsafeBufferPointer { buf in
            let b = PacketBytes(p: buf.baseAddress!, count: buf.count)
            let pk = PacketParser.parse(b)
            let sni = pk.flatMap { TLSSniffer.serverName(b, start: $0.payloadStart, end: $0.payloadEnd) }
            check("TLS SNI (IPv6, VPN)", sni == "cdn.discordapp.com" && pk?.dst == "2001:db8::2" && pk?.sport == 51_000, "sni=\(sni ?? "nil") pk=\(String(describing: pk))")
        }

        // Plain HTTP request over Ethernet/IPv4
        let http = Array("GET /files/update.zip HTTP/1.1\r\nHost: Downloads.Example.COM:8080\r\nUser-Agent: test\r\n\r\n".utf8)
        let p4 = pktap(dlt: 1, outbound: true, pid: 999, comm: "curl", epid: 0, ecomm: "")
            + ethernet(0x0800) + ipv4(proto: 6, src: [192, 168, 1, 10], dst: [93, 184, 216, 34], payload: 20 + http.count)
            + tcp(52_000, 80, flags: 0x18) + http
        p4.withUnsafeBufferPointer { buf in
            let b = PacketBytes(p: buf.baseAddress!, count: buf.count)
            let pk = PacketParser.parse(b)
            let req = pk.flatMap { HTTPSniffer.request(b, start: $0.payloadStart, end: $0.payloadEnd) }
            check("HTTP Host", req?.host == "downloads.example.com" && req?.method == "GET" && req?.path == "/files/update.zip", String(describing: req))
        }

        // Hand-assembled kernel filter: valid, keeps DNS / ClientHello / HTTP, drops bulk traffic
        let program = BPFProgram.normal(snaplen: 2048)
        check("BPF program valid (\(program.count) instructions)", program.count > 10 && BPFProgram.isValid(program))
        check("BPF: DNS query passes", BPFProgram.matches(program, p1))
        check("BPF: DNS answer (VPN) passes", BPFProgram.matches(program, p2))
        check("BPF: TLS ClientHello (IPv6) passes", BPFProgram.matches(program, p3))
        check("BPF: HTTP request passes", BPFProgram.matches(program, p4))
        let appData: [UInt8] = [0x17, 3, 3, 0, 32] + [UInt8](repeating: 0xAB, count: 32)
        let bulk = pktap(dlt: 1, outbound: false, pid: 777, comm: "Discord", epid: 0, ecomm: "")
            + ethernet(0x0800) + ipv4(proto: 6, src: [162, 159, 128, 233], dst: [192, 168, 1, 10], payload: 20 + appData.count)
            + tcp(443, 51_000, flags: 0x18) + appData
        check("BPF: encrypted data packet stays in the kernel", !BPFProgram.matches(program, bulk))
        let ack = pktap(dlt: 0, outbound: true, pid: 777, comm: "Discord", epid: 0, ecomm: "")
            + le32(30) + ipv6(next: 6, payload: 20) + tcp(51_000, 443, flags: 0x10)
        check("BPF: empty ACK stays in the kernel", !BPFProgram.matches(program, ack))

        // pf rule syntax (pfctl -n parses without loading)
        let rules = Enforcer.render([
            RuleSockets(action: .block, tcp: [50_001, 50_002], udp: [50_003], upPipe: nil, downPipe: nil),
            RuleSockets(action: .limit, tcp: [50_010], udp: [50_011, 50_012], upPipe: 61_001, downPipe: 61_002),
            RuleSockets(action: .limit, tcp: [50_020], udp: [50_021], upPipe: nil, downPipe: 61_004, upBlocked: true, downBlocked: false),
            RuleSockets(action: .limit, tcp: [50_030], udp: [], upPipe: 61_005, downPipe: nil, upBlocked: false, downBlocked: true),
        ])
        check("Speed limit rules are quick (dummynet without quick doesn't slow anything on macOS)",
              rules.split(separator: "\n").filter { $0.hasPrefix("dummynet") }.allSatisfy { $0.hasPrefix("dummynet out quick") || $0.hasPrefix("dummynet in quick") })
        check("A zero-speed direction becomes a block rule", rules.contains("block return out quick on ! lo0 proto tcp from any port 50020")
              && rules.contains("block drop in quick on lo0 inet proto tcp from ! 127.0.0.0/8 to any port 50030"))
        let scoped = Enforcer.sanitize(NetPolicy(rules: [
            NetPolicyRule(appName: "x", matchPaths: ["/Applications/X.app"], action: .block, remoteAddrs: ["1.2.3.4", "bad;rule"]),
            NetPolicyRule(appName: "y", matchPaths: ["/Applications/Y.app"], action: .block, remoteAddrs: ["not-an-ip"]),
            NetPolicyRule(appName: "z", matchPaths: ["/Applications/Z.app"], action: .limit, downKbps: 0, upKbps: 3),
        ]))
        check("The address scope is cleaned, an invalid scope doesn't spread to the whole app",
              scoped.rules.count == 2 && scoped.rules[0].remoteAddrs == ["1.2.3.4"] && scoped.rules[1].downKbps == 0 && scoped.rules[1].upKbps == 3)
        let r = LighthouseHelper_run("/sbin/pfctl", ["-n", "-f", "-"], input: rules)
        check("pf rule syntax (pfctl -n)", r.status == 0, Enforcer.pfMessages(r.err))

        // fs_usage lines
        let l1 = "12:34:56.789012  WrData[A]       D=0x0123abcd  B=0x4000   /dev/disk3s1  /Users/someone/Library/Caches/foo.db                  0.000214 W kernel_task.1234"
        let e1 = FSUsageParser.parse(l1)
        check("fs_usage WrData", e1?.op == "WrData[A]" && e1?.path == "/Users/someone/Library/Caches/foo.db" && e1?.bytes == 0x4000 && e1?.process == "kernel_task",
              String(describing: e1))
        let l2 = "12:34:56.800000  open              F=24       (R_____)  /Applications/Google Chrome.app/Contents/Info.plist         0.000031   Google Chrome H.98765"
        let e2 = FSUsageParser.parse(l2)
        check("fs_usage path/process with spaces", e2?.path == "/Applications/Google Chrome.app/Contents/Info.plist" && e2?.process == "Google Chrome H",
              String(describing: e2))
        let l3 = "12:34:56.810000  open              F=3        (_WC_T______)  /Users/someone/Library/Application Support/New/a.json   0.000040   sh.4321"
        let e3 = FSUsageParser.parse(l3)
        check("fs_usage open for writing = change", e3?.op == "open_c" && FSUsageParser.isImportant(e3?.op ?? "")
              && e3?.path == "/Users/someone/Library/Application Support/New/a.json", String(describing: e3))
        check("fs_usage open for reading is not a change", FSUsageParser.parse(l2).map { !FSUsageParser.isImportant($0.op) } ?? false)
        check("fs_usage failed call is skipped", FSUsageParser.parse("12:34:56.900000  lstat64    [  2]   /nope   0.000006   app.789") == nil)

        // Focused mode picks change lines from the bytes (helper build 4): right lines, and fast enough for fs_usage.
        do {
            let mk = "12:34:56.820000  mkdir             /Users/someone/Library/Application Support/X   0.000040   bash.11"
            let picked = FSUsageParser.changeLines(Data([l1, l2, l3, mk, "12:34:56.900000  lstat64    /a/b   0.000006   app.789", "garbage"]
                .joined(separator: "\n").utf8))
            check("fs stream: change lines picked from bytes", picked == [l1, l3, mk], picked.joined(separator: " | "))
            var noise = ""
            for i in 0..<20_000 {
                noise += "12:34:56.789012  stat64            /Users/someone/Library/Caches/foo/\(i).db                     0.000014   Google Chrome H.98765\n"
                noise += "12:34:56.789013  open              F=24       (R_____)  /Applications/Google Chrome.app/Contents/Info.plist   0.000031   Google Chrome H.98765\n"
                noise += "12:34:56.789014  close             F=24                                                      0.000002   Google Chrome H.98765\n"
                if i % 1000 == 0 { noise += mk + "\n" }
            }
            let data = Data(noise.utf8)
            let t0 = Date()
            let found = FSUsageParser.changeLines(data).count
            let rate = Double(data.count) / max(Date().timeIntervalSince(t0), 0.0001) / 1_000_000
            #if DEBUG
            let fastEnough = true
            #else
            let fastEnough = rate > 40
            #endif
            check("fs stream: byte filter keeps up", found == 20 && fastEnough, String(format: "%.0f MB/s, %d lines", rate, found))
        }

        // A tool that ignores SIGTERM while its pipe is full is killed (build 3 left fs_usage running for good).
        do {
            let w = FSWatcher()
            w.onEvents = { _ in }
            w.configure(FSWatcher.Focus(exclude: [], drop: [], focus: ["/nowhere/"], cap: 400))
            w.testCommand = ("/bin/sh", ["-c", "trap '' TERM; exec /usr/bin/yes 12:34:56.000000"])
            w.start()
            Thread.sleep(forTimeInterval: 1)
            w.stop()
            Thread.sleep(forTimeInterval: 3)
            let left = LighthouseHelper_run("/usr/bin/pgrep", ["-P", "\(getpid())", "yes"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
            check("fs stream: a stuck tool is killed on stop", left.isEmpty, left.isEmpty ? "" : "still running: \(left)")
        }

        // A flood of output (like unfocused fs_usage): memory stays bounded, focused writes get through, stop is instant.
        do {
            let sample = FileManager.default.temporaryDirectory.appendingPathComponent("wt-fs-flood.txt")
            var text = ""
            for i in 0..<2000 {
                text += "12:34:56.789012  WrData[A]       D=0x0123abcd  B=0x4000   /dev/disk3s1  /Users/someone/Library/Caches/com.apple.x/\(i).db   0.000214 W kernel_task.1234\n"
            }
            text += "12:34:56.790000  mkdir             /Users/someone/Library/Application Support/NewApp   0.000040   installer.5678\n"
            try? text.write(to: sample, atomically: true, encoding: .utf8)
            let w = FSWatcher()
            let got = Counter()
            w.onEvents = { evs in
                got.add(evs.count, focused: evs.contains { $0[4]?.stringValue == "/Users/someone/Library/Application Support/NewApp" })
            }
            w.configure(FSWatcher.Focus(exclude: [], drop: ["/Users/someone/Library/Caches/com.apple."],
                                        focus: ["/Users/someone/Library/Application Support/"], cap: 2500))
            w.testCommand = ("/bin/sh", ["-c", "while :; do cat '\(sample.path)'; done"])
            w.start()
            Thread.sleep(forTimeInterval: 3)
            let rss = Int(ProcCounters.read(pid: getpid())?.footprint ?? 0)
            let t0 = Date()
            w.stop()
            let stopTime = Date().timeIntervalSince(t0)
            check("fs stream: focused write passed on, noise dropped", got.focused && got.total > 0, "\(got.total) olay")
            check("fs stream: stop doesn't wait", stopTime < 0.5 && !w.isRunning, String(format: "%.3f sn", stopTime))
            check("fs stream: memory bounded", rss < 300_000_000, "\(rss / 1_000_000) MB")
            try? FileManager.default.removeItem(at: sample)
        }

        // Endpoint Security (eslogger) lines: the exact process and the right path for every event kind.
        do {
            func proc(_ pid: Int, _ exe: String, ppid: Int = 1, platform: Bool = true, team: Any = NSNull(), sid: String = "x") -> [String: Any] {
                ["audit_token": ["pid": pid, "euid": 501], "ppid": ppid, "original_ppid": ppid, "executable": ["path": exe, "path_truncated": false],
                 "signing_id": sid, "team_id": team, "is_platform_binary": platform, "responsible_audit_token": ["pid": 900]]
            }
            var seq = 100
            func line(_ type: String, _ event: [String: Any], _ p: [String: Any]) -> String {
                seq += 1
                let o: [String: Any] = ["schema_version": 1, "event_type": 1, "global_seq_num": seq, "seq_num": seq, "time": "2026-12-16T03:00:00.000000000Z",
                                        "event": [type: event], "process": p]
                let d = try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])
                return String(decoding: d, as: UTF8.self)
            }
            let bash = proc(4321, "/bin/bash", ppid: 4300)
            let dir = ["path": "/Users/u/Library/LaunchAgents"]
            let create = ESWatcher.compact(line: line("create", ["destination_type": 1, "destination": ["new_path": ["dir": dir, "filename": "a.plist", "mode": 420]]], bash))
            check("es: create (new path)", create?.path == "/Users/u/Library/LaunchAgents/a.plist" && create?.pid == 4321 && create?.ppid == 4300
                  && create?.exe == "/bin/bash" && create?.platform == true && create?.responsiblePid == 900, "\(String(describing: create))")
            let created2 = ESWatcher.compact(line: line("create", ["destination_type": 0, "destination": ["existing_file": ["path": "/tmp/x"]]], bash))
            check("es: create (existing file)", created2?.path == "/tmp/x")
            let ren = ESWatcher.compact(line: line("rename", ["source": ["path": "/a/old"], "destination_type": 1,
                                                              "destination": ["new_path": ["dir": ["path": "/a"], "filename": "new"]]], bash))
            check("es: rename", ren?.op == "rename" && ren?.path == "/a/new" && ren?.path2 == "/a/old")
            let chrome = proc(777, "/Applications/Google Chrome.app/Contents/Frameworks/x/GoogleUpdater", platform: false, team: "EQHXZ8M8AV", sid: "com.google.GoogleUpdater")
            let close = ESWatcher.compact(line: line("close", ["modified": true, "target": ["path": "/Applications/Google Chrome.app/Contents/Info.plist"]], chrome))
            check("es: close of a written file → write with signer", close?.op == "write" && close?.teamID == "EQHXZ8M8AV" && close?.platform == false)
            let fork = ESWatcher.compact(line: line("fork", ["child": proc(5000, "/bin/bash", ppid: 4321)], bash))
            check("es: fork names the child", fork?.op == "fork" && fork?.pid == 5000 && fork?.ppid == 4321)
            let exec = ESWatcher.compact(line: line("exec", ["target": proc(5000, "/bin/sh", ppid: 4321), "script": ["path": "/Volumes/X/install.sh"], "args": ["sh", "install.sh"]], bash))
            check("es: exec names the new program and script", exec?.op == "exec" && exec?.exe == "/bin/sh" && exec?.path2 == "/Volumes/X/install.sh")
            let btm = ESWatcher.compact(line: line("btm_launch_item_add", ["instigator": bash, "item": ["item_url": "file:///Users/u/Library/LaunchAgents/a.plist", "item_type": 2],
                                                                           "executable_path": "/Users/u/.hidden/run"], proc(300, "/usr/libexec/backgroundtaskmanagementd")))
            check("es: login item names who asked for it", btm?.op == "btm_add" && btm?.pid == 4321 && btm?.path == "/Users/u/Library/LaunchAgents/a.plist"
                  && btm?.path2 == "/Users/u/.hidden/run")
            check("es: event type from bytes", ESWatcher.eventType(line("unlink", ["target": ["path": "/x"]], bash)) == "unlink")

            // A stream: unwritten closes are dropped before parsing, focused paths pass, kernel drops are counted.
            let sample = FileManager.default.temporaryDirectory.appendingPathComponent("wt-es-flood.txt")
            var text = ""
            for i in 0..<3000 { text += line("close", ["modified": false, "target": ["path": "/Users/u/Library/Caches/\(i)"]], bash) + "\n" }
            text += line("create", ["destination_type": 1, "destination": ["new_path": ["dir": ["path": "/Users/u/Library/Application Support"], "filename": "NewApp"]]], bash) + "\n"
            seq += 5   // 5 events the kernel dropped
            text += line("unlink", ["target": ["path": "/Users/u/Library/Application Support/Other"]], bash) + "\n"
            try? text.write(to: sample, atomically: true, encoding: .utf8)
            let w = ESWatcher()
            let got = ESCounter()
            w.onEvents = { data in got.add(data) }
            w.configure(ESWatcher.Config(events: ["create"], drop: [], focus: ["/Users/u/Library/Application Support/"], cap: 4000))
            w.testCommand = ("/bin/sh", ["-c", "cat '\(sample.path)'; sleep 30"])
            w.start()
            Thread.sleep(forTimeInterval: 1.5)
            let t0 = Date()
            w.stop()
            let stopTime = Date().timeIntervalSince(t0)
            Thread.sleep(forTimeInterval: 0.3)
            check("es stream: only written files and changes passed on", got.paths.contains("/Users/u/Library/Application Support/NewApp")
                  && got.paths.contains("/Users/u/Library/Application Support/Other") && got.paths.count == 2, "\(got.paths.count) paths")
            check("es stream: events lost by the kernel are counted", got.lost == 5, "lost \(got.lost)")
            check("es stream: stop doesn't wait", stopTime < 0.5 && !w.isRunning, String(format: "%.3f s", stopTime))

            // Throughput of the byte filter + parse (eslogger can print tens of MB/s while an install runs).
            var big = Data()
            for _ in 0..<20 { big.append(Data(text.utf8)) }
            let w2 = ESWatcher()
            let got2 = ESCounter()
            w2.onEvents = { data in got2.add(data) }
            w2.configure(ESWatcher.Config(events: ["create"], drop: [], focus: ["/Users/u/"], cap: 20_000))
            let bigFile = FileManager.default.temporaryDirectory.appendingPathComponent("wt-es-big.txt")
            try? big.write(to: bigFile)
            w2.testCommand = ("/bin/cat", [bigFile.path])
            let t1 = Date()
            w2.start()
            while got2.paths.count < 2 && Date().timeIntervalSince(t1) < 20 { Thread.sleep(forTimeInterval: 0.05) }
            let mbps = Double(big.count) / 1_000_000 / max(0.001, Date().timeIntervalSince(t1))
            w2.stop()
            #if DEBUG
            print("INFO  es stream: \(Int(mbps)) MB/s in a debug build (measure with the release build: ~500 MB/s)")
            #else
            check("es stream: keeps up (\(Int(mbps)) MB/s)", mbps > 40, "\(Int(mbps)) MB/s")
            #endif
            try? FileManager.default.removeItem(at: sample)
            try? FileManager.default.removeItem(at: bigFile)
        }

        check("domain validation", validHostname("cdn.discordapp.com") && !validHostname("1.2.3.4") && !validHostname("bad host.com"))

        // Root deletion rules (checked without deleting anything)
        func refused(_ p: String) -> Bool { DeletionCheck.resolve(p).path == nil }
        check("delete: protected system folder refused", refused("/System/Library/CoreServices/Finder.app"))
        check("delete: /etc refused", refused("/private/etc/sudoers") && refused("/etc/hosts"))
        check("delete: macOS component refused", refused("/Library/LaunchDaemons/com.apple.example.plist"))
        check("delete: location not on the list refused", refused("/Library/Keychains/System.keychain"))
        check("delete: app leftover accepted", DeletionCheck.resolve("/Library/Application Support/Example App").path == "/Library/Application Support/Example App",
              DeletionCheck.resolve("/Library/Application Support/Example App").reason ?? "")
        check("delete: app in /Applications accepted", DeletionCheck.resolve("/Applications/Example.app").path != nil,
              DeletionCheck.resolve("/Applications/Example.app").reason ?? "")
        let trap = "/private/tmp/wt-selftest-\(getpid())"
        try? FileManager.default.removeItem(atPath: trap)
        try? FileManager.default.createDirectory(atPath: trap, withIntermediateDirectories: false)
        symlink("/private/etc", trap + "/etc")
        check("delete: symbolic link trick refused", refused(trap + "/etc/hosts"), DeletionCheck.resolve(trap + "/etc/hosts").reason ?? "accepted!")
        check("delete: user-owned folder refused", refused(trap + "/file"))
        try? FileManager.default.removeItem(atPath: trap)
        // Install backups (helper build 3): names and places, checked without mounting or copying anything
        check("backup: snapshot name checked", InstallBackups.validSnapshot("com.apple.TimeMachine.2026-12-16-002404.local")
              && !InstallBackups.validSnapshot("com.apple.TimeMachine.2026-12-16-002404.local; rm") && !InstallBackups.validSnapshot("../x"))
        check("backup: report id checked", InstallBackups.validReport(UUID().uuidString) && !InstallBackups.validReport("../../etc"))
        check("backup: app places accepted", InstallBackups.allowed("/Library/LaunchDaemons/com.example.helper.plist") != nil
              && InstallBackups.allowed("/Applications/Example.app") != nil)
        check("backup: system, home and macOS places refused", InstallBackups.allowed("/private/etc/sudoers") == nil
              && InstallBackups.allowed("/Users/someone/Library/x") == nil && InstallBackups.allowed("/Library/LaunchDaemons/com.apple.x.plist") == nil
              && InstallBackups.allowed("/Library/Application Support/Lighthouse Helper/x") == nil && InstallBackups.allowed("/Applications/../etc/x") == nil)
        let walk = "/private/tmp/wt-selftest-walk-\(getpid())"
        try? FileManager.default.createDirectory(atPath: walk + "/real/a", withIntermediateDirectories: true)
        symlink("/private/etc", walk + "/link")
        check("backup: no link on the way", InstallBackups.inside(walk, "/real/a") != nil && InstallBackups.inside(walk, "/link/hosts") == nil)
        try? FileManager.default.removeItem(atPath: walk)
        check("critical processes are protected", CriticalProcesses.contains(path: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow")
              && CriticalProcesses.contains(path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer")
              && !CriticalProcesses.contains(path: "/Applications/Safari.app/Contents/MacOS/Safari")
              && !CriticalProcesses.contains(path: "/usr/local/bin/logd"))

        print(allOK ? String(localized: "\nAll tests passed.") : "\nSome tests FAILED.")
        return allOK
    }

    // MARK: Packet builders

    static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)] }
    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }

    static func pktap(dlt: UInt32, outbound: Bool, pid: Int32, comm: String, epid: Int32, ecomm: String) -> [UInt8] {
        var h = [UInt8](repeating: 0, count: 156)
        func put(_ off: Int, _ bytes: [UInt8]) { for (i, b) in bytes.enumerated() { h[off + i] = b } }
        put(0, le32(156))
        put(4, le32(1))
        put(8, le32(dlt))
        put(12, Array("en0".utf8))
        put(36, le32(outbound ? 2 : 1))
        put(52, le32(UInt32(bitPattern: pid)))
        put(56, Array(comm.utf8.prefix(16)))
        put(84, le32(UInt32(bitPattern: epid)))
        put(88, Array(ecomm.utf8.prefix(16)))
        return h
    }

    static func ethernet(_ type: Int) -> [UInt8] { [UInt8](repeating: 0x11, count: 12) + be16(type) }

    static func ipv4(proto: UInt8, src: [UInt8], dst: [UInt8], payload: Int) -> [UInt8] {
        var h: [UInt8] = [0x45, 0]
        h += be16(20 + payload)
        h += [0, 0, 0, 0, 64, proto, 0, 0]
        return h + src + dst
    }

    static func ipv6(next: UInt8, payload: Int) -> [UInt8] {
        var h: [UInt8] = [0x60, 0, 0, 0]
        h += be16(payload)
        h += [next, 64]
        let src: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
        let dst: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
        return h + src + dst
    }

    static func udp(_ sport: Int, _ dport: Int, payload: Int) -> [UInt8] { be16(sport) + be16(dport) + be16(8 + payload) + [0, 0] }

    static func tcp(_ sport: Int, _ dport: Int, flags: UInt8) -> [UInt8] {
        var h = be16(sport) + be16(dport)
        h += [0, 0, 0, 1, 0, 0, 0, 0, 0x50, flags]
        h += be16(65_535)
        return h + [0, 0, 0, 0]
    }

    static func labels(_ name: String) -> [UInt8] {
        var out: [UInt8] = []
        for part in name.split(separator: ".") {
            out.append(UInt8(part.utf8.count))
            out += Array(part.utf8)
        }
        return out + [0]
    }

    static func dnsQuery(_ name: String, type: Int) -> [UInt8] {
        var m: [UInt8] = [0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        m += labels(name)
        return m + be16(type) + be16(1)
    }

    static func dnsResponse() -> [UInt8] {
        var m: [UInt8] = [0x12, 0x34, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0]
        m += labels("www.example.com") + be16(1) + be16(1)
        let cname = labels("edge.example.net")
        m += [0xC0, 0x0C] + be16(5) + be16(1) + [0, 0, 0, 60] + be16(cname.count) + cname
        m += [0xC0, 0x0C] + be16(1) + be16(1) + [0, 0, 0, 60] + be16(4) + [93, 184, 216, 34]
        return m
    }

    static func clientHello(sni: String) -> [UInt8] {
        let name = Array(sni.utf8)
        var sniExt: [UInt8] = be16(0) + be16(name.count + 5)
        sniExt += be16(name.count + 3) + [0] + be16(name.count) + name
        let versions: [UInt8] = be16(0x002b) + be16(3) + [2, 3, 4]
        let exts = versions + sniExt
        var body: [UInt8] = [3, 3] + [UInt8](repeating: 7, count: 32)
        body += [0] + be16(2) + [0x13, 0x01] + [1, 0]
        body += be16(exts.count) + exts
        let handshake: [UInt8] = [1, 0] + be16(body.count) + body
        return [0x16, 3, 1] + be16(handshake.count) + handshake
    }
}

/// Module-qualified alias so the self-test can call the global `run` despite the `run()` method above.
func LighthouseHelper_run(_ path: String, _ args: [String], input: String? = nil) -> RunResult {
    run(path, args, input: input, timeout: 15)
}


private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var total = 0
    private(set) var focused = false
    func add(_ n: Int, focused f: Bool) { lock.lock(); total += n; if f { focused = true }; lock.unlock() }
}

private final class ESCounter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var paths: Set<String> = []
    private(set) var lost = 0
    func add(_ data: JSONValue) {
        lock.lock()
        for e in data["e"]?.arrayValue ?? [] { if let p = e[10]?.stringValue, !p.isEmpty { paths.insert(p) } }
        lost = max(lost, data["lost"]?.intValue ?? 0)
        lock.unlock()
    }
}
