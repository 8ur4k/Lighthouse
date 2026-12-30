import AppKit
import AVFoundation
import Carbon.HIToolbox
import IOKit.pwr_mgt
import LighthouseKit
import SwiftUI

/// The service itself: puts the parts together, shows the sign in the menu bar and the question of another computer, and
/// answers the Lighthouse app on the control socket. Everything happens on the main thread.
final class Agent: NSObject, NSMenuDelegate {
    private let hands = Hands()
    private let center: Center
    private let edges: Edges
    private let clip: Clip
    private let drop: Drop
    private let sound: Sound
    private let sink = Sink()
    private let strip = Strip(), farStrip = Strip(), ruler = Ruler()
    private let power = Power()
    private let server = UnixSocketServer(path: Connect.socketPath)
    private var guests: [ObjectIdentifier: LineConnection] = [:]
    private var status = ConnectStatus()
    private var desk = Desk()
    private var sign: NSStatusItem?
    private var question: NSPanel?
    private var asked = ""
    private var isAway = false
    /// Linked, but what was copied before has not gone along yet.
    private var owes = false
    private var keyHolder: NSPanel?

    override init() {
        center = Center(hands: hands, name: Host.current().localizedName ?? "Mac")
        edges = Edges(center: center)
        clip = Clip(center: center)
        drop = Drop(center: center, isHeld: { [edges] in edges.isHeld })
        sound = Sound(center: center)
        super.init()
    }

