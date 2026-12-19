import AppKit
import Virtualization
import LighthouseKit

/// One running lab Mac in a window: the screen, a slim bar on top (what is happening, the time jump, finish) and the
/// lab's own network behind it.
final class LabSession: NSObject, VZVirtualMachineDelegate, NSWindowDelegate {
    let files: LabMachine.Files
    let stack: LabStack
    let window: NSWindow
    let view = VZVirtualMachineView()
    private(set) var vm: VZVirtualMachine!
    private let status = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    let bar = NSStackView()
    var onStopped: (_ error: Error?) -> Void = { _ in }
    var onCloseRequest: () -> Bool = { true }
    private(set) var running = false

    init(files: LabMachine.Files, stack: LabStack, title: String) throws {
        self.files = files
        self.stack = stack
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 868), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        let cable = try stack.start()
        vm = VZVirtualMachine(configuration: try LabMachine.configuration(files, network: VZFileHandleNetworkDeviceAttachment(fileHandle: cable)))
        vm.delegate = self
        view.virtualMachine = vm
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = false

        status.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        let texts = NSStackView(views: [status, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.orientation = .horizontal
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        bar.addArrangedSubview(texts)
        bar.addArrangedSubview(NSView())

        let root = NSView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(view)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor), bar.heightAnchor.constraint(equalToConstant: 52),
            view.topAnchor.constraint(equalTo: bar.bottomAnchor), view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: root.trailingAnchor), view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window.contentView = root
        window.title = title
        if ProcessInfo.processInfo.environment["WT_LAB_DEV"] == "1" {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("io.watchtower.lab.type"), object: nil, queue: .main) { [weak self] n in
                guard let self, let text = n.object as? String else { return }
                LabKeyboard.type(text, into: self.view, window: self.window)
            }
        }
        window.delegate = self
        window.contentAspectRatio = NSSize(width: 2560, height: 1664 + 52 * 2)
        window.setFrameAutosaveName("LighthouseLabWindow")
        if !window.setFrameUsingName("LighthouseLabWindow") { window.center() }
    }

    func setStatus(_ s: String, _ d: String = "") {
        status.stringValue = s
        detail.stringValue = d
    }

    func addButton(_ title: String, symbol: String? = nil, prominent: Bool = false, action: @escaping () -> Void) -> NSButton {
        let b = ClosureButton(title: title, action: action)
        if let symbol { b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); b.imagePosition = .imageLeading }
        if prominent { b.keyEquivalent = "\r"; b.bezelColor = .controlAccentColor }
        bar.addArrangedSubview(b)
        return b
    }

    func start() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        vm.start { [weak self] r in
            guard let self else { return }
            if case .failure(let e) = r { self.onStopped(e) } else { self.running = true }
        }
    }

    /// Asks the lab Mac to shut down like a person would; forces it off after `timeout`.
    func shutDown(timeout: Double = 60, _ done: @escaping () -> Void) {
        guard running else { done(); return }
        var finished = false
        let finish = { if !finished { finished = true; done() } }
        stoppedHook = finish
        if vm.canRequestStop {
            try? vm.requestStop()
            // macOS answers the power button with "Shut down now?": its default button is Shut Down. Press Return
            // once, so the lab Mac shuts down cleanly (cutting the power could lose its last writes).
            for delay in [2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !finished, self.running else { return }
                    LabKeyboard.type("\n", into: self.view, window: self.window)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !finished, self.running else { return }
            self.vm.stop { _ in DispatchQueue.main.async { self.running = false; finish() } }
        }
    }
    private var stoppedHook: (() -> Void)?

    /// Moves the lab Mac's clock forward: its time server answers with the new time, and a short cable unplug makes
    /// macOS ask again at once.
    func jumpTime(_ seconds: Double) {
        stack.q.sync { stack.config.timeOffset += seconds }
        guard let dev = vm.networkDevices.first else { return }
        dev.attachment = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let cable = try? self.stack.reconnect() else { return }
            dev.attachment = VZFileHandleNetworkDeviceAttachment(fileHandle: cable)
        }
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        running = false
        if let h = stoppedHook { stoppedHook = nil; h() } else { onStopped(nil) }
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        running = false
        if let h = stoppedHook { stoppedHook = nil; h() } else { onStopped(error) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { onCloseRequest() }
}

/// An NSButton that runs a closure.
final class ClosureButton: NSButton {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        self.action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

/// Typing into the lab Mac with real key codes for its Turkish Q keyboard (development aid: `WT_LAB_DEV=1` makes the lab
/// listen for the distributed notification `io.watchtower.lab.type`, whose object is the text; never on otherwise).
enum LabKeyboard {
    // (key code, shift, option) for the Turkish Q layout.
    static let map: [Character: (UInt16, Bool, Bool)] = {
        var m: [Character: (UInt16, Bool, Bool)] = [:]
        let letters: [(Character, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
            ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("ı", 34), ("p", 35),
            ("l", 37), ("j", 38), ("i", 39), ("k", 40), ("ş", 41), ("n", 45), ("m", 46), ("ğ", 33), ("ü", 30), ("ö", 43), ("ç", 47)]
        for (c, k) in letters {
            m[c] = (k, false, false)
            let up: Character = c == "i" ? "İ" : c == "ı" ? "I" : Character(String(c).uppercased(with: Locale(identifier: "tr_TR")))
            m[up] = (k, true, false)
        }
        let digits: [(Character, UInt16)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("9", 25), ("7", 26), ("8", 28), ("0", 29)]
        for (c, k) in digits { m[c] = (k, false, false) }
        let shifted: [(Character, UInt16)] = [("!", 18), ("'", 19), ("+", 21), ("%", 23), ("&", 22), ("/", 26), ("(", 28), (")", 25), ("=", 29),
                                              ("?", 27), ("_", 24), (";", 42), (":", 44)]
        for (c, k) in shifted { m[c] = (k, true, false) }
        m["*"] = (27, false, false); m["-"] = (24, false, false); m["."] = (44, false, false); m[","] = (42, false, false)
        m[" "] = (49, false, false); m["\n"] = (36, false, false); m["\t"] = (48, false, false); m["\u{8}"] = (51, false, false)
        m["@"] = (12, false, true); m["\""] = (50, false, false)
        return m
    }()

    static func type(_ text: String, into view: NSView, window: NSWindow) {
        var delay = 0.0
        for ch in text {
            guard let (code, shift, opt) = map[ch] else { continue }
            // With the left-key device bits (NX_DEVICELSHIFTKEYMASK 0x2, NX_DEVICELALTKEYMASK 0x20): the lab Mac reads those.
            var flags: NSEvent.ModifierFlags = []
            if shift { flags.formUnion(NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x2)) }
            if opt { flags.formUnion(NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                func mod(_ on: Bool) {
                    var f: NSEvent.ModifierFlags = []
                    if on { f = flags }
                    let code: UInt16 = shift ? 56 : 58
                    if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                isARepeat: false, keyCode: code) { view.flagsChanged(with: e) }
                }
                if !flags.isEmpty { mod(true) }
                defer { if !flags.isEmpty { mod(false) } }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: String(ch),
                                                charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: code) {
                        if type == .keyDown { view.keyDown(with: e) } else { view.keyUp(with: e) }
                    }
                }
            }
            delay += 0.06
        }
    }
}
