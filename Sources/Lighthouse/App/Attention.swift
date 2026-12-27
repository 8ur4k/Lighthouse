import Foundation
import AppKit

/// Something a section needs from the user before it can work (a permission, the helper, free space…).
/// Shown as a mark at the end of the section's sidebar row and as a strip at the very top of the section, so a missing
/// permission is seen without opening every screen. `stopped`: the feature does not run until it is fixed (it never
/// carries on half working without saying so); `limited`: it runs, but part of it is missing.
struct AttentionItem: Identifiable {
    enum Level: Int, Comparable {
        case limited, stopped
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    struct Action {
        var title: String
        var prominent = false
        var run: @MainActor () -> Void
    }

    var id: String
    var section: AppSection
    var level: Level
    var symbol: String
    var title: String
    var detail: String
    var actions: [Action] = []
}

extension AppModel {
    /// Every open item, worst first. Computed from observed state, so views reading it update by themselves.
    var attention: [AttentionItem] {
        var list: [AttentionItem] = []
        let p = permissions

        // Helper service (root): per-app blocks/limits, rules and the Install Detective's "who wrote it".
        if !WT.isDemo {
            switch helper.status {
            case .notInstalled, .failed:
                let install = AttentionItem.Action(title: String(localized: "Install Helper Service"), prominent: true) {
                    Task { _ = await AppModel.shared.helper.install() }
                }
                list.append(AttentionItem(id: "helper-rules", section: .rules, level: .stopped, symbol: "lock.trianglebadge.exclamationmark",
                                          title: String(localized: "Rules are not applied: the helper service is not running"),
                                          detail: String(localized: "Blocks, speed limits and domain blocks are applied by Lighthouse's helper service. Until it runs, no rule has any effect."),
                                          actions: [install]))
                list.append(AttentionItem(id: "helper-network", section: .network, level: .limited, symbol: "lock.trianglebadge.exclamationmark",
                                          title: String(localized: "The helper service is not running"),
                                          detail: String(localized: "Traffic is still shown, but blocking or limiting an app and watching its packets need the helper service."),
                                          actions: [install]))
            default: break
            }
        }

        // Install Detective: undo copies and the exact "who wrote it" (Endpoint Security) need the helper's Full Disk Access.
        if installs.helperFullDiskAccess == false {
            list.append(AttentionItem(id: "installs-fda", section: .installs, level: .stopped, symbol: "externaldrive.badge.exclamationmark",
                                      title: String(localized: "Install Detective is paused: Full Disk Access needed"),
                                      detail: String(localized: "No installation is recorded until \"io.lighthouse.helper\" has Full Disk Access: without it nothing an installation deletes or replaces could be put back. In the list that opens, press +, then drag in the file Finder shows (or choose it). Recording starts working again by itself."),
                                      actions: [
                                        .init(title: String(localized: "Open Full Disk Access Settings"), prominent: true) { AppModel.shared.installs.openFullDiskAccessSettings() },
                                        .init(title: String(localized: "Check Again")) { Task { await AppModel.shared.installs.checkFullDiskAccess() } },
                                      ]))
        }

        if p.fullDiskAccess == .denied {
            list.append(AttentionItem(id: "storage-fda", section: .storage, level: .limited, symbol: "lock.shield",
                                      title: String(localized: "Full Disk Access not granted"),
                                      detail: String(localized: "Mail, Messages, Safari and some system folders can't be read; their size is counted as \"inaccessible\". Turn on \"Lighthouse\" itself in the list (\"io.lighthouse.helper\" is the helper service, a separate entry for Install Detective); if it is not there, press + and choose Lighthouse in Applications."),
                                      actions: [.init(title: String(localized: "Open Settings"), prominent: true) { PermissionCenter.openSettings("fda") },
                                                .init(title: String(localized: "Check Again")) { AppModel.shared.permissions.refresh(); AppModel.shared.evaluate() }]))
        }

        if mixer.permission == .denied {
            list.append(AttentionItem(id: "sound-capture", section: .sound, level: .stopped, symbol: "speaker.slash.fill",
                                      title: String(localized: "Sound Mixer is stopped: audio recording permission needed"),
                                      detail: String(localized: "To set each app's volume separately, give Lighthouse macOS's \"System audio recording\" permission. The sound is never recorded anywhere, only played again."),
                                      actions: [.init(title: String(localized: "Open Settings"), prominent: true) { AppModel.shared.mixer.openPrivacySettings() }]))
        }

        if isInstalled(.wheel) && wheel.config.enabled && !wheel.permitted {
            list.append(AttentionItem(id: "wheel-accessibility", section: .wheel, level: .stopped, symbol: "computermouse.fill",
                                      title: String(localized: "Mouse Wheel is not working: Accessibility permission needed"),
                                      detail: String(localized: "macOS lets an app change scrolling only with this permission. Turn on “Lighthouse” in System Settings › Privacy & Security › Accessibility; it starts by itself a few seconds later."),
                                      actions: [.init(title: String(localized: "Allow…"), prominent: true) { AppModel.shared.wheel.requestPermission() }]))
        }

        if p.bluetooth == .denied {
            list.append(AttentionItem(id: "devices-bluetooth", section: .devices, level: .limited, symbol: "antenna.radiowaves.left.and.right.slash",
                                      title: String(localized: "Bluetooth permission not given"),
                                      detail: String(localized: "Bluetooth devices nearby, the radar and tracker warnings need it."),
                                      actions: [.init(title: String(localized: "Open Settings"), prominent: true) { PermissionCenter.openSettings("bluetooth") }]))
        }

        list += replayAttention

        if connect.needsPermission {
            list.append(AttentionItem(id: "connect-accessibility", section: .connect, level: .stopped, symbol: AppSection.connect.symbol,
                                      title: String(localized: "PharOS Connect is not working: Accessibility permission needed"),
                                      detail: String(localized: "macOS lets a program share mouse and keyboard only with this permission. Turn on “Lighthouse Connect” in System Settings › Privacy & Security › Accessibility; it starts by itself a moment later."),
                                      actions: [.init(title: String(localized: "Allow…"), prominent: true) { AppModel.shared.connect.send(.permission) }]))
        }

        if connect.needsSound {
            let update = connect.soundUpdateAvailable
            list.append(AttentionItem(id: "connect-sound", section: .connect, level: .stopped, symbol: "hifispeaker.fill",
                                      title: update ? String(localized: "Shared sound needs an update") : String(localized: "Shared sound is not set up yet"),
                                      detail: String(localized: "The speakers and microphones of your other computers can only be used on this Mac once this is done. macOS asks for your password, and sound stops for a moment."),
                                      actions: [.init(title: update ? String(localized: "Update…") : String(localized: "Set Up…"), prominent: true) { Task { await AppModel.shared.connect.installSound() } }]
                                        + (update ? [] : [.init(title: String(localized: "Don't Use")) { AppModel.shared.connect.soundDeclined = true }])))
        }
        if connect.needsMicrophone {
            list.append(AttentionItem(id: "connect-microphone", section: .connect, level: .stopped, symbol: "mic.slash.fill",
                                      title: String(localized: "This Mac's microphone cannot be shared: permission needed"),
                                      detail: String(localized: "macOS does not let “Lighthouse Connect” use the microphone yet. It is only used while an app on a connected computer listens."),
                                      actions: [.init(title: String(localized: "Allow…"), prominent: true) { AppModel.shared.connect.send(.hearing) },
                                                .init(title: String(localized: "Don't Share Microphone")) { AppModel.shared.connect.send(.microphone, on: false) }]))
        }

        if connect.needsCamera {
            list.append(AttentionItem(id: "connect-camera", section: .connect, level: .stopped, symbol: "video.slash.fill",
                                      title: String(localized: "This Mac's camera cannot be shared: permission needed"),
                                      detail: String(localized: "macOS does not let “Lighthouse Connect” use the camera yet. It is only used while an app on a connected PharOS computer looks through it."),
                                      actions: [.init(title: String(localized: "Allow…"), prominent: true) { AppModel.shared.connect.send(.seeing) },
                                                .init(title: String(localized: "Don't Share Camera")) { AppModel.shared.connect.send(.camera, on: false) }]))
        }

        if dpi.status.safeMode {
            list.append(AttentionItem(id: "dpi-safe", section: .dpi, level: .stopped, symbol: "shield.slash.fill",
                                      title: String(localized: "DPI Bypass is in safe mode"),
                                      detail: dpi.status.safeReason ?? String(localized: "The bypass stopped itself after a check failed; connections go directly."),
                                      actions: [.init(title: String(localized: "Try Again"), prominent: true) { AppModel.shared.dpi.setEnabled(true) }]))
        }
        return list.sorted { $0.level > $1.level }
    }

