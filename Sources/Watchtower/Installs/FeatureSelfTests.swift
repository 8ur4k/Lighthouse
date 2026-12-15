import Foundation
import CoreAudio

/// `Watchtower --mixer-selftest <report>`: plays a quiet tone with afplay, takes it through a mixer route at 50 % and
/// 200 % and checks the measured level (needs the system audio recording permission: run the signed bundle with
/// `open -n … --args --mixer-selftest …`). `Watchtower --install-selftest`: path classification, the login item parser
/// and a made-up install (files created in the user's Library and removed again).
enum FeatureSelfTests {
    private static var lines: [String] = []
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        lines.append((ok ? "✓ " : "✗ ") + name + (detail.isEmpty ? "" : " — " + detail))
        if !ok { failures += 1 }
    }

    // MARK: Mixer

    static func mixer(reportPath: String?) -> Bool {
        lines = []
        failures = 0
        let perm = AudioCapturePermission.current()
        lines.append(String(localized: "Permission state: \(perm)"))
        if perm == .unknown {
            let sem = DispatchSemaphore(value: 0)
            AudioCapturePermission.request { ok in
                lines.append(String(localized: "Permission request result: \(ok)"))
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 60)
        }
        // A 6 s, 440 Hz tone at 5 % (quiet).
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("wt-mixer-test.wav")
        writeTone(to: wav, seconds: 6, amplitude: 0.05)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        p.arguments = [wav.path]
        do { try p.run() } catch { check(String(localized: "afplay started"), false, "\(error)"); return finish(reportPath) }
        defer { if p.isRunning { p.terminate() } }

        var object: AudioObjectID = 0
        for _ in 0..<40 {
            for o in CAProp.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
                let pid: pid_t = CAProp.get(o, kAudioProcessPropertyPID, pid_t(0)) ?? 0
                let run: UInt32 = CAProp.get(o, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0
                if pid == p.processIdentifier && run != 0 { object = o }
            }
            if object != 0 { break }
            usleep(100_000)
        }
        check(String(localized: "afplay audio process found"), object != 0)
        guard object != 0 else { return finish(reportPath) }
        let def = CAProp.defaultOutput
        let uid = CAProp.string(def, kAudioDevicePropertyDeviceUID) ?? ""
        lines.append(String(localized: "Output: \(CAProp.string(def, kAudioObjectPropertyName) ?? "?") (\(uid))"))

        func measure(_ gain: Float) -> Float? {
            do {
                let r = try AppAudioRoute(key: "test", processObjects: [object], deviceUID: uid, gain: gain, muteOnly: false)
                r.setActive(true)
                check(String(localized: "route works (\(percentText(gain)))"), r.running)
                usleep(400_000)
                _ = r.takePeak()
                usleep(1_000_000)
                let peak = r.takePeak()
                r.teardown()
                return peak
            } catch {
                check("route set up (\(percentText(gain)))", false, "\(error)")
                return nil
            }
        }
        let half = measure(0.5)
        let double = measure(2.0)
        if let half { check("50% level ≈ 0.025", half > 0.018 && half < 0.032, String(format: "%.4f", half)) }
        if let double { check("200% level ≈ 0.1", double > 0.075 && double < 0.12, String(format: "%.4f", double)) }
        if let half, let double, half > 0 { check("ratio ≈ 4", abs(double / half - 4) < 0.6, String(format: "%.2f", double / half)) }
        do {
            let m = try AppAudioRoute(key: "mute", processObjects: [object], deviceUID: uid, gain: 0, muteOnly: true)
            check("mute route set up", m.tapID != 0)
            usleep(300_000)
            m.teardown()
        } catch {
            check("mute route set up", false, "\(error)")
        }
        return finish(reportPath)
    }

    private static func writeTone(to url: URL, seconds: Double, amplitude: Double) {
        let rate = 44_100, frames = Int(Double(rate) * seconds)
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + frames * 4)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(2); u32(UInt32(rate)); u32(UInt32(rate * 4)); u16(4); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(frames * 4))
        for i in 0..<frames {
            let s = Int16(amplitude * 32_767 * sin(2 * .pi * 440 * Double(i) / Double(rate)))
            u16(UInt16(bitPattern: s)); u16(UInt16(bitPattern: s))
        }
        try? d.write(to: url)
    }

    // MARK: Install detective

    static func installs(reportPath: String?) -> Bool {
        lines = []
        failures = 0
        let h = InstallPaths.home
        let c1 = InstallPaths.classify("/Applications/Foo.app/Contents/MacOS/Foo")
        check(String(localized: "app bundle is a single item"), c1.key == "/Applications/Foo.app" && c1.category == .app, c1.key)
        let c2 = InstallPaths.classify("/Applications/Adobe Foo/Foo.app/Contents/Info.plist")
        check(String(localized: "app in a folder"), c2.key == "/Applications/Adobe Foo/Foo.app", c2.key)
        let c3 = InstallPaths.classify(h + "/Library/Application Support/Foo/cache/a.db")
        check(String(localized: "support folder"), c3.key == h + "/Library/Application Support/Foo" && c3.category == .support, c3.key)
        let c4 = InstallPaths.classify("/Library/LaunchDaemons/com.foo.helper.plist")
        check("background service", c4.category == .launchDaemon && c4.category.risk == 2)
        let c5 = InstallPaths.classify("/private/var/db/receipts/com.foo.pkg.bom")
        check(String(localized: "package receipt is a single item"), c5.key == "/private/var/db/receipts/com.foo.pkg" && c5.category == .receipt, c5.key)
        let c6 = InstallPaths.classify("/private/var/folders/ab/xyz/T/foo.tmp")
        check(String(localized: "temporary file"), c6.category == .temp)
        let c7 = InstallPaths.classify(h + "/.zshrc")
        check(String(localized: "shell file"), c7.category == .shell)
        check(String(localized: "path normalization"), InstallPaths.normalize("/System/Volumes/Data/Applications/X.app") == "/Applications/X.app"
              && InstallPaths.normalize("/etc/hosts") == "/private/etc/hosts" && InstallPaths.normalize("/tmp/a") == "/private/tmp/a")
        check(String(localized: "noise is filtered out"), InstallPaths.isNoise(h + "/Library/Caches/com.apple.Safari/x") && InstallPaths.isNoise("/private/var/db/uuidtext/1")
              && !InstallPaths.isNoise("/Applications/Foo.app/x") && !InstallPaths.isNoise(h + "/Library/Application Support/Foo/x"))
        check("sensitive location", InstallPaths.isSensitive("/Library/LaunchAgents/x.plist") && !InstallPaths.isSensitive(h + "/Documents/x"))

        let btm = """
         #1:
                         UUID: 1234
                         Name: Foo Helper
                         Type: login item (0x4)
                   Identifier: com.foo.helper
                          URL: file:///Applications/Foo.app/Contents/Library/LoginItems/Helper.app/
         #2:
                         Name: (null)
                         Type: legacy daemon (0x10010)
                   Identifier: com.bar.daemon
                          URL: file:///Library/LaunchDaemons/com.bar.daemon.plist
         #3:
                         Name: true
                         Type: legacy agent (0x10010)
                   Identifier: 8.io.example.agent
                          URL: /Users/501/Library/LaunchAgents/io.example.agent.plist
        """
        let parsed = InstallDetective.parseBTM(btm)
        check(String(localized: "BTM parsing"), parsed.count == 3 && parsed.values.contains { $0.name == "io.example.agent" } && parsed.values.contains { $0.name == "Foo Helper" && $0.detail.hasPrefix("login item") }
              && parsed.values.contains { $0.name == "com.bar.daemon" }, parsed.values.map(\.name).joined(separator: ", "))

        // A made-up install: a support folder and a preferences file appear between the two listings.
        let tag = "WTDetectiveTest-" + String(UUID().uuidString.prefix(6))
        let support = h + "/Library/Application Support/" + tag
        let pref = h + "/Library/Preferences/io.watchtower.\(tag).plist"
        let before = InstallPaths.snapshot()
        let start = Date()
        var r = InstallReport(title: "Test", trigger: .manual, started: start)
        try? FileManager.default.createDirectory(atPath: support + "/data", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: support + "/data/blob.bin", contents: Data(count: 300_000))
        FileManager.default.createFile(atPath: pref, contents: Data("<plist/>".utf8))
        r.items.append(InstallItem(path: support, category: .support, status: .created, touches: 3, processes: ["Test"], firstSeen: start, lastSeen: start))
        r.ended = Date()
        let done = InstallDetective.finalize(r, before: before, shellBefore: [:])
        let sup = done.items.first { $0.path == support }
        let pr = done.items.first { $0.path == pref }
        check(String(localized: "item in the live recording counts as added"), sup?.status == .created, sup.map { "\($0.status)" } ?? String(localized: "none"))
        check(String(localized: "size measured"), (sup?.size ?? 0) >= 300_000, Fmt.bytes(sup?.size ?? 0))
        check(String(localized: "before/after comparison found the missed one"), pr?.status == .created && pr?.category == .preferences, pr.map { "\($0.status)" } ?? String(localized: "none"))
        check(String(localized: "in the removable list"), done.removableItems.contains { $0.path == support } && done.removableItems.contains { $0.path == pref })
        try? FileManager.default.removeItem(atPath: support)
        try? FileManager.default.removeItem(atPath: pref)
        let enc = (try? JSONEncoder().encode(done)).flatMap { try? JSONDecoder().decode(InstallReport.self, from: $0) }
        check(String(localized: "report can be saved and read"), enc?.items.count == done.items.count)
        return finish(reportPath)
    }

    private static func finish(_ path: String?) -> Bool {
        lines.append(failures == 0 ? String(localized: "OK") : String(localized: "\(failures) FAILED"))
        let text = lines.joined(separator: "\n") + "\n"
        if let path { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
        print(text, terminator: "")
        return failures == 0
    }
}
