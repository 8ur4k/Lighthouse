import Foundation
import AppKit
import SwiftUI
import LighthouseKit

/// Made-up data for every screen, used by `Lighthouse --demo` to record the README media.
///
/// Nothing here comes from this Mac: apps are the built-in Apple apps (for their icons), addresses are from the
/// documentation ranges (192.0.2.x, 198.51.100.x, 203.0.113.x, 2001:db8::), device and file names are invented.
/// In demo mode no monitor, helper, service or agent is started (`AppModel.start` returns early).
@MainActor
enum DemoData {
    static var tick = 0
    static var timer: Timer?

    struct DemoApp {
        let name: String
        let path: String
        let bundleID: String
        var cpu: Double
        var memMB: Double
        var down: Double      // bytes/s
        var up: Double
        var categories: [(TrafficCategory, Double)]
        var hosts: [(String, TrafficCategory, String?)]
        var isApple = true
    }

    static let apps: [DemoApp] = [
        DemoApp(name: "Safari", path: "/Applications/Safari.app", bundleID: "com.apple.Safari", cpu: 14, memMB: 1450, down: 820_000, up: 46_000,
                categories: [(.web, 0.62), (.streaming, 0.24), (.ads, 0.05), (.api, 0.09)],
                hosts: [("www.wikipedia.org", .web, nil), ("video.example.com", .streaming, "Video stream"), ("cdn.example.net", .downloads, nil),
                        ("news.example.org", .web, nil), ("ads.example.com", .ads, nil)]),
        DemoApp(name: "Music", path: "/System/Applications/Music.app", bundleID: "com.apple.Music", cpu: 3.5, memMB: 310, down: 42_000, up: 1_800,
                categories: [(.streaming, 0.92), (.api, 0.08)],
                hosts: [("aod.itunes.apple.com", .streaming, "Music stream"), ("amp-api.music.apple.com", .api, nil)]),
        DemoApp(name: "FaceTime", path: "/System/Applications/FaceTime.app", bundleID: "com.apple.FaceTime", cpu: 9, memMB: 240, down: 310_000, up: 290_000,
                categories: [(.voiceVideo, 0.95), (.realtime, 0.05)],
                hosts: [("203.0.113.24", .voiceVideo, "Video call"), ("facetime.apple.com", .realtime, nil)]),
        DemoApp(name: "App Store", path: "/System/Applications/App Store.app", bundleID: "com.apple.AppStore", cpu: 2.2, memMB: 180, down: 2_400_000, up: 8_000,
                categories: [(.updates, 0.9), (.api, 0.1)],
                hosts: [("osxapps.itunes.apple.com", .updates, "App update"), ("apps.apple.com", .api, nil)]),
        DemoApp(name: "Photos", path: "/System/Applications/Photos.app", bundleID: "com.apple.Photos", cpu: 6, memMB: 620, down: 12_000, up: 640_000,
                categories: [(.sync, 0.96), (.api, 0.04)],
                hosts: [("p42-content.icloud.com", .sync, "iCloud Photos upload")]),
        DemoApp(name: "Mail", path: "/System/Applications/Mail.app", bundleID: "com.apple.mail", cpu: 0.8, memMB: 210, down: 6_000, up: 900,
                categories: [(.api, 0.8), (.realtime, 0.2)],
                hosts: [("imap.example.com", .api, nil), ("smtp.example.com", .api, nil)]),
        DemoApp(name: "Messages", path: "/System/Applications/Messages.app", bundleID: "com.apple.MobileSMS", cpu: 0.4, memMB: 150, down: 1_200, up: 600,
                categories: [(.realtime, 0.7), (.downloads, 0.3)],
                hosts: [("push.apple.com", .realtime, nil)]),
        DemoApp(name: "Podcasts", path: "/System/Applications/Podcasts.app", bundleID: "com.apple.podcasts", cpu: 1.2, memMB: 190, down: 160_000, up: 1_000,
                categories: [(.downloads, 0.85), (.api, 0.15)],
                hosts: [("media.example-podcasts.com", .downloads, "Episode download")]),
        DemoApp(name: "Maps", path: "/System/Applications/Maps.app", bundleID: "com.apple.Maps", cpu: 4, memMB: 380, down: 38_000, up: 2_500,
                categories: [(.downloads, 0.7), (.api, 0.3)],
                hosts: [("gspe19-ssl.ls.apple.com", .downloads, "Map tiles")]),
        DemoApp(name: "News", path: "/System/Applications/News.app", bundleID: "com.apple.news", cpu: 0.6, memMB: 160, down: 9_000, up: 500,
                categories: [(.api, 0.6), (.downloads, 0.4)],
                hosts: [("news-edge.apple.com", .api, nil)]),
        DemoApp(name: "Notes", path: "/System/Applications/Notes.app", bundleID: "com.apple.Notes", cpu: 0.2, memMB: 120, down: 400, up: 900,
                categories: [(.sync, 1)], hosts: [("gateway.icloud.com", .sync, nil)]),
        DemoApp(name: "Freeform", path: "/System/Applications/Freeform.app", bundleID: "com.apple.freeform", cpu: 1.6, memMB: 270, down: 0, up: 0,
                categories: [], hosts: []),
        DemoApp(name: "Preview", path: "/System/Applications/Preview.app", bundleID: "com.apple.Preview", cpu: 0.3, memMB: 140, down: 0, up: 0,
                categories: [], hosts: []),
        DemoApp(name: "Calendar", path: "/System/Applications/Calendar.app", bundleID: "com.apple.iCal", cpu: 0.1, memMB: 95, down: 300, up: 200,
                categories: [(.sync, 1)], hosts: [("caldav.icloud.com", .sync, nil)]),
    ]

