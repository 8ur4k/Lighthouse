import AppKit
import Virtualization
import WatchtowerKit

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
        window.delegate = self
        window.contentAspectRatio = NSSize(width: 2560, height: 1664 + 52 * 2)
        window.setFrameAutosaveName("WatchtowerLabWindow")
        if !window.setFrameUsingName("WatchtowerLabWindow") { window.center() }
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
        if vm.canRequestStop { try? vm.requestStop() }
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
