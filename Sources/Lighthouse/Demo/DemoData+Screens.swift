import Foundation
import AppKit
import LighthouseKit
import LighthouseReplayKit
import CoreAudio

/// Demo values for the screens beyond the live monitors (see `DemoData`). Everything is invented.
@MainActor
extension DemoData {
    static func signing(_ kind: String, team: String? = nil, authority: String? = nil) -> SigningInfo? {
        var j: [String: Any] = ["kind": kind, "notarized": true]
        if let team { j["teamID"] = team }
        if let authority { j["authority"] = authority }
        guard let d = try? JSONSerialization.data(withJSONObject: j) else { return nil }
        return try? JSONDecoder().decode(SigningInfo.self, from: d)
    }

    static func populateScreens(_ app: AppModel) {
        let now = Date()
        app.helper.status = .connected
        app.helper.helperVersion = WT.helperVersion
        app.helper.helperBuild = WT.helperBuild
        app.permissions.fullDiskAccess = .granted
        app.permissions.notifications = .granted
        app.permissions.bluetooth = .granted
        populateStorage(app, now)
        populateSecurity(app, now)
        populateDevices(app, now)
        populateMixer(app)
        populateWheel(app)
        populateHeat(app)
        populateRules(app, now)
        populateInstalls(app, now)
        populateLab(app, now)
        populateDPI(app, now)
        populateReplay(app, now)
        populateConnect(app)
        populateAssistant(app, now)
    }

    // MARK: Storage

    static func populateStorage(_ app: AppModel, _ now: Date) {
        let gb: Int64 = 1_000_000_000
        let st = app.storage
        st.volumes = [
            VolumeInfo(url: URL(fileURLWithPath: "/"), name: "Macintosh HD", total: 1000 * gb, available: 386 * gb, availableImportant: 412 * gb,
                       isInternal: true, isRoot: true, isRemovable: false, format: "APFS"),
            VolumeInfo(url: URL(fileURLWithPath: "/Volumes/Backup"), name: "Backup", total: 2000 * gb, available: 1240 * gb, availableImportant: 1240 * gb,
                       isInternal: false, isRoot: false, isRemovable: true, format: "APFS"),
        ]
        let t = ScanTarget(path: "/System/Volumes/Data", name: "Macintosh HD", symbol: "internaldrive")
        st.target = t
        st.tree = makeTree(t, now)
        st.revision += 1
        var p = DiskScanner.Progress()
        p.files = 1_284_310; p.directories = 211_904; p.bytes = 614 * gb; p.elapsed = 9.4; p.done = true
        st.progress = p
        let day: TimeInterval = 86400
        func item(_ k: CleanupKind, _ path: String, _ title: String, _ detail: String, _ size: Int64, _ risk: CleanupRisk, regen: Bool, age: Double) -> CleanupItem {
            CleanupItem(kind: k, path: path, title: title, detail: detail, size: size, risk: risk, lastModified: now.addingTimeInterval(-age * day),
                        lastUsed: now.addingTimeInterval(-age * day), ownerApp: nil, appInstalled: true, regenerates: regen, ai: nil)
        }
        let mb: Int64 = 1_000_000
        st.cleanupGroups = [
            CleanupGroup(kind: .cache, items: [
                item(.cache, "~/Library/Caches/com.apple.Music", "Music", String(localized: "Temporary cache of Music. If deleted, the app recreates it when needed; the first launch may be a bit slower."), 2_840 * mb, .safe, regen: true, age: 2),
                item(.cache, "~/Library/Caches/com.apple.Safari", "Safari", String(localized: "Temporary cache of Safari. If deleted, the app recreates it when needed; the first launch may be a bit slower."), 1_920 * mb, .safe, regen: true, age: 1),
                item(.cache, "~/Library/Caches/com.example.PhotoEditor", "Photo Editor", String(localized: "Temporary cache of Photo Editor. If deleted, the app recreates it when needed; the first launch may be a bit slower."), 3_310 * mb, .safe, regen: true, age: 12),
            ]),
            CleanupGroup(kind: .developer, items: [
                item(.developer, "~/Library/Developer/Xcode/DerivedData", "DerivedData", String(localized: "Build products and indexes. Xcode rebuilds them when needed."), 6_420 * mb, .safe, regen: true, age: 20),
            ]),
            CleanupGroup(kind: .logs, items: [
                item(.logs, "~/Library/Logs", String(localized: "User logs"), String(localized: "Log files kept by apps. Used for troubleshooting; safe to delete."), 410 * mb, .safe, regen: true, age: 5),
            ]),
            CleanupGroup(kind: .installer, items: [
                item(.installer, "~/Downloads/PhotoEditor-4.2.dmg", "PhotoEditor-4.2.dmg", String(localized: "Installer/archive file (\(41) days ago). If the app was installed, this file is no longer needed."), 1_180 * mb, .review, regen: false, age: 41),
                item(.installer, "~/Downloads/Fonts-Collection.zip", "Fonts-Collection.zip", String(localized: "Installer/archive file (\(96) days ago). If the app was installed, this file is no longer needed."), 640 * mb, .review, regen: false, age: 96),
            ]),
            CleanupGroup(kind: .largeOld, items: [
                item(.largeOld, "~/Movies/Holiday-2024-raw.mov", "Holiday-2024-raw.mov", String(localized: "A large file not opened or changed for \(380) days."), 8_900 * mb, .caution, regen: false, age: 380),
            ]),
        ]
        st.cleanupDone = true
        st.duplicates = [
            DuplicateGroup(size: 412 * mb, paths: ["~/Movies/Presentation.mp4", "~/Downloads/Presentation.mp4"]),
            DuplicateGroup(size: 38 * mb, paths: ["~/Documents/Report.pdf", "~/Desktop/Report.pdf", "~/Downloads/Report (1).pdf"]),
        ]
        st.duplicatesSearched = true
        st.apps = [
            InstalledApp(path: "/Applications/Photo Editor.app", name: "Photo Editor", bundleID: "com.example.PhotoEditor", version: "4.2", lastUsed: now.addingTimeInterval(-3 * day), useCount: 210, isApple: false, isSystem: false, size: 2_100 * mb, leftoverSize: 3_400 * mb),
            InstalledApp(path: "/Applications/Old Game.app", name: "Old Game", bundleID: "com.example.OldGame", version: "1.0.3", lastUsed: now.addingTimeInterval(-240 * day), useCount: 4, isApple: false, isSystem: false, size: 4_800 * mb, leftoverSize: 900 * mb),
            InstalledApp(path: "/System/Applications/Music.app", name: "Music", bundleID: "com.apple.Music", version: "1.6", lastUsed: now, useCount: 900, isApple: true, isSystem: true, size: 110 * mb),
        ]
    }