    func run() {
        try? FileManager.default.removeItem(at: Connect.stagingDir)
        try? FileManager.default.createDirectory(at: Connect.stagingDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func onMain(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }
        center.changed = { [unowned self] s in
            edges.set(Edges.Around(gates: s.known.filter { $0.online && $0.linked }.map { .init(side: $0.side, offset: $0.offset, length: $0.side.isVertical ? $0.height : $0.width) },
                                   free: s.known.contains { $0.online && !$0.linked }))
            onMain { [self] in show(s) }
        }
        center.cameIn = { [unowned self] _, _ in edges.show(); onMain { [self] in farStrip.hide(); owes = false; wake() } }
        center.wentOut = { [unowned self] in edges.hide(); onMain { [self] in if status.clipboard { clip.look() } } }
        center.cameBack = { [unowned self] side, place in edges.comeBack(side, place) }
        center.pushed = { [unowned self] side, place, strength in onMain { [self] in farStrip.show(side, place, strength, arriving: true, desk: desk) } }
        center.marked = { [unowned self] side, places in onMain { [self] in ruler.show(side, places, desk: desk) } }
        center.incoming = { [unowned self] i in onMain { [self] in if i.kind == "drag" { drop.come(i) } else if status.clipboard { clip.take(i) } } }
        center.dropped = { [unowned self] t in onMain { [self] in drop.drop(t) } }
        edges.pushing = { [unowned self] side, place, strength in strip.show(side, place, strength, arriving: false, desk: desk) }
        edges.away = { [unowned self] on in went(on) }
        edges.carry = { [unowned self] files, answer in
            sink.open()
            Portrait.of(files[0]) { [center] png in
                center.queue.async {
                    let token = center.host.flatMap { center.give(files, as: "drag", to: $0, picture: png) { _ in } }
                    DispatchQueue.main.async { answer(token) }
                }
            }
        }
        center.tookFiles = { [unowned self] files, p in onMain { [self] in
            var isOver = false
            func fall() {
                guard !isOver else { return }
                isOver = true
                center.queue.async { [center] in center.hands.button(0, false) }
            }
            sink.open(entered: fall)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in fall(); sink.close() }
            guard let first = files.first else { return }
            Portrait.of(first) { [center] png in center.queue.async { _ = center.give(files, as: "drag", to: p, picture: png) { _ in } } }
        } }

        measure()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [unowned self] _ in measure() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [center] _ in center.queue.async { center.search() } }
        for change in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: change, object: nil, queue: .main) { [edges] _ in edges.check() }
        }
        // macOS says so when a permission in Accessibility changes, for whichever app.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { [unowned self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in allowed() }
        }
        DistributedNotificationCenter.default().addObserver(forName: LiveLanguage.distributed, object: nil, queue: .main) { [unowned self] n in
            guard let code = n.object as? String else { return }
            LiveLanguage.set(code)
            // A question that stands on the screen is asked again in the new language.
            asked = ""
            show(status)
        }
        // Whoever cannot see the screen of this Mac must not hear through it either.
        for (word, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            DistributedNotificationCenter.default().addObserver(forName: .init(word), object: nil, queue: .main) { [center] _ in center.queue.async { center.lock(on) } }
        }
        _ = edges.start()
        serve()
        sound.start()
        center.queue.async { [center] in center.turn(); center.tell() }
    }

    private func measure() {
        desk = Desk.now()
        edges.set(desk)
        center.queue.async { [center, desk] in
            center.hands.desk = desk
            center.screen(Int(desk.all.width), Int(desk.all.height), desk.density)
        }
    }

    private func allowed() {
        _ = edges.start()
        center.queue.async { [center] in center.tell() }
    }

    /// Someone who comes in wants to see the screen.
    private func wake() {
        var id: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Lighthouse Connect" as CFString, kIOPMUserActiveLocal, &id)
    }

    private func went(_ on: Bool) {
        isAway = on
        strip.hide()
        if !on { sink.giveBack() }
        if on, status.clipboard {
            if owes { clip.bringAlong(); owes = false }
            clip.look()
        }
        // While a password field listens macOS hands the keys to nobody else, so the focus is taken from it for that time.
        if on, IsSecureEventInputEnabled() {
            let p = KeyPanel(contentRect: NSRect(x: -10, y: -10, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.alphaValue = 0
            p.makeKeyAndOrderFront(nil)
            keyHolder = p
        } else if !on { keyHolder?.close(); keyHolder = nil }
        if let sign { draw(sign) }
    }
    private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

    private var linked: [ConnectStatus.Device] { status.known.filter { $0.online && $0.linked } }

    private func show(_ s: ConnectStatus) {
        let before = Set(linked.map(\.id))
        status = s
        status.hearing = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        status.seeing = Camera.chosen() == nil ? nil : AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        for g in guests.values { g.send(json: .from(status)) }
        clip.watch(s.clipboard && !linked.isEmpty)
        power.hold(s.enabled && s.awake && s.known.contains(where: \.online))
        if !Set(linked.map(\.id)).isSubset(of: before) {
            // The push that made the link may have carried the pointer over already.
            if isAway, s.clipboard { clip.bringAlong(); clip.look() } else { owes = true }
        } else if linked.isEmpty { owes = false }
        if linked.isEmpty {
            if let sign { NSStatusBar.system.removeStatusItem(sign) }
            sign = nil
        } else {
            let item = sign ?? {
                let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                i.autosaveName = "connect"
                let m = NSMenu()
                m.delegate = self
                i.menu = m
                sign = i
                return i
            }()
            draw(item)
        }
        ask(s.waiting.first { $0.asksUs })
    }

    // MARK: Menu bar

    private func draw(_ item: NSStatusItem) {
        let image = NSImage(systemSymbolName: isAway ? "laptopcomputer.and.arrow.down" : "laptopcomputer", accessibilityDescription: "PharOS Connect")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        item.button?.title = linked.map(\.name).joined(separator: ", ")
    }

    private final class Entry: NSMenuItem {
        private let work: () -> Void
        init(_ title: String, on: Bool = false, _ work: @escaping () -> Void) {
            self.work = work
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
            state = on ? .on : .off
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func run() { work() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for d in linked {
            menu.addItem(.sectionHeader(title: d.name))
            menu.addItem(Entry(String(localized: "Disconnect")) { [self] in wish(.unlink, d.id) })
        }
        menu.addItem(.separator())
        menu.addItem(Entry(String(localized: "Share Clipboard"), on: status.clipboard) { [self] in wish(.clipboard, on: !status.clipboard) })
        menu.addItem(.separator())
        menu.addItem(Entry(String(localized: "PharOS Connect Settings…")) { Agent.openLighthouse() })
    }

    private static func openLighthouse() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: WT.appBundleID) else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: WT.appBundleID).isEmpty
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + (running ? 0.2 : 2.5)) {
                DistributedNotificationCenter.default().postNotificationName(.init(Connect.openSettingsNotification), object: nil, userInfo: nil, deliverImmediately: true)
            }
        }
    }

    // MARK: The question of another computer

    private func ask(_ d: ConnectStatus.Device?) {
        let new = d.map { $0.id + $0.code } ?? ""
        guard new != asked else { return }
        asked = new
        question?.close()
        question = nil
        guard let d else { return }
        let host = NSHostingView(rootView: QuestionView(device: d) { [self] r in wish(r, d.id) })
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.contentView = host
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let f = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: f.maxX - host.frame.width - 16, y: f.maxY - host.frame.height - 16)) }
        p.orderFrontRegardless()
        question = p
    }

    private func wish(_ r: ConnectRequest, _ id: String = "", on: Bool = false, side: ConnectSide? = nil, offset: Int = 0) {
        center.queue.async { [center] in center.handle(r, id: id, on: on, side: side, offset: offset) }
    }

    /// The microphone or camera for the other computers: macOS asks once, afterwards only System Settings can change it.
    private func ask(_ what: AVMediaType) {
        if AVCaptureDevice.authorizationStatus(for: what) == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(what == .audio ? "Microphone" : "Camera")")!)
        } else {
            AVCaptureDevice.requestAccess(for: what) { [sound, center] _ in sound.look(); center.queue.async { center.tell() } }
        }
    }

    // MARK: Control socket

    private func serve() {
        server.onAccept = { [unowned self] c in
            // Only our own user (the socket file is 0600 too).
            guard c.peerUID == getuid() else { c.close(); return }
            let key = ObjectIdentifier(c)
            c.onLine = { d in
                guard let m = JSONValue.parse(d), let r = m["do"]?.stringValue.flatMap(ConnectRequest.init) else { return }
                DispatchQueue.main.async { [self] in
                    guests[key] = c
                    switch r {
                    case .status: allowed()
                    case .quit: NSApp.terminate(nil)
                    // Shows Apple's own window, with the way to System Settings.
                    case .permission: _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    case .hearing: ask(.audio)
                    case .seeing: ask(.video)
                    default: wish(r, m["id"]?.stringValue ?? "", on: m["on"]?.boolValue ?? false, side: m["side"]?.stringValue.flatMap(ConnectSide.init), offset: m["offset"]?.intValue ?? 0)
                    }
                }
            }
            c.onClose = { DispatchQueue.main.async { [self] in guests[key] = nil } }
            c.start()
        }
        _ = server.start()
    }

    func shutDown() {
        // Our mouse comes home and nothing stays pressed over there or here.
        center.queue.sync { center.close() }
        sound.close()
        server.stop()
        try? FileManager.default.removeItem(at: Connect.stagingDir)
    }
}

/// "… wants to connect": the same six numbers stand on the other computer.
struct QuestionView: View {
    var device: ConnectStatus.Device
    var answer: (ConnectRequest) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: device.kind == "mac" ? "macbook" : "laptopcomputer").font(.system(size: 24)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("“\(device.name)” wants to connect").font(.system(size: 13.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text("Both computers would share mouse, keyboard, clipboard and files.").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 10) {
                Text(device.code.prefix(3) + " " + device.code.suffix(3)).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().fixedSize()
                Text("Accept only if the other computer shows the same code.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Block") { answer(.block) }
                Spacer()
                Button("Decline") { answer(.reject) }
                Button("Accept") { answer(.accept) }.buttonStyle(.borderedProminent)
            }
        }
        .tint(Color(red: 0.52, green: 0.42, blue: 1))
        .padding(16)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.1)))
        .preferredColorScheme(.dark)
        .environment(\.locale, LiveLanguage.locale)
    }
}
