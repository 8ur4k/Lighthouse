import Foundation
import Carbon.HIToolbox
import WatchtowerReplayKit

/// Global shortcuts through Carbon's `RegisterEventHotKey`: work in every app, need no Accessibility permission.
@MainActor
final class Hotkeys {
    static let shared = Hotkeys()
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var installed = false
    /// Shortcuts that macOS or another app already holds.
    private(set) var failed: [UInt32] = []

    private func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard st == noErr else { return st }
            let n = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { Hotkeys.shared.actions[n]?() } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Replaces all shortcuts. Returns the ids that could not be registered (taken by something else).
    @discardableResult
    func set(_ list: [(UInt32, ReplayHotkey, () -> Void)]) -> [UInt32] {
        install()
        for (_, r) in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        actions.removeAll()
        failed.removeAll()
        for (id, key, action) in list {
            var ref: EventHotKeyRef?
            let hid = EventHotKeyID(signature: OSType(0x5754_5250), id: id)   // 'WTRP'
            let st = RegisterEventHotKey(key.keyCode, key.modifiers, hid, GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let ref {
                refs[id] = ref
                actions[id] = action
            } else {
                failed.append(id)
            }
        }
        return failed
    }
}