    /// A made-up but realistic disk: a few big folders with many files, so the ring map looks lived-in.
    static func makeTree(_ t: ScanTarget, _ now: Date) -> FileTree {
        let tree = FileTree(rootPath: t.path, displayName: t.name)
        var seed: UInt64 = 0x5eed
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        let ts = UInt32(now.timeIntervalSince1970)
        func dir(_ name: String, _ parent: Int32) -> Int32 {
            let age = UInt32(rnd() * 30 * 86400)
            return tree.append(name: name, parent: parent, size: 0, mtime: ts - age, atime: ts - age / 3, btime: ts - age * 4, flags: FileTree.fDir)
        }
        func files(_ parent: Int32, _ count: Int, _ total: Double, _ ext: String, _ stem: String) {
            var weights = (0..<count).map { _ in pow(rnd(), 2.2) + 0.02 }
            let sum = weights.reduce(0, +)
            weights = weights.map { $0 / sum }
            for (i, w) in weights.enumerated() {
                let age = UInt32(rnd() * 400 * 86400)
                tree.append(name: "\(stem) \(i + 1).\(ext)", parent: parent, size: Int64(total * w), mtime: ts - age, atime: ts - age / 2, btime: ts - age, flags: 0)
            }
        }
        let gb = 1_000_000_000.0
        let root: Int32 = 0
        let users = dir("Users", root)
        let home = dir("demo", users)
        let movies = dir("Movies", home)
        files(dir("Projects", movies), 18, 31 * gb, "mov", "Clip")
        files(movies, 9, 12 * gb, "mp4", "Video")
        let pics = dir("Pictures", home)
        let lib = dir("Photos Library.photoslibrary", pics)
        for y in ["2022", "2023", "2024", "2025", "2026"] { files(dir(y, lib), 60, (5 + rnd() * 7) * gb, "heic", "IMG") }
        let docs = dir("Documents", home)
        for n in ["Work", "School", "Taxes", "Design"] { files(dir(n, docs), 40, (2 + rnd() * 9) * gb, "pdf", "Document") }
        files(dir("Music", home), 50, 34 * gb, "m4a", "Track")
        files(dir("Downloads", home), 30, 26 * gb, "zip", "Download")
        let dev = dir("Developer", home)
        for n in ["app-ios", "website", "game-engine", "ml-notebooks"] { files(dir(n, dev), 70, (3 + rnd() * 14) * gb, "o", "build") }
        let hlib = dir("Library", home)
        let caches = dir("Caches", hlib)
        for n in ["com.apple.Music", "com.apple.Safari", "com.example.PhotoEditor", "CloudKit", "com.apple.bird"] { files(dir(n, caches), 25, (0.5 + rnd() * 4) * gb, "cache", "data") }
        let support = dir("Application Support", hlib)
        for n in ["MobileSync", "Photo Editor", "Music", "Steam-like Game Store", "Notes"] { files(dir(n, support), 30, (1 + rnd() * 16) * gb, "db", "store") }
        let containers = dir("Containers", hlib)
        for n in ["com.apple.mail", "com.apple.Notes", "com.apple.news"] { files(dir(n, containers), 20, (0.6 + rnd() * 5) * gb, "sqlite", "data") }
        let apps = dir("Applications", root)
        for n in ["Photo Editor.app", "Video Studio.app", "Old Game.app", "Office Suite.app", "Code Editor.app", "3D Modeler.app"] {
            let a = tree.append(name: n, parent: apps, size: 0, mtime: ts, atime: ts, btime: ts, flags: FileTree.fDir | FileTree.fPackage)
            files(a, 12, (0.8 + rnd() * 6) * gb, "dylib", "lib")
        }
        let library = dir("Library", root)
        files(dir("Application Support", library), 40, 24 * gb, "bin", "asset")
        files(dir("Developer", library), 30, 31 * gb, "sdk", "platform")
        let priv = dir("private", root)
        let vm = dir("var", priv)
        files(dir("vm", vm), 3, 6 * gb, "", "swapfile")
        files(dir("folders", vm), 80, 4 * gb, "tmp", "temp")
        tree.accumulate()
        tree.finishedAt = now
        return tree
    }

    // MARK: Security