    private var replayAttention: [AttentionItem] {
        let r = replay
        guard r.isRunning else { return [] }
        let s = r.status
        var list: [AttentionItem] = []
        let openSettings = AttentionItem.Action(title: String(localized: "Open Settings"), prominent: true) { AppModel.shared.replay.requestPermissions() }
        switch s.state {
        case "noPermission":
            list.append(AttentionItem(id: "replay-screen", section: .replay, level: .stopped, symbol: "rectangle.dashed.badge.record",
                                      title: String(localized: "Replay Buffer is stopped: screen recording permission needed"),
                                      detail: String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Screen & System Audio Recording. Recording starts on its own a few seconds after permission is given."),
                                      actions: [.init(title: String(localized: "Allow…"), prominent: true) { AppModel.shared.replay.requestPermissions() }]))
        case "noMicPermission":
            list.append(AttentionItem(id: "replay-mic", section: .replay, level: .stopped, symbol: "mic.slash.fill",
                                      title: String(localized: "Replay Buffer is stopped: microphone permission needed"),
                                      detail: String(localized: "The microphone is on in Replay Buffer, but macOS does not let it be recorded. Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Microphone, or switch the microphone off. Recording starts again by itself."),
                                      actions: [openSettings,
                                                .init(title: String(localized: "Turn Off Microphone")) { AppModel.shared.replay.update { $0.micEnabled = false } }]))
        case "lowDisk":
            list.append(AttentionItem(id: "replay-disk", section: .replay, level: .stopped, symbol: "internaldrive.fill",
                                      title: String(localized: "Recording stopped because the disk is full"),
                                      detail: String(localized: "Recording resumes on its own once free space is above \(String(r.config.minFreeGB)) GB.")))
        case "failed":
            list.append(AttentionItem(id: "replay-failed", section: .replay, level: .stopped, symbol: "exclamationmark.triangle.fill",
                                      title: String(localized: "Replay Buffer could not start recording"),
                                      detail: s.message ?? String(localized: "It tries again by itself every few seconds.")))
        default:
            // An older service records without the microphone when its permission is missing.
            if r.config.micEnabled && s.micPermission == "denied" {
                list.append(AttentionItem(id: "replay-mic", section: .replay, level: .limited, symbol: "mic.slash.fill",
                                          title: String(localized: "Microphone permission not given"),
                                          detail: String(localized: "Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Microphone."),
                                          actions: [openSettings]))
            }
        }
        if r.config.directAudio && r.config.systemAudio && s.audioCapturePermission == "denied" {
            list.append(AttentionItem(id: "replay-audio", section: .replay, level: .limited, symbol: "speaker.slash.fill",
                                      title: String(localized: "System audio recording permission not given"),
                                      detail: String(localized: "Replay records the sound through screen recording for now, so the Sound Mixer pauses while Replay runs. Turn on “Lighthouse Replay” in System Settings › Privacy & Security › Screen & System Audio Recording › System Audio Recording Only."),
                                      actions: [openSettings]))
        }
        if !s.hotkeyFailed.isEmpty {
            list.append(AttentionItem(id: "replay-hotkey", section: .replay, level: .limited, symbol: "keyboard.badge.exclamationmark",
                                      title: String(localized: "Shortcut unavailable"),
                                      detail: String(localized: "macOS or another app uses the key combination you chose. Choose another one.")))
        }
        // A module that is not installed needs nothing.
        return list.filter { isAvailable($0.section) }
    }

    func attention(for section: AppSection) -> [AttentionItem] { attention.filter { $0.section == section } }

    /// A notification when a feature newly stops for want of something, so it is not found only by opening the screen.
    /// Called from the 5 s evaluation; each item notifies once per appearance (and not again within 6 hours).
    func notifyNewAttention() {
        guard !WT.isDemo else { return }
        let stopped = attention.filter { $0.level == .stopped }
        let ids = Set(stopped.map(\.id))
        defer { attentionNotified = ids }
        for item in stopped where !attentionNotified.contains(item.id) {
            Notifier.shared.send(id: "attention-\(item.section.rawValue)-\(item.id)", title: item.title, body: item.detail, cooldown: 6 * 3600)
        }
    }
}