    /// Smooth, repeatable "live" movement: each value sways around its base.
    static func sway(_ base: Double, _ seed: Int, _ amount: Double = 0.35) -> Double {
        let t = Double(tick)
        let s = Double(seed)
        let v = sin(t / 3.1 + s) * 0.6 + sin(t / 1.7 + s * 2.3) * 0.4
        return max(0, base * (1 + amount * v))
    }

    static func start(_ app: AppModel) {
        app.prefs.onboardingDone = true
        seedHistory()
        tick = 0
        // A minute of history so charts are full from the first frame.
        for _ in 0..<90 { step(app, history: true) }
        populateStatic(app)
        populateScreens(app)
        insights(app)
        // `--demo-updates`: an app update and two module updates, to look at the update strips.
        if CommandLine.arguments.contains("--demo-updates") {
            app.updater.available = UpdateManager.Release(version: "1.7.0", build: 99, date: nil,
                notes: ["A made-up update to show the update strips."],
                localizedNotes: ["tr": ["Güncelleme bantlarını göstermek için uydurma bir güncelleme."]], url: "", sha256: nil, size: nil)
            app.updater.state = .available
            app.dpi.updateAvailable = true
            app.replay.updateAvailable = true
        }
        // `--demo-attention`: missing permissions, to look at the sidebar "!" marks and the strips at the top of sections.
        if CommandLine.arguments.contains("--demo-attention") {
            app.installs.helperFullDiskAccess = false
            app.mixer.permission = .denied
            app.wheel.permitted = false; app.wheel.active = false
            app.permissions.bluetooth = .denied
            app.connect.demoWithoutSound()
        }
        // Remote control for recording scripts: `section[/tab]`, e.g. "network/connections".
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("io.lighthouse.demo.show"), object: nil, queue: .main) { n in
            let full = n.object as? String ?? ""
            let route = full.components(separatedBy: "|")
            let parts = (route.first ?? "").split(separator: "/").map(String.init)
            MainActor.assumeIsolated {
                withAnimation(.easeOut(duration: 0.25)) { DemoCaption.shared.text = route.count > 1 && !route[1].isEmpty ? route[1] : nil }
                // modules-window[/page[/module]]: the Modules screen on a page (discover, installed, security, network,
                // tools, other, create, permissions), optionally a module's page (official id or script module id).
                if parts.first == "modules-window" {
                    let pages: [String: ModulesUI.Page] = ["discover": .discover, "community": .discover, "installed": .installed,
                                                           "create": .create, "permissions": .permissions]
                    let page = parts.count > 1 ? (pages[parts[1]] ?? ModuleKind(rawValue: parts[1]).map { .category($0) }) : nil
                    app.openModules(page)
                    if parts.count > 2 {
                        app.modulesUI.detail = LHModule(rawValue: parts[2]).map { .official($0) } ?? .script(parts[2])
                    }
                    return
                }
                // sidebar/<op>/…: category operations for checks (new, rename/<n>/<name>, delete/<n>, collapse/<n>,
                // move/<key>/<n>/<index>, order/<n>/<index>); n = the category's position.
                if parts.first == "sidebar", parts.count > 1 {
                    let l = app.moduleSidebar
                    @MainActor func cat(_ i: Int) -> String? { parts.count > i ? Int(parts[i]).flatMap { l.categories.indices.contains($0) ? l.categories[$0].id : nil } : nil }
                    withAnimation(.snappy) {
                        switch parts[1] {
                        case "new": l.create()
                        case "rename": if let c = cat(2), parts.count > 3 { l.rename(c, to: parts[3]) }
                        case "delete": if let c = cat(2) { l.delete(c) }
                        case "collapse": if let c = cat(2) { l.toggle(c) }
                        case "move": if parts.count > 4, let c = cat(3) { l.move(item: parts[2].replacingOccurrences(of: "~", with: ":"), to: c, at: Int(parts[4]) ?? 0) }
                        case "order": if let c = cat(2), parts.count > 3 { l.moveCategory(c, to: Int(parts[3]) ?? 0) }
                        default: break
                        }
                    }
                    return
                }
                // approve: approves the oldest waiting approval card (demo only, for scripted agent checks).
                if parts.first == "approve", let r = app.agent.approvals.first { app.agent.resolve(r, .approved(note: nil)); return }
                if parts.first == "trust-card" { app.userModuleID = app.userModules.modules.first?.id; app.section = .custom; DemoCaption.shared.trustCard += 1; return }
                // module-install/<absolute path>: the review sheet for a module file or folder.
                if parts.first == "studio" {
                    app.openModules(.create)
                    if parts.count > 1, let m = app.userModules.modules.first { app.userModules.startStudio(m, agent: "Claude Code"); app.userModules.studio?.writes = 7; app.userModuleID = m.id; app.section = .custom }
                    else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { DemoCaption.shared.studioRequest += 1 } }
                    return
                }
                if parts.first == "module-install", parts.count > 1 { DemoCaption.shared.moduleInstall = "/" + parts.dropFirst().joined(separator: "/"); return }
                // modules/add/<id> and modules/remove/<id>: add or remove a module (demo; never stored).
                if parts.first == "modules", parts.count > 2, let m = LHModule(rawValue: parts[2]) {
                    if parts[1] == "add" { app.addModule(m) } else { Task { await app.removeModules(app.removalPlan(m)) } }
                    return
                }
                // remove/<key> (section name or module~id) and remove-all: the removal sheet.
                if parts.first == "remove", parts.count > 1 { app.modulesUI.requestRemoval(parts[1].replacingOccurrences(of: "~", with: ":")); return }
                if parts.first == "remove-all" { app.modulesUI.requestRemoveAll(); return }
                // sidebar-menu/<h~n | i~key>: opens the sidebar's right-click menu of category n or a module key.
                if parts.first == "sidebar-menu", parts.count > 1 {
                    let v = parts[1]
                    if v.hasPrefix("h~"), let n = Int(v.dropFirst(2)), n < app.moduleSidebar.categories.count {
                        app.modulesUI.sidebarMenu = "h:" + app.moduleSidebar.categories[n].id
                    } else if v.hasPrefix("i~") {
                        app.modulesUI.sidebarMenu = "i:" + v.dropFirst(2).replacingOccurrences(of: "~", with: ":")
                    }
                    return
                }
                // user-module: the module given with --demo-user-module.
                if parts.first == "user-module" { app.userModuleID = app.userModules.modules.first?.id; app.section = .custom; return }
                if parts.first == "not-now" { app.updater.dismiss(); app.modules.dismiss(); return }
                // window/1120x720: main window size (narrow layouts); play/<path>: a file over the window.
                if parts.first == "window", parts.count > 1 {
                    let wh = parts[1].split(separator: "x").compactMap { Double($0) }
                    if wh.count == 2, let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) {
                        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - wh[1], width: wh[0], height: wh[1]), display: true)
                    }
                    return
                }
                if parts.first == "play" { app.playingFile = parts.count > 1 ? PlayingFile(url: URL(fileURLWithPath: "/" + parts.dropFirst().joined(separator: "/")), name: parts.last ?? "") : nil; return }
                if parts.first == "language", parts.count > 1, let l = AppLanguage(rawValue: parts[1]) { AppLanguage.choose(l); return }
                if parts.first == "settings" {
                    let tabs: [String: SettingsTab] = ["general": .general, "modules": .modules, "ai": .ai, "updates": .updates, "data": .data]
                    SettingsNav.shared.tab = tabs[parts.count > 1 ? parts[1] : ""] ?? .general
                    DemoCaption.shared.settingsRequest += 1
                    return
                }
                if let s = parts.first.flatMap(AppSection.init(rawValue:)) { app.section = s }
                if !(app.section == .replay && parts.count > 1 && parts[1] == "play") { app.replay.playing = nil }
                guard parts.count > 1 else { return }
                let t = parts[1]
                switch app.section {
                case .network: if let v = NetworkTab(rawValue: t) { app.networkTab = v }
                case .performance: if let v = PerformanceTab(rawValue: t) { app.performanceTab = v }
                case .security: if let v = SecurityTab(rawValue: t) { app.securityTab = v }
                case .devices: if let v = DevicesTab(rawValue: t) { app.devicesTab = v }
                case .storage:
                    if let v = StorageModel.Tab(rawValue: t) { app.storage.tab = v }
                    // storage/map/select: the first item of the list is selected (details panel).
                    if parts.count > 2, parts[2] == "select" { app.storage.select(app.storage.children(of: app.storage.focus).first) }
                case .installs: app.installs.shownReport = t == "report" ? app.installs.reports.first?.id : nil
                case .lab: app.lab.shownRun = t == "report" ? app.lab.runs.first?.id : nil
                case .replay: app.replay.playing = t == "play" ? app.replay.recordings.first : nil
                case .heat:
                    if t == "idle" { app.heat.showDemo(parts: app.heat.parts, fans: [FanReading(id: 0, now: 1700, slowest: 1700, fastest: 4499, byHand: false)], usual: 0) }
                    app.heat.setHand(t == "hand" ? 0.15 : nil); app.heat.setOwn(t == "own")
                case .selfControl:
                    if let v = SelfControlTab(rawValue: t) { app.selfControlTab = v }
                    // selfControl/features/replay,interface: those cards open.
                    if parts.count > 2 { app.selfControlOpen = Set(parts[2].split(separator: ",").compactMap { SelfFeature(rawValue: String($0)) }) }
                default: break
                }
                if app.section == .network, parts.count > 2 { app.selectedNetApp = parts[2] }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { step(app, history: true) }
        }
    }

    // MARK: Live values (system, processes, network)

    static func step(_ app: AppModel, history: Bool) {
        tick += 1
        let now = Date()
        stepSystem(app, now)
        stepProcesses(app, now)
        stepNetwork(app, now)
        stepSelf(app)
        if app.mixer.started {
            app.mixer.levels = ["/System/Applications/Music.app": Float(sway(0.4, 1, 0.6)), "/System/Applications/FaceTime.app": Float(sway(0.5, 2, 0.7)),
                                "/Applications/Safari.app": Float(sway(0.25, 3, 0.8))]
        }
    }

    static func stepSystem(_ app: AppModel, _ now: Date) {
        var s = SystemSnapshot()
        s.time = now
        var cores: [CoreLoad] = []
        for i in 0..<12 {
            let e = i < 4
            let base = e ? 22.0 : 30.0
            let u = sway(base, i * 7, 0.7)
            cores.append(CoreLoad(index: i, isEfficiency: e, user: min(95, u), system: min(30, u * 0.35)))
        }
        s.cores = cores
        s.cpuUser = cores.reduce(0) { $0 + $1.user } / Double(cores.count)
        s.cpuSystem = cores.reduce(0) { $0 + $1.system } / Double(cores.count)
        s.eCoreLoad = cores.filter(\.isEfficiency).reduce(0) { $0 + $1.total } / 4
        s.pCoreLoad = cores.filter { !$0.isEfficiency }.reduce(0) { $0 + $1.total } / 8
        let gb: UInt64 = 1 << 30
        var m = MemoryStats()
        m.total = 32 * gb
        m.app = UInt64(sway(11.8, 3, 0.04) * Double(gb))
        m.wired = UInt64(3.1 * Double(gb))
        m.compressed = UInt64(1.4 * Double(gb))
        m.cached = UInt64(9.6 * Double(gb))
        m.free = m.total - m.app - m.wired - m.compressed - m.cached
        m.swapUsed = 0
        m.swapTotal = 2 * gb
        m.pressureLevel = 1
        s.memory = m
        var g = GPUStats()
        g.model = "Apple GPU"
        g.utilization = sway(18, 11, 0.8)
        g.renderer = g.utilization * 0.9
        g.tiler = g.utilization * 0.4
        g.memoryInUse = UInt64(2.6 * Double(gb))
        g.memoryAllocated = UInt64(3.4 * Double(gb))
        g.coreCount = 20
        s.gpu = g
        var b = BatteryStats()
        b.present = true
        b.percent = 84
        b.isCharging = false
        b.externalConnected = false
        b.cycleCount = 112
        b.healthPercent = 97
        b.temperatureC = 31.4
        b.voltage = 12_650
        b.amperage = -sway(820, 5, 0.3)
        b.timeRemainingMinutes = 431
        b.designCapacity = 6075
        b.maxCapacity = 5893
        b.condition = "Normal"
        s.battery = b
        s.diskReadRate = sway(3_200_000, 13, 0.9)
        s.diskWriteRate = sway(1_800_000, 17, 0.9)
        s.diskReadTotal = 412 * gb
        s.diskWriteTotal = 288 * gb
        s.loadAvg = (2.84, 2.61, 2.40)
        s.bootTime = now.addingTimeInterval(-3 * 86400 - 5 * 3600)
        s.thermal = .nominal
        let sys = app.system
        sys.snapshot = s
        sys.cpuHistory.append(SeriesPoint(time: now, a: s.cpuUser, b: s.cpuSystem))
        sys.memHistory.append(SeriesPoint(time: now, a: Double(m.used) / Double(m.total) * 100, b: Double(m.compressed) / Double(m.total) * 100))
        sys.gpuHistory.append(SeriesPoint(time: now, a: g.utilization))
        sys.diskHistory.append(SeriesPoint(time: now, a: s.diskReadRate, b: s.diskWriteRate))
        sys.coreHistory.append(cores.map(\.total))
        for k in [\SystemMonitor.cpuHistory, \SystemMonitor.memHistory, \SystemMonitor.gpuHistory, \SystemMonitor.diskHistory] where sys[keyPath: k].count > 120 {
            sys[keyPath: k].removeFirst(sys[keyPath: k].count - 120)
        }
        if sys.coreHistory.count > 120 { sys.coreHistory.removeFirst(sys.coreHistory.count - 120) }
    }

    static func identity(pid: Int32, app a: DemoApp?, exec: String, display: String, path: String?) -> ProcIdentity {
        let i = ProcIdentity(pid: pid, path: path, execName: exec, displayName: display, appBundlePath: a?.path, appName: a?.name,
                             bundleID: a?.bundleID, groupKey: a?.path ?? (path ?? exec), groupName: a?.name ?? display,
                             groupPath: a?.path ?? path, isAppleSystem: a == nil, role: nil, args: [])
        IdentityCache.shared.demo[pid] = i
        return i
    }

    static let systemProcs: [(String, String, Double, Double)] = [
        ("WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", 7.5, 820),
        ("kernel_task", "", 4.2, 1900),
        ("mds_stores", "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds_stores", 2.1, 160),
        ("cloudd", "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd", 1.1, 90),
        ("bluetoothd", "/usr/sbin/bluetoothd", 0.6, 40),
        ("coreaudiod", "/usr/sbin/coreaudiod", 1.4, 55),
        ("Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", 0.5, 210),
        ("Dock", "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", 0.4, 120),
    ]

    static func stepProcesses(_ app: AppModel, _ now: Date) {
        var procs: [ProcStat] = []
        var groups: [AppGroup] = []
        var pid: Int32 = 70100
        let mb = 1_048_576.0
        for (i, a) in apps.enumerated() {
            let helpers = a.name == "Safari" ? 4 : (a.memMB > 300 ? 2 : 1)
            var g = AppGroup(id: a.path, name: a.name, path: a.path, bundleID: a.bundleID)
            g.isApple = true
            g.startTime = now.addingTimeInterval(-Double(3600 + i * 1700))
            for h in 0..<helpers {
                let share = h == 0 ? 0.6 : 0.4 / Double(helpers - 1)
                let exec = h == 0 ? a.name : "\(a.name) Web Content"
                let ident = identity(pid: pid, app: a, exec: exec, display: h == 0 ? a.name : "\(a.name) (\(h))", path: a.path + "/Contents/MacOS/" + a.name)
                var p = ProcStat(pid: pid, ppid: 1, uid: 501, user: "demo", identity: ident, startTime: g.startTime ?? now)
                p.cpu = sway(a.cpu * share, i * 5 + h)
                p.memory = UInt64(a.memMB * share * mb)
                p.resident = p.memory
                p.threads = 6 + h * 3 + i
                p.power = p.cpu * 9
                p.wakeups = p.cpu * 3
                p.gpu = a.name == "Safari" || a.name == "FaceTime" ? sway(4, i) * share : 0
                p.netInRate = sway(a.down, i * 3) * share
                p.netOutRate = sway(a.up, i * 3 + 1) * share
                p.source = .direct
                procs.append(p)
                g.pids.append(pid)
                g.cpu += p.cpu; g.memory += p.memory; g.threads += p.threads; g.power += p.power; g.wakeups += p.wakeups; g.gpu += p.gpu
                g.netInRate += p.netInRate; g.netOutRate += p.netOutRate
                pid += 1
            }
            g.diskReadRate = sway(a.memMB * 200, i)
            g.diskWriteRate = sway(a.memMB * 90, i + 4)
            groups.append(g)
        }
        for (j, sp) in systemProcs.enumerated() {
            let ident = identity(pid: pid, app: nil, exec: sp.0, display: sp.0, path: sp.1.isEmpty ? nil : sp.1)
            var p = ProcStat(pid: pid, ppid: 1, uid: sp.0 == "Finder" || sp.0 == "Dock" ? 501 : 0, user: sp.0 == "Finder" || sp.0 == "Dock" ? "demo" : "root",
                             identity: ident, startTime: now.addingTimeInterval(-3 * 86400))
            p.cpu = sway(sp.2, 40 + j)
            p.memory = UInt64(sp.3 * mb)
            p.resident = p.memory
            p.threads = 8 + j * 4
            p.power = p.cpu * 7
            p.wakeups = p.cpu * 5
            p.source = .helper
            procs.append(p)
            var g = AppGroup(id: ident.groupKey, name: sp.0, path: ident.groupPath)
            g.isApple = true
            g.pids = [pid]; g.cpu = p.cpu; g.memory = p.memory; g.threads = p.threads; g.power = p.power; g.wakeups = p.wakeups
            groups.append(g)
            pid += 1
        }
        groups.sort { $0.cpu > $1.cpu }
        let pm = app.processes
        pm.processes = procs
        pm.groups = groups
        pm.lastUpdate = now
        pm.restrictedCount = 0
        pm.threadCount = procs.reduce(0) { $0 + $1.threads }
        for g in groups {
            var h = pm.groupHistory[g.id] ?? []
            h.append(g.cpu); if h.count > 60 { h.removeFirst(h.count - 60) }
            pm.groupHistory[g.id] = h
            var mh = pm.groupMemHistory[g.id] ?? []
            mh.append(Double(g.memory)); if mh.count > 60 { mh.removeFirst(mh.count - 60) }
            pm.groupMemHistory[g.id] = mh
        }
    }

    static var appHistory: [String: [Double]] = [:]

    static func stepNetwork(_ app: AppModel, _ now: Date) {
        var snap = NetworkSnapshot()
        snap.time = now
        var flows: [FlowInfo] = []
        var usages: [NetAppUsage] = []
        let pm = app.processes
        for (i, a) in apps.enumerated() where a.down + a.up > 0 {
            let pid = pm.groups.first { $0.id == a.path }?.pids.first ?? 0
            var u = NetAppUsage(id: a.path, name: a.name, path: a.path, bundleID: a.bundleID)
            u.inRate = sway(a.down, i * 3)
            u.outRate = sway(a.up, i * 3 + 1)
            u.todayIn = Int64(a.down * 2600)
            u.todayOut = Int64(a.up * 2600)
            u.sessionIn = Int64(a.down * 900)
            u.sessionOut = Int64(a.up * 900)
            u.connectionCount = a.hosts.count * 2 + 1
            u.isApple = true
            u.pids = [pid]
            u.firstSeen = now.addingTimeInterval(-40 * 86400)
            u.lastActive = now
            u.categories = a.categories.map { c in
                CategoryUsage(category: c.0, bytesIn: Int64(Double(u.todayIn) * c.1), bytesOut: Int64(Double(u.todayOut) * c.1),
                              topLabel: a.hosts.first { $0.1 == c.0 }?.2)
            }
            u.hosts = a.hosts.enumerated().map { (k, h) in
                HostUsage(host: h.0, category: h.1, label: h.2, bytesIn: u.todayIn / Int64(k + 2), bytesOut: u.todayOut / Int64(k + 2),
                          lastSeen: now, org: h.0.hasSuffix("apple.com") || h.0.hasSuffix("icloud.com") ? "Apple" : nil)
            }
            var h = appHistory[a.path] ?? []
            h.append(u.inRate + u.outRate); if h.count > 60 { h.removeFirst(h.count - 60) }
            appHistory[a.path] = h
            u.history = h
            usages.append(u)
            for (k, host) in a.hosts.enumerated() {
                let share = k == 0 ? 0.7 : 0.3 / Double(max(1, a.hosts.count - 1))
                let isIP = host.0.first?.isNumber ?? false
                let remote = isIP ? host.0 : "198.51.100.\(20 + i * 9 + k)"
                let udp = host.1 == .voiceVideo
                flows.append(FlowInfo(id: "\(a.path)-\(k)", pid: pid, appKey: a.path, appName: a.name, procName: a.name,
                                      proto: udp ? "udp4" : "tcp4", localAddr: "192.168.1.24", localPort: 52000 + i * 40 + k,
                                      remoteAddr: remote, remotePort: udp ? 3478 : 443, host: isIP ? nil : host.0,
                                      hostSource: isIP ? nil : "tls", org: host.0.hasSuffix("apple.com") || host.0.hasSuffix("icloud.com") ? "Apple" : nil,
                                      iface: "en0", ifaceKind: .wifi, state: udp ? "" : "Established",
                                      bytesIn: Int64(Double(u.todayIn) * share), bytesOut: Int64(Double(u.todayOut) * share),
                                      inRate: u.inRate * share, outRate: u.outRate * share, rtt: Double(12 + (i * 7 + k * 5) % 40),
                                      retransmits: 0, category: host.1, label: host.2, firstSeen: now.addingTimeInterval(-Double(60 + i * 30)),
                                      viaVPN: false, bypassesVPN: false, isListening: false, trafficClass: "BE"))
            }
        }
        usages.sort { $0.totalRate > $1.totalRate }
        snap.apps = usages
        snap.flows = flows
        snap.listening = [
            FlowInfo(id: "listen-airplay", pid: 70900, appKey: "ControlCenter", appName: "Control Center", procName: "ControlCenter", proto: "tcp4",
                     localAddr: "*", localPort: 7000, remoteAddr: "*", remotePort: 0, host: nil, hostSource: nil, org: nil, iface: "en0", ifaceKind: .wifi,
                     state: "Listen", bytesIn: 0, bytesOut: 0, retransmits: 0, category: .local, label: "AirPlay Receiver", firstSeen: now,
                     viaVPN: false, bypassesVPN: false, isListening: true, trafficClass: "BE"),
        ]
        snap.appsInRate = usages.reduce(0) { $0 + $1.inRate }
        snap.appsOutRate = usages.reduce(0) { $0 + $1.outRate }
        snap.todayIn = usages.reduce(0) { $0 + $1.todayIn }
        snap.todayOut = usages.reduce(0) { $0 + $1.todayOut }
        snap.sessionIn = usages.reduce(0) { $0 + $1.sessionIn }
        snap.sessionOut = usages.reduce(0) { $0 + $1.sessionOut }
        snap.todayLocal = 1_240_000_000
        let net = app.network
        net.snapshot = snap
        net.history.append(RatePoint(time: now, down: snap.appsInRate, up: snap.appsOutRate))
        if net.history.count > 600 { net.history.removeFirst(net.history.count - 600) }
        net.peakDown = max(net.peakDown, snap.appsInRate)
        net.peakUp = max(net.peakUp, snap.appsOutRate)
        net.wireInRate = snap.appsInRate * 1.03
        net.wireOutRate = snap.appsOutRate * 1.05
        if let i = net.interfaces.firstIndex(where: { $0.name == "en0" }) {
            net.interfaces[i].inRate = net.wireInRate
            net.interfaces[i].outRate = net.wireOutRate
        }
    }

    /// 14 days of usage history for the History tab.
    static func seedHistory() {
        var usage: [(String, Int, String, String, String, Int64, Int64)] = []
        var hosts: [(String, String, String, String, Int64, Int64)] = []
        let cal = Calendar.current
        for d in 0..<14 {
            let date = cal.date(byAdding: .day, value: -d, to: Date())!
            let day = UsageStore.dayString(date)
            let weekend = cal.isDateInWeekend(date)
            for (i, a) in apps.enumerated() where a.down + a.up > 0 {
                for hour in stride(from: 8, to: 24, by: 2) {
                    let wave = 0.6 + 0.4 * sin(Double(hour + d * 3 + i) / 2.3)
                    let f = (weekend ? 1.4 : 1.0) * wave * Double(1 + (d * 7 + i) % 5) / 3
                    for c in a.categories {
                        usage.append((day, hour, a.path, a.name, c.0.rawValue, Int64(a.down * 260 * f * c.1), Int64(a.up * 260 * f * c.1)))
                    }
                }
                for (k, h) in a.hosts.enumerated() {
                    hosts.append((day, a.path, h.0, h.1.rawValue, Int64(a.down * 1800 / Double(k + 1)), Int64(a.up * 1800 / Double(k + 1))))
                }
            }
        }
        UsageStore.shared.seedDemo(usage: usage, hosts: hosts)
    }

    /// After a language switch: the invented data that carries texts is made again.
    static func relocalize(_ app: AppModel) {
        populateStatic(app)
        populateScreens(app)
        insights(app)
    }

    static func insights(_ app: AppModel) {
        app.insights = [
            Insight(id: "demo-upload", area: .network, severity: .notice, title: String(localized: "Photos is uploading a lot"),
                    detail: String(localized: "About 640 KB/s for the last few minutes: iCloud Photos is syncing new pictures."),
                    symbol: "icloud.and.arrow.up", action: .networkApp("/System/Applications/Photos.app"), actionTitle: String(localized: "Inspect")),
            Insight(id: "demo-cleanup", area: .storage, severity: .info, title: String(localized: "25.6 GB can be cleaned up safely"),
                    detail: String(localized: "Caches, old logs and installer files that apps recreate or no longer need."),
                    symbol: "sparkles", action: .cleanup, actionTitle: String(localized: "Review")),
        ]
        var h = HealthScore()
        h.performance = 96
        h.network = 92
        h.storage = 84
        h.security = 95
        h.overall = 92
        h.summary = String(localized: "Overall in good shape; a few suggestions.")
        h.ready = true
        app.health = h
    }

    // MARK: Values that don't move

    static func populateStatic(_ app: AppModel) {
        let net = app.network
        net.isRunning = true
        net.interfaces = [
            NetInterface(name: "en0", displayName: "Wi‑Fi", kind: .wifi, ipv4: ["192.168.1.24"], ipv6: ["2001:db8::24"],
                         bytesIn: 18_400_000_000, bytesOut: 2_100_000_000, packetsIn: 15_200_000, packetsOut: 6_100_000, baudrate: 1_200_000_000, isUp: true, isPrimary: true),
            NetInterface(name: "lo0", displayName: "Loopback", kind: .loopback, ipv4: ["127.0.0.1"], ipv6: ["::1"],
                         bytesIn: 920_000_000, bytesOut: 920_000_000, isUp: true),
            NetInterface(name: "awdl0", displayName: "AirDrop (AWDL)", kind: .awdl, ipv6: ["fe80::1c2b:3dff:fe4e:5f60"],
                         bytesIn: 41_000_000, bytesOut: 38_000_000, isUp: true),
        ]
        var w = WiFiInfo()
        w.interface = "en0"
        w.rssi = -52
        w.noise = -94
        w.txRate = 1201
        w.channel = 149
        w.band = "5 GHz"
        w.width = "80 MHz"
        w.phyMode = "802.11ax"
        w.security = "WPA3 Personal"
        w.countryCode = "US"
        w.powerOn = true
        net.wifi = w
        net.dnsServers = ["192.168.1.1"]
        net.vpn = VPNState()
    }
}

/// A caption under the window content, set by recording scripts (`section/tab|caption`). Demo mode only.
@MainActor @Observable
final class DemoCaption {
    static let shared = DemoCaption()
    var text: String?
    /// Bumped by the `settings/<tab>` route; the caption view opens Settings (it has the environment action).
    var settingsRequest = 0
    /// Bumped by the `modules-window` route: the Modules window opens.
    var modulesRequest = 0
    var moduleInstall: String?
    var studioRequest = 0
    var trustCard = 0
}

struct DemoCaptionView: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        caption
            .onChange(of: DemoCaption.shared.settingsRequest) { _, _ in openSettings() }
            .onChange(of: DemoCaption.shared.modulesRequest) { _, _ in AppModel.shared.openModules() }
    }

    @ViewBuilder private var caption: some View {
        if let t = DemoCaption.shared.text {
            Text(t)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 24).padding(.vertical, 13)
                .background(Capsule().fill(.black.opacity(0.72)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.14)))
                .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
        }
    }
}