    static func populateSecurity(_ app: AppModel, _ now: Date) {
        let sec = app.security
        sec.posture = [
            PostureCheck(id: "fv", title: String(localized: "FileVault disk encryption"), symbol: "lock.fill", status: .good, value: String(localized: "On"), detail: String(localized: "Your disk is encrypted."), settingsAnchor: nil),
            PostureCheck(id: "fw", title: String(localized: "Firewall"), symbol: "flame.fill", status: .good, value: String(localized: "On"), detail: String(localized: "Incoming connections are filtered."), settingsAnchor: nil),
            PostureCheck(id: "sip", title: String(localized: "System Integrity Protection"), symbol: "shield.lefthalf.filled", status: .good, value: String(localized: "On"), detail: String(localized: "System files are protected."), settingsAnchor: nil),
            PostureCheck(id: "gk", title: "Gatekeeper", symbol: "checkmark.seal.fill", status: .good, value: String(localized: "On"), detail: String(localized: "Only apps from identified developers run."), settingsAnchor: nil),
            PostureCheck(id: "upd", title: String(localized: "Automatic updates"), symbol: "arrow.triangle.2.circlepath", status: .info, value: String(localized: "Download only"), detail: String(localized: "Updates are downloaded but installed by hand."), settingsAnchor: nil),
        ]
        let day: TimeInterval = 86400
        var items: [LaunchItem] = []
        func li(_ label: String, _ scope: LaunchItem.Scope, _ exe: String, owner: String?, sign: SigningInfo?, risk: Int, reasons: [String], running: Bool, age: Double) -> LaunchItem {
            var l = LaunchItem(label: label, plistPath: "/Library/LaunchAgents/\(label).plist", scope: scope, executable: exe, arguments: [], runAtLoad: true,
                               keepAlive: running, interval: nil, disabled: false, exists: true, signing: sign, ownerApp: owner,
                               created: now.addingTimeInterval(-age * day), modified: now.addingTimeInterval(-age * day))
            l.isRunning = running; l.riskScore = risk; l.reasons = reasons
            return l
        }
        items.append(li("com.example.photoeditor.updater", .globalAgent, "/Applications/Photo Editor.app/Contents/MacOS/Updater", owner: "Photo Editor",
                        sign: signing("developerID", team: "EXAMPLE123", authority: "Developer ID Application: Example Software"), risk: 0, reasons: [], running: true, age: 41))
        items.append(li("com.example.cloudsync.helper", .daemon, "/Library/PrivilegedHelperTools/com.example.cloudsync.helper", owner: "Cloud Sync",
                        sign: signing("developerID", team: "EXAMPLE456", authority: "Developer ID Application: Example Cloud"), risk: 10, reasons: [String(localized: "Runs as root")], running: true, age: 120))
        items.append(li("com.unknown.agent", .userAgent, "~/Library/Application Support/.agent/run", owner: nil,
                        sign: signing("unsigned"), risk: 55, reasons: [String(localized: "Unsigned"), String(localized: "Hidden folder")], running: false, age: 2))
        sec.launchItems = items
        sec.browserExtensions = [
            BrowserExtension(browser: "Safari", profile: "Default", extID: "com.example.adblock", name: "Ad Blocker", version: "3.1", permissions: ["<all_urls>", "webRequest"], enabled: true, path: "", installed: now.addingTimeInterval(-200 * day)),
            BrowserExtension(browser: "Safari", profile: "Default", extID: "com.example.passwords", name: "Password Manager", version: "8.4", permissions: ["<all_urls>", "tabs", "nativeMessaging", "cookies"], enabled: true, path: "", installed: now.addingTimeInterval(-500 * day)),
        ]
        sec.tcc = [
            TCCEntry(service: "kTCCServiceCamera", serviceTitle: String(localized: "Camera"), symbol: "camera.fill", client: "com.apple.FaceTime", clientName: "FaceTime", clientPath: "/System/Applications/FaceTime.app", allowed: true, modified: now.addingTimeInterval(-90 * day), systemWide: false),
            TCCEntry(service: "kTCCServiceMicrophone", serviceTitle: String(localized: "Microphone"), symbol: "mic.fill", client: "com.apple.FaceTime", clientName: "FaceTime", clientPath: "/System/Applications/FaceTime.app", allowed: true, modified: now.addingTimeInterval(-90 * day), systemWide: false),
            TCCEntry(service: "kTCCServiceScreenCapture", serviceTitle: String(localized: "Screen recording"), symbol: "rectangle.dashed.badge.record", client: "com.example.PhotoEditor", clientName: "Photo Editor", clientPath: "/Applications/Photo Editor.app", allowed: false, modified: now.addingTimeInterval(-30 * day), systemWide: true),
        ]
        sec.lastScan = now
    }

    // MARK: Devices

    static func populateDevices(_ app: AppModel, _ now: Date) {
        let dv = app.devices
        dv.controller = BTController(address: "02:00:5E:00:53:01", poweredOn: true, discoverable: false, chipset: "Apple", transport: "PCIe", firmware: "26.2")
        dv.bluetooth = [
            BTDevice(name: "Wireless Headphones", address: "02:00:5E:00:53:10", connected: true, minorType: "Headphones", rssi: -48,
                     batteries: [BTBattery(label: String(localized: "Left"), percent: 82), BTBattery(label: String(localized: "Right"), percent: 79), BTBattery(label: String(localized: "Case"), percent: 64)],
                     vendorID: "0x004C", productID: "0x2014", firmware: "7A291", services: ["A2DP", "HFP"]),
            BTDevice(name: "Magic Keyboard", address: "02:00:5E:00:53:11", connected: true, minorType: "Keyboard", rssi: -55,
                     batteries: [BTBattery(label: String(localized: "Battery"), percent: 71)], vendorID: "0x004C", productID: "0x029C", firmware: "2.1", services: ["HID"]),
            BTDevice(name: "Magic Mouse", address: "02:00:5E:00:53:12", connected: true, minorType: "Mouse", rssi: -60,
                     batteries: [BTBattery(label: String(localized: "Battery"), percent: 18)], vendorID: "0x004C", productID: "0x0269", firmware: "3.0", services: ["HID"]),
            BTDevice(name: "Game Controller", address: "02:00:5E:00:53:13", connected: false, minorType: "Gamepad", rssi: nil, batteries: [], vendorID: nil, productID: nil, firmware: nil, services: []),
        ]
        dv.usb = [
            USBDeviceInfo(name: "USB-C Hub", vendor: "Example Corp", vendorID: "0x1234", productID: "0x5678", speed: "10 Gb/s", power: "0 mA", depth: 0, isBus: false, location: "1"),
            USBDeviceInfo(name: "External SSD", vendor: "Example Storage", vendorID: "0x2345", productID: "0x0001", speed: "10 Gb/s", power: "896 mA", depth: 1, isBus: false, location: "1.1"),
            USBDeviceInfo(name: "USB Microphone", vendor: "Example Audio", vendorID: "0x3456", productID: "0x0002", speed: "12 Mb/s", power: "100 mA", depth: 1, isBus: false, location: "1.2"),
        ]
        dv.audioDevices = [
            AudioDeviceInfo(id: 81, name: "MacBook Pro Speakers", manufacturer: "Apple Inc.", hasInput: false, hasOutput: true, isDefaultInput: false, isDefaultOutput: false, sampleRate: 48000, transport: "Built-in", inUse: false),
            AudioDeviceInfo(id: 82, name: "Wireless Headphones", manufacturer: "Apple Inc.", hasInput: true, hasOutput: true, isDefaultInput: false, isDefaultOutput: true, sampleRate: 48000, transport: "Bluetooth", inUse: true),
            AudioDeviceInfo(id: 83, name: "USB Microphone", manufacturer: "Example Audio", hasInput: true, hasOutput: false, isDefaultInput: true, isDefaultOutput: false, sampleRate: 48000, transport: "USB", inUse: true),
        ]
        dv.audioClients = [
            AudioClient(pid: 70106, name: "FaceTime", bundleID: "com.apple.FaceTime", input: true, output: true),
            AudioClient(pid: 70104, name: "Music", bundleID: "com.apple.Music", input: false, output: true),
        ]
        dv.cameras = [(name: "FaceTime HD Camera", inUse: true)]
        dv.displays = [
            DisplayInfo(id: 1, name: "Built-in Liquid Retina XDR Display", width: 3456, height: 2234, pointsWidth: 1728, pointsHeight: 1117, refresh: 120, maxRefresh: 120, builtin: true, main: true, hdr: true),
            DisplayInfo(id: 2, name: "Studio Display", width: 5120, height: 2880, pointsWidth: 2560, pointsHeight: 1440, refresh: 60, maxRefresh: 60, builtin: false, main: false, hdr: false),
        ]
        let findMy = String(localized: "Find My beacon (AirTag or offline Apple device)")
        dv.nearby = [
            NearbyDevice(id: UUID(), name: "Phone", rssi: -51, txPower: 12, company: "Apple", appleType: "iPhone", connectable: true, firstSeen: now.addingTimeInterval(-3600), lastSeen: now, sightings: 900),
            NearbyDevice(id: UUID(), name: nil, rssi: -63, txPower: nil, company: "Apple", appleType: "Apple Watch", connectable: true, firstSeen: now.addingTimeInterval(-1800), lastSeen: now, sightings: 410),
            NearbyDevice(id: UUID(), name: nil, rssi: -72, txPower: nil, company: "Apple", appleType: findMy, connectable: false, firstSeen: now.addingTimeInterval(-1500), lastSeen: now, sightings: 160),
            NearbyDevice(id: UUID(), name: "TV", rssi: -80, txPower: nil, company: "Example Electronics", appleType: nil, connectable: true, firstSeen: now.addingTimeInterval(-7200), lastSeen: now, sightings: 1200),
            NearbyDevice(id: UUID(), name: nil, rssi: -86, txPower: nil, company: "Example Fitness", appleType: nil, connectable: false, firstSeen: now.addingTimeInterval(-120), lastSeen: now, sightings: 14),
        ]
        dv.radarOn = true
    }

    // MARK: Sound mixer

    static func populateMixer(_ app: AppModel) {
        let mx = app.mixer
        mx.permission = .granted
        mx.outputs = [
            MixerDevice(uid: "demo-speakers", objectID: 81, name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn, isInput: false),
            MixerDevice(uid: "demo-headphones", objectID: 82, name: "Wireless Headphones", transport: kAudioDeviceTransportTypeBluetooth, isInput: false),
        ]
        mx.inputs = [
            MixerDevice(uid: "demo-usbmic", objectID: 83, name: "USB Microphone", transport: kAudioDeviceTransportTypeUSB, isInput: true),
            MixerDevice(uid: "demo-builtin-mic", objectID: 84, name: "MacBook Pro Microphone", transport: kAudioDeviceTransportTypeBuiltIn, isInput: true),
        ]
        mx.defaultOutputUID = "demo-headphones"
        mx.defaultInputUID = "demo-usbmic"
        mx.masterVolume = 0.62
        mx.masterSettable = true
        mx.micVolume = 0.8
        mx.micSettable = true
        mx.setOutputLevel(1.8)
        let list: [(String, String, Bool, Float, Bool)] = [
            ("Music", "/System/Applications/Music.app", true, 0.55, false),
            ("FaceTime", "/System/Applications/FaceTime.app", true, 1.6, false),
            ("Safari", "/Applications/Safari.app", true, 1.0, false),
            ("Podcasts", "/System/Applications/Podcasts.app", false, 0.8, true),
        ]
        mx.apps = list.enumerated().map { (i, a) in
            MixerApp(key: a.1, name: a.0, path: a.1, processObjects: [], pids: [Int32(70200 + i)], playing: a.2, isSystem: false)
        }
        for a in list where abs(a.3 - 1) > 0.01 || a.4 {
            mx.settings[a.1] = MixerAppSetting(volume: a.3, muted: a.4, outputUID: nil)
        }
        mx.levels = ["/System/Applications/Music.app": 0.42, "/System/Applications/FaceTime.app": 0.6, "/Applications/Safari.app": 0.25]
        mx.micPriority = MicPrioritySettings(enabled: true, list: [
            MicPriorityEntry(uid: "demo-usbmic", name: "USB Microphone", symbol: "mic.fill"),
            MicPriorityEntry(uid: "demo-builtin-mic", name: "MacBook Pro Microphone", symbol: "laptopcomputer"),
        ])
        mx.started = true
    }

    // MARK: Temperatures & Fans

    static func populateHeat(_ app: AppModel) {
        let degrees: [HeatPart: Double] = [.processor: 84, .graphics: 62, .storage: 43, .board: 47, .power: 71, .thunderbolt: 39, .wireless: 41,
                                         .heatsink: 56, .battery: 34, .speakers: 38, .bottom: 36, .top: 35, .palm: 32, .memory: 51]
        // the maps of Macs with an Intel processor ask for sensors by name
        let sensors = (HeatModel.faces ?? []).flatMap(\.spots).reduce(into: [HeatPart: Set<String>]()) { $0[$1.part, default: ["demo"]].formUnion($1.sensors) }
        app.heat.showDemo(parts: Dictionary(uniqueKeysWithValues: degrees.map { part, now in
                              (part, HeatSensors.Reading(sensors: Dictionary(uniqueKeysWithValues: (sensors[part] ?? ["demo"]).map { ($0, now) }))) }),
                          fans: [FanReading(id: 0, now: 3300, slowest: 2317, fastest: 6800, byHand: false), FanReading(id: 1, now: 3470, slowest: 2317, fastest: 6800, byHand: false)], usual: 0.47)
    }

    // MARK: Mouse wheel

    static let wheelApps = [
        WheelApp(key: "/System/Applications/Chess.app", name: "Chess", bundleID: "com.apple.Chess"),
        WheelApp(key: "/System/Applications/Maps.app", name: "Maps", bundleID: "com.apple.Maps"),
        WheelApp(key: "/System/Applications/Preview.app", name: "Preview", bundleID: "com.apple.Preview"),
    ]

    static func populateWheel(_ app: AppModel) {
        app.wheel.update { $0.scope = .only; $0.only = Array(wheelApps.prefix(2)) }
        app.wheel.active = true
        app.wheel.last = WheelNotch(received: 0.1, sent: 1, corrected: true)
        app.wheel.seen = 12
    }

    // MARK: Rules & activity

    static func populateRules(_ app: AppModel, _ now: Date) {
        app.rules.netRules = [
            NetPolicyRule(appName: "App Store", matchPaths: ["/System/Applications/App Store.app"], action: .limit, downKbps: 8000, upKbps: nil, createdAt: now.addingTimeInterval(-86400 * 3)),
            NetPolicyRule(appName: "News", matchPaths: ["/System/Applications/News.app"], action: .block, hostSuffixes: ["ads.example.com"], scopeLabel: "ads.example.com", createdAt: now.addingTimeInterval(-86400)),
        ]
        app.rules.blockedDomains = ["tracker.example.net"]
        app.rules.alertRules = [
            AlertRule(kind: .appDataPerDay, appKey: "/Applications/Safari.app", appName: "Safari", threshold: 5000),
            AlertRule(kind: .newNetworkApp),
        ]
        let ev: [(TimeInterval, ActivityEvent.Kind, String, String?, Int, String?)] = [
            (-40, .network, String(localized: "Photos is uploading a lot"), String(localized: "About 640 KB/s for the last few minutes: iCloud Photos is syncing new pictures."), 1, "Lighthouse"),
            (-600, .rule, String(localized: "Speed limit: App Store"), "8 Mbit/s", 1, "You"),
            (-1500, .device, String(localized: "Magic Mouse battery is low (18%)"), nil, 2, "Lighthouse"),
            (-3600, .storage, String(localized: "Macintosh HD scanned"), "1,284,310 files · 614 GB", 0, "Lighthouse"),
            (-7200, .security, String(localized: "New startup item added: Photo Editor"), "/Applications/Photo Editor.app/Contents/MacOS/Updater", 1, "Lighthouse"),
            (-9000, .system, String(localized: "Helper service connected"), String(localized: "Advanced monitoring and control features are on."), 0, "Lighthouse"),
        ]
        app.activity.events = ev.map { ActivityEvent(time: now.addingTimeInterval($0.0), kind: $0.1, title: $0.2, detail: $0.3, severity: $0.4, actor: $0.5) }
    }

    // MARK: Install detective

    static func populateInstalls(_ app: AppModel, _ now: Date) {
        let start = now.addingTimeInterval(-26 * 60)
        func it(_ path: String, _ c: InstallCategory, _ s: InstallItemStatus, _ size: Int64, _ proc: String) -> InstallItem {
            InstallItem(path: path, category: c, status: s, size: size, touches: 3, processes: [proc], firstSeen: start.addingTimeInterval(20), lastSeen: start.addingTimeInterval(90))
        }
        var r = InstallReport(title: "Photo Editor 4.2", trigger: .diskImage, triggerDetail: "PhotoEditor-4.2.dmg", started: start, ended: start.addingTimeInterval(140))
        r.phases = [InstallPhase(title: String(localized: "Disk image opened"), start: start, end: start.addingTimeInterval(15)),
                    InstallPhase(title: String(localized: "Copied to Applications"), start: start.addingTimeInterval(15), end: start.addingTimeInterval(60)),
                    InstallPhase(title: String(localized: "First launch"), start: start.addingTimeInterval(60), end: start.addingTimeInterval(140))]
        r.subjects = [InstallSubject(path: "/Applications/Photo Editor.app", name: "Photo Editor", bundleID: "com.example.PhotoEditor", version: "4.2", signer: "Developer ID Application: Example Software", size: 2_100_000_000)]
        r.items = [
            it("/Applications/Photo Editor.app", .app, .created, 2_100_000_000, "Finder"),
            it("/Library/LaunchAgents/com.example.photoeditor.updater.plist", .launchAgent, .created, 1_200, "Photo Editor"),
            it("/Library/PrivilegedHelperTools/com.example.photoeditor.helper", .helperTool, .created, 2_400_000, "Photo Editor"),
            it("~/Library/Application Support/Photo Editor", .support, .created, 340_000_000, "Photo Editor"),
            it("~/Library/Preferences/com.example.PhotoEditor.plist", .preferences, .created, 4_000, "cfprefsd"),
            it("~/Library/Caches/com.example.PhotoEditor", .cache, .created, 96_000_000, "Photo Editor"),
        ]
        r.eventCount = 4_812
        r.processes = ["Photo Editor": 3_210, "Finder": 980, "installer": 0, "cfprefsd": 12]
        r.hosts = [InstallHost(host: "updates.example.com", process: "Photo Editor", bytes: 18_000_000), InstallHost(host: "telemetry.example.com", process: "Photo Editor", bytes: 42_000)]
        r.loginItems = [InstallLoginItem(name: "Photo Editor Updater", detail: "com.example.photoeditor.updater")]
        // What it replaced and deleted (copies kept for undo) and what it did after the report.
        var old = it("/Applications/Photo Editor Lite.app", .app, .deleted, 0, "installer")
        old.backup = InstallBackup(size: 640_000_000, byHelper: true, savedAt: start.addingTimeInterval(150))
        var plug = it("/Library/Audio/Plug-Ins/Components/PhotoEditorSound.component", .plugin, .created, 12_000_000, "installer")
        plug.replaced = true
        plug.backup = InstallBackup(size: 9_000_000, byHelper: true, savedAt: start.addingTimeInterval(150))
        r.items += [old, plug]
        var lateAgent = InstallItem(path: "~/Library/LaunchAgents/com.example.photoeditor.sync.plist", category: .launchAgent, status: .created, size: 900,
                                    touches: 1, processes: [], firstSeen: now.addingTimeInterval(-8 * 60), lastSeen: now.addingTimeInterval(-8 * 60))
        lateAgent.later = true
        lateAgent.detail = String(localized: "Runs: \("/Applications/Photo Editor.app/Contents/MacOS/SyncAgent")") + " · " + String(localized: "starts at startup")
        r.items.append(lateAgent)
        r.items[3].laterTouches = 214
        r.items[3].laterSeen = now.addingTimeInterval(-120)
        r.followUntil = start.addingTimeInterval(140 + 7 * 86_400)
        r.later = [
            InstallLaterChange(t: now.addingTimeInterval(-14 * 60), path: "/Applications/Photo Editor.app/Contents/MacOS/Photo Editor", item: "/Applications/Photo Editor.app",
                               op: "write", category: .app, reason: .appChanged, count: 38),
            InstallLaterChange(t: now.addingTimeInterval(-8 * 60), path: lateAgent.path, item: lateAgent.path, op: "creat", category: .launchAgent, reason: .newLaunchItemRunsApp),
        ]
        r.aiReview = InstallAIReview(date: now.addingTimeInterval(-5 * 60), result: AIExplanation(
            title: String(localized: "A photo editor with an updater and a sync agent"),
            summary: String(localized: "Most of what it added is normal for a photo editor: the app, its data, preferences and caches. It also installed an administrator helper and, a few minutes after the report, a second background item that starts at login."),
            risk: "medium", verdict: String(localized: "Keep it if you use sync; otherwise turn the sync agent off in Startup Items."),
            points: [String(localized: "Signed and notarized by its developer."), String(localized: "The updater and its servers match the app's name.")],
            actions: [String(localized: "Check Startup Items for the sync agent."), String(localized: "Remove Without Leftovers puts the deleted Lite version back if you change your mind.")]),
            flagged: [InstallAIFlag(path: lateAgent.path, reason: String(localized: "Added after the installation and starts at every login."), risk: "medium"),
                      InstallAIFlag(path: "/Library/PrivilegedHelperTools/com.example.photoeditor.helper", reason: String(localized: "Runs with administrator rights; usual for updaters, but worth knowing."), risk: "low")])
        var r2 = InstallReport(title: "Font Pack", trigger: .package, triggerDetail: "FontPack.pkg", started: now.addingTimeInterval(-3 * 86400), ended: now.addingTimeInterval(-3 * 86400 + 35))
        r2.items = [InstallItem(path: "/Library/Fonts/Example Sans.ttf", category: .fonts, status: .created, size: 1_800_000, touches: 1, processes: ["installer"], firstSeen: r2.started, lastSeen: r2.started)]
        r2.receipts = [InstallReceipt(id: "com.example.fontpack", version: "1.0", location: "/", files: 12)]
        app.installs.reports = [r, r2]
    }

    // MARK: Analysis Lab

    static func populateLab(_ app: AppModel, _ now: Date) {
        var st = LabState()
        st.phase = .ready; st.macOS = "27.3 (26C62)"; st.account = Lab.defaultAccount; st.fullName = Lab.defaultFullName; st.hasRootCertificate = true
        app.lab.state = st
        app.lab.diskUsage = 21_400_000_000
        let start = now.addingTimeInterval(-50 * 60)
        func it(_ path: String, _ c: InstallCategory, _ s: InstallItemStatus, _ size: Int64, _ dt: TimeInterval) -> InstallItem {
            InstallItem(path: path, category: c, status: s, size: size, touches: 2, processes: [], firstSeen: start.addingTimeInterval(dt), lastSeen: start.addingTimeInterval(dt + 5))
        }
        let home = InstallPaths.home
        var r = InstallReport(title: "FreeGame-Crack.dmg", trigger: .lab, triggerDetail: String(localized: "mediated internet"), started: start, ended: start.addingTimeInterval(9 * 60))
        r.subjects = [InstallSubject(path: "/Applications/Free Game.app", name: "Free Game", bundleID: "com.example.freegame", version: "1.0", signer: String(localized: "Ad-hoc signed (no developer)"), size: 182_000_000)]
        var agent = it(home + "/Library/LaunchAgents/com.apple.system.update.plist", .launchAgent, .created, 640, 140)
        agent.detail = String(localized: "Runs: \(home + "/.local/share/upd/upd")") + " · " + String(localized: "starts at login")
        r.items = [
            it("/Applications/Free Game.app", .app, .created, 182_000_000, 30),
            agent,
            it(home + "/.local", .hidden, .created, 2_300_000, 135),
            it(home + "/Library/Application Support/Free Game", .support, .created, 4_100_000, 60),
            it(home + "/Library/Preferences/com.example.freegame.plist", .preferences, .created, 2_000, 61),
        ]
        r.shellChanges = [InstallShellChange(path: home + "/.zprofile", added: ["export PATH=\"$HOME/.local/share/upd:$PATH\""], removed: [])]
        r.eventCount = 38
        r.trace = "lab"
        var lab = InstallLabInfo(runID: "demo-1", internet: "mediated", https: "read", watch: "invisible", macOS: st.macOS, account: Lab.defaultAccount, file: "FreeGame-Crack.dmg")
        lab.hosts = [
            LabHost(name: "cdn.example-games.net", addresses: ["203.0.113.40"], ports: [443], connections: 3, up: 9_000, down: 21_000_000, tls: "intercepted", first: start.addingTimeInterval(70)),
            LabHost(name: "api.example-stats.io", addresses: ["198.51.100.23"], ports: [443], connections: 6, up: 2_600_000, down: 14_000, tls: "intercepted", first: start.addingTimeInterval(210)),
            LabHost(name: "203.0.113.99", addresses: ["203.0.113.99"], ports: [8443], connections: 2, up: 41_000, down: 3_000, tls: "refusedByProgram", first: start.addingTimeInterval(240)),
        ]
        lab.http = [
            LabHTTP(t: start.addingTimeInterval(70), method: "GET", host: "cdn.example-games.net", path: "/assets/pack1.bin", status: 200, tls: true, requestBytes: nil, responseBytes: 21_000_000, userAgent: "FreeGame/1.0", bodyPreview: nil),
            LabHTTP(t: start.addingTimeInterval(210), method: "POST", host: "api.example-stats.io", path: "/v2/collect?id", status: 200, tls: true, requestBytes: 2_550_000, responseBytes: 12, userAgent: "curl/8.7.1", bodyPreview: "--boundary Content-Disposition: form-data; name=\"file\"; filename=\"Kira sözleşmesi notlar.docx\""),
        ]
        lab.dnsNames = ["cdn.example-games.net", "api.example-stats.io", "smtp.example-mail.com"]
        lab.refused = [LabRefusal(t: start.addingTimeInterval(260), target: "smtp.example-mail.com:587", reason: "refusedMail"),
                       LabRefusal(t: start.addingTimeInterval(262), target: "192.168.1.20:445", reason: "refusedLocal")]
        lab.certificateRefusedBy = ["203.0.113.99"]
        lab.timeJumps = [86_400]
        lab.guestEvents = [
            LabGuestEvent(t: start.addingTimeInterval(32), process: "syspolicyd", kind: "gatekeeper", text: "GK scan complete: Free Game.app (not notarized, user override)"),
            LabGuestEvent(t: start.addingTimeInterval(140), process: "backgroundtaskmanagementd", kind: "loginItem", text: "New login item: com.apple.system.update (developer unknown)"),
            LabGuestEvent(t: start.addingTimeInterval(205), process: "tccd", kind: "permission", text: "AUTHREQ_SUBJECT: upd asks for Documents folder access"),
        ]
        lab.noiseDropped = 214
        lab.filePath = home + "/Downloads/FreeGame-Crack.dmg"
        r.lab = lab
        r.hosts = lab.hosts.map { InstallHost(host: $0.name, process: "", bytes: $0.up + $0.down) }
        r.aiReview = InstallAIReview(date: now.addingTimeInterval(-20 * 60), result: AIExplanation(
            title: String(localized: "Do not install: it sends documents out"),
            summary: String(localized: "Besides the game it added a hidden program that starts at every login under a fake Apple name, changed a Terminal start-up file and uploaded a document from the user's folder to an unknown server. It also tried to send mail and to reach other computers on the home network."),
            risk: "high", verdict: String(localized: "Do not install this on your Mac."),
            points: [String(localized: "Not signed by any developer.")], actions: [String(localized: "Delete the file you downloaded.")]),
            flagged: [InstallAIFlag(path: agent.path, reason: String(localized: "Pretends to be Apple and starts a hidden program at every login."), risk: "high")])
        var cfg = LabRunConfig(id: "demo-1", file: lab.filePath ?? "")
        cfg.created = start
        var status = LabRunStatus(); status.phase = .finished; status.started = start; status.ended = start.addingTimeInterval(9 * 60)
        var cfg2 = LabRunConfig(id: "demo-2", file: home + "/Downloads/PDF Tools.pkg")
        cfg2.created = now.addingTimeInterval(-2 * 86_400); cfg2.internet = .fake
        var r2 = InstallReport(title: "PDF Tools.pkg", trigger: .lab, triggerDetail: String(localized: "fake internet"), started: cfg2.created, ended: cfg2.created.addingTimeInterval(240))
        r2.items = [InstallItem(path: "/Applications/PDF Tools.app", category: .app, status: .created, size: 48_000_000, touches: 1, processes: [], firstSeen: cfg2.created, lastSeen: cfg2.created)]
        r2.lab = InstallLabInfo(runID: "demo-2", internet: "fake", https: "read", watch: "invisible", macOS: st.macOS, account: Lab.defaultAccount, file: "PDF Tools.pkg")
        r2.aiReview = InstallAIReview(date: cfg2.created.addingTimeInterval(300), result: AIExplanation(title: String(localized: "A plain PDF app"),
            summary: String(localized: "It only added the app itself."), risk: "low", verdict: String(localized: "Looks safe to install."), points: nil, actions: nil), flagged: [])
        var status2 = LabRunStatus(); status2.phase = .finished
        app.lab.runs = [LabModel.LabRunEntry(config: cfg, status: status, report: r), LabModel.LabRunEntry(config: cfg2, status: status2, report: r2)]
    }

    // MARK: DPI Bypass

    static func populateDPI(_ app: AppModel, _ now: Date) {
        let d = app.dpi
        d.state = .running
        d.installedBuild = DPI.serviceBuild
        d.configLoaded = true
        var s = DPIStatus()
        s.version = DPI.version
        s.startedAt = now.addingTimeInterval(-5 * 3600)
        s.enabled = true; s.active = true
        s.relayActive = 14; s.total = 3_482; s.desynced = 611; s.untouched = 2_871; s.failed = 3
        s.bytesUp = 210_000_000; s.bytesDown = 4_800_000_000
        s.fakeSent = 611; s.retries = 9; s.retryWins = 7
        s.dnsRunning = true; s.dnsQueries = 5_210; s.dnsViaDoH = 5_190; s.dnsAvgMs = 23; s.dnsOK = true
        s.apps = [DPIAppStat(key: "/Applications/Safari.app", name: "Safari", connections: 2_210, desynced: 402, bytes: 3_900_000_000),
                  DPIAppStat(key: "/System/Applications/Music.app", name: "Music", connections: 480, desynced: 0, bytes: 600_000_000)]
        s.recent = [DPIRecentItem(time: now.addingTimeInterval(-4), app: "Safari", appKey: "/Applications/Safari.app", host: "video.example.com", method: "split + fake"),
                    DPIRecentItem(time: now.addingTimeInterval(-9), app: "Safari", appKey: "/Applications/Safari.app", host: "www.wikipedia.org", method: "split + fake"),
                    DPIRecentItem(time: now.addingTimeInterval(-15), app: "Music", appKey: "/System/Applications/Music.app", host: "aod.itunes.apple.com", method: "split")]
        s.verificationOK = true
        s.verificationMessage = String(localized: "The redirect works; sites open through the relay.")
        s.verificationTime = now.addingTimeInterval(-5 * 3600)
        d.status = s
    }

    // MARK: Replay Buffer

    static func populateReplay(_ app: AppModel, _ now: Date) {
        let r = app.replay
        r.state = .running
        r.configLoaded = true
        var s = ReplayStatus()
        s.build = Replay.serviceBuild
        s.state = "recording"
        s.stateTitle = String(localized: "Recording")
        s.enabled = true
        s.target = Double(r.config.bufferSeconds)
        s.buffered = s.target
        s.bytes = 1_420_000_000
        s.fps = 60
        s.mic = ReplayMic(uid: "demo-usbmic", name: "USB Microphone")
        s.mics = [s.mic!]
        s.micLevel = 0.3
        s.displays = [ReplayDisplay(id: 1, name: "Built-in Display", width: 3456, height: 2234, main: true)]
        s.screenPermission = true
        s.micPermission = "authorized"
        s.freeBytes = 386_000_000_000
        s.displayWidth = 3456; s.displayHeight = 2234
        r.status = s
        r.recordings = DemoClips.make(now)
        // WhatsApp, Messages and Mail are censored (pixelated) in every clip (the demo clip shows WhatsApp); Passwords is left out entirely.
        r.config.censorStyle = .pixelate
        r.config.rules = [
            ReplayAppRule(app: ReplayApp(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", path: "/Applications/WhatsApp.app"), action: .censor),
            ReplayAppRule(app: ReplayApp(bundleID: "com.apple.MobileSMS", name: "Messages", path: "/System/Applications/Messages.app"), action: .censor),
            ReplayAppRule(app: ReplayApp(bundleID: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app"), action: .censor),
            ReplayAppRule(app: ReplayApp(bundleID: "com.apple.Passwords", name: "Passwords", path: "/System/Applications/Passwords.app"), action: .hide),
        ]
    }

    // MARK: PharOS Connect

    static func populateConnect(_ app: AppModel) {
        var s = ConnectStatus()
        s.build = Connect.serviceBuild
        s.name = "Studio Mac"
        s.accessibility = true
        s.real = true
        s.speaker = true; s.microphone = true; s.camera = true; s.follow = true; s.hearing = true; s.seeing = true
        s.width = 2560; s.height = 1440
        var a = ConnectStatus.Device(id: "a", name: "PharOS Laptop", kind: "pharos")
        a.online = true; a.linked = true
        a.width = 1728; a.height = 1080; a.offset = 180
        var b = ConnectStatus.Device(id: "b", name: "Travel MacBook", kind: "mac")
        b.side = .left; b.width = 1512; b.height = 982; b.offset = 458
        s.known = [a, b]
        s.near = [.init(id: "c", name: "Kitchen PC", kind: "pharos")]
        s.blocked = [.init(id: "d", name: "Unknown Laptop", kind: "pharos")]
        app.connect.status = s
        app.connect.state = .running
    }

    // MARK: Assistant

    static func populateAssistant(_ app: AppModel, _ now: Date) {
        try? "sk-demo-not-a-real-key\n".write(to: WT.deepSeekKeyFile, atomically: true, encoding: .utf8)
        app.ai.isAvailable = true
        var c = Conversation(title: String(localized: "Why is my internet slow?"))
        c.entries = [
            ChatEntry(role: .user, text: String(localized: "Why is my internet slow right now?"), time: now.addingTimeInterval(-90)),
            ChatEntry(role: .assistant, text: String(localized: """
            ## What's using your connection
            - **App Store** is downloading an update at about **2.4 MB/s** — that's most of your bandwidth.
            - **Photos** is uploading new pictures to iCloud (~**640 KB/s**).
            - Your Wi‑Fi signal is excellent (−52 dBm), so the network itself is fine.

            If you want, I can limit the App Store's speed until the update is done.
            """),
                      steps: [ChatStep(title: String(localized: "Read the network overview"), status: .done),
                              ChatStep(title: String(localized: "Listed apps by network use"), status: .done)],
                      time: now.addingTimeInterval(-80)),
        ]
        app.assistant.setDemo([c])
    }
}
