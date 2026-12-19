import Foundation
import AVFoundation
import Carbon.HIToolbox
import LighthouseKit

/// Identifiers and locations of the Replay Buffer service (`io.watchtower.replay`): a user-level launchd agent (a small
/// menu bar app, `Lighthouse Replay.app`) that keeps the last minutes of the screen on disk. It is installed, disabled
/// and removed on its own, starts at login and works whether or not the Lighthouse app runs. Everything lives in the
/// user's own folders, so no administrator prompt is ever needed.
public enum Replay {
    public static let label = "io.watchtower.replay"
    /// Control protocol version (the app calls an older installed service "outdated").
    public static let version = 1
    /// Build of the service code. Raise it whenever the service changes: the app then offers "Update".
    public static let serviceBuild = 13

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    /// Program, settings, buffer and control socket: one folder, removed as a whole on uninstall.
    public static var supportDir: URL { home.appendingPathComponent("Library/Application Support/Watchtower Replay", isDirectory: true) }
    public static var bundleURL: URL { supportDir.appendingPathComponent("Lighthouse Replay.app", isDirectory: true) }
    /// The bundle's name before the rename (service build ≤ 12); an update removes it.
    public static var legacyBundleURL: URL { supportDir.appendingPathComponent("Watchtower Replay.app", isDirectory: true) }
    public static var executableURL: URL { bundleURL.appendingPathComponent("Contents/MacOS/LighthouseReplay") }
    public static var plistURL: URL { home.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    public static var configURL: URL { supportDir.appendingPathComponent("settings.json") }
    public static var socketPath: String { supportDir.appendingPathComponent("control.sock").path }
    public static var bufferDir: URL { supportDir.appendingPathComponent("buffer", isDirectory: true) }
    public static var disabledMarker: URL { supportDir.appendingPathComponent("service-disabled") }
    public static var logURL: URL { home.appendingPathComponent("Library/Logs/Watchtower/replay.log") }
    /// ~/Movies/Lighthouse Replay. Before the rename it was ~/Movies/Watchtower Replay: the service (build ≥ 13) renames it at
    /// start (`migrateLegacyRecordings`); until then the old folder is used, so clips never seem to vanish.
    public static var defaultRecordingsDir: URL {
        let current = home.appendingPathComponent("Movies/Lighthouse Replay", isDirectory: true)
        if !FileManager.default.fileExists(atPath: current.path), FileManager.default.fileExists(atPath: legacyRecordingsDir.path) { return legacyRecordingsDir }
        return current
    }
    public static var legacyRecordingsDir: URL { home.appendingPathComponent("Movies/Watchtower Replay", isDirectory: true) }
    public static func migrateLegacyRecordings() {
        let fm = FileManager.default
        let current = home.appendingPathComponent("Movies/Lighthouse Replay", isDirectory: true)
        guard !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacyRecordingsDir.path) else { return }
        try? fm.moveItem(at: legacyRecordingsDir, to: current)
    }
    /// Other traces macOS keeps for the bundle identifier (removed on uninstall).
    public static var traces: [URL] {
        ["Library/Preferences/\(label).plist", "Library/Caches/\(label)", "Library/HTTPStorages/\(label)",
         "Library/Saved Application State/\(label).savedState", "Library/WebKit/\(label)"].map { home.appendingPathComponent($0) }
    }

    /// Posted by the service (distributed notification) when the user asks for the settings in the Lighthouse app.
    public static let openSettingsNotification = "io.watchtower.replay.open-settings"
    public static let sampleRate = 48_000.0
}

public enum ReplayCmd {
    public static let hello = "hello"
    public static let getConfig = "getConfig"
    public static let setConfig = "setConfig"
    public static let subscribe = "subscribe"
    public static let save = "save"
    public static let openEditor = "openEditor"
    public static let requestPermissions = "requestPermissions"
    public static let quit = "quit"
}

public enum ReplayEvent {
    public static let status = "status"
}

// MARK: - Hotkeys

/// A global shortcut in Carbon terms (virtual key code + Carbon modifier mask), registered by the service with
/// `RegisterEventHotKey` (needs no Accessibility permission).
public struct ReplayHotkey: Codable, Hashable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
    /// ⌥F10, like the well-known "instant replay" shortcut.
    public static let defaultSave = ReplayHotkey(keyCode: UInt32(kVK_F10), modifiers: UInt32(optionKey))

    public var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    /// Function keys and other non-character keys may stand alone; a letter alone would swallow normal typing.
    public var isUsable: Bool { modifiers != 0 || Self.special[Int(keyCode)] != nil && !Self.typingKeys.contains(Int(keyCode)) }

    private static let typingKeys: Set<Int> = [kVK_Space, kVK_Return, kVK_Tab, kVK_Delete, kVK_ForwardDelete, kVK_Escape,
                                                kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
    private static let special: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_Space: String(localized: "Space"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "Help",
        kVK_ANSI_Keypad0: "Num0", kVK_ANSI_Keypad1: "Num1", kVK_ANSI_Keypad2: "Num2", kVK_ANSI_Keypad3: "Num3",
        kVK_ANSI_Keypad4: "Num4", kVK_ANSI_Keypad5: "Num5", kVK_ANSI_Keypad6: "Num6", kVK_ANSI_Keypad7: "Num7",
        kVK_ANSI_Keypad8: "Num8", kVK_ANSI_Keypad9: "Num9", kVK_ANSI_KeypadEnter: "Num↩",
    ]

    public static func keyName(_ code: UInt32) -> String {
        if let s = special[Int(code)] { return s }
        // The character this key types on the current keyboard layout (Turkish Q/F and others).
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let status = data.withUnsafeBytes { p -> OSStatus in
                guard let layout = p.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
                return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                      OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
            }
            if status == noErr, len > 0 {
                let s = String(utf16CodeUnits: chars, count: len).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { return s.uppercased(with: Locale.current) }
            }
        }
        return "#\(code)"
    }

    /// NSEvent modifier flags (raw value) → Carbon mask.
    public static func carbonModifiers(cocoa flags: UInt) -> UInt32 {
        var m: UInt32 = 0
        if flags & (1 << 18) != 0 { m |= UInt32(controlKey) }
        if flags & (1 << 19) != 0 { m |= UInt32(optionKey) }
        if flags & (1 << 17) != 0 { m |= UInt32(shiftKey) }
        if flags & (1 << 20) != 0 { m |= UInt32(cmdKey) }
        return m
    }
}

// MARK: - Settings

public enum ReplayAppAction: String, Codable, Sendable, CaseIterable {
    /// The app's windows are covered (blurred / pixelated / black) wherever they are visible.
    case censor
    /// The app's windows are left out of the picture entirely, as if they were not there.
    case hide
    public var title: String { self == .censor ? String(localized: "Censor") : String(localized: "Hide") }
}

/// An app in one of the lists. Matched by bundle identifier (what ScreenCaptureKit reports); the path is for the icon.
public struct ReplayApp: Codable, Hashable, Sendable, Identifiable {
    public var bundleID: String
    public var name: String
    public var path: String
    public var id: String { bundleID }
    public init(bundleID: String, name: String, path: String) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
    }
}

public struct ReplayAppRule: Codable, Hashable, Sendable, Identifiable {
    public var app: ReplayApp
    public var action: ReplayAppAction
    public var id: String { app.bundleID }
    public init(app: ReplayApp, action: ReplayAppAction) {
        self.app = app
        self.action = action
    }
}

public enum ReplayAppMode: String, Codable, Sendable, CaseIterable {
    /// The whole screen, minus the apps in `rules` (censored or hidden).
    case all
    /// Only the apps in `included`; everything else is as if it did not exist (picture and sound).
    case include
}

public enum ReplayCensorStyle: String, Codable, Sendable, CaseIterable {
    case blur, pixelate, black
    public var title: String {
        switch self {
        case .blur: return String(localized: "Blurred")
        case .pixelate: return String(localized: "Pixelated")
        case .black: return String(localized: "Black")
        }
    }
}

public enum ReplayResolution: String, Codable, Sendable, CaseIterable {
    case native, p2160, p1440, p1080, p720, p480
    public var title: String {
        switch self {
        case .native: return String(localized: "The display's own resolution")
        case .p2160: return "2160p (4K)"
        case .p1440: return "1440p"
        case .p1080: return "1080p"
        case .p720: return "720p"
        case .p480: return "480p"
        }
    }
    public var maxHeight: Int? {
        switch self {
        case .native: return nil
        case .p2160: return 2160
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }
    /// Output size for a source of `w`×`h` pixels: never upscaled, aspect kept, even sides (encoders need them).
    public func size(forSource w: Int, _ h: Int) -> (width: Int, height: Int) {
        ReplayVideo.fit(width: w, height: h, maxHeight: maxHeight)
    }
}

public enum ReplayQuality: String, Codable, Sendable, CaseIterable {
    case low, medium, high, ultra
    public var title: String {
        switch self {
        case .low: return String(localized: "Low")
        case .medium: return String(localized: "Fair")
        case .high: return String(localized: "High")
        case .ultra: return String(localized: "Highest")
        }
    }
    /// Bits per pixel per frame for H.264 (HEVC needs about 35 % less for the same picture).
    var bitsPerPixel: Double {
        switch self {
        case .low: return 0.035
        case .medium: return 0.06
        case .high: return 0.10
        case .ultra: return 0.17
        }
    }
}

public enum ReplayCodec: String, Codable, Sendable, CaseIterable {
    case hevc, h264
    public var title: String { self == .hevc ? String(localized: "HEVC (H.265) — smaller file") : String(localized: "H.264 — most compatible") }
    public var avCodec: AVVideoCodecType { self == .hevc ? .hevc : .h264 }
}

public enum ReplayContainer: String, Codable, Sendable, CaseIterable {
    case mp4, mov
    public var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    public var ext: String { rawValue }
}

public enum ReplayNoise: String, Codable, Sendable, CaseIterable {
    case off, auto, manual
    public var title: String {
        switch self {
        case .off: return String(localized: "Off")
        case .auto: return String(localized: "Automatic")
        case .manual: return "Elle"
        }
    }
}

public struct ReplayMic: Codable, Hashable, Sendable, Identifiable {
    /// AVCaptureDevice unique ID (stays the same across reconnects).
    public var uid: String
    public var name: String
    public var id: String { uid }
    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public struct ReplayConfig: Codable, Equatable, Sendable {
    /// The buffer is running (the service itself stays installed when this is off).
    public var enabled = true
    public var bufferSeconds = 300
    /// nil: the main display.
    public var displayID: UInt32? = nil
    public var resolution: ReplayResolution = .p1440
    public var fps = 60
    public var quality: ReplayQuality = .high
    public var codec: ReplayCodec = .hevc
    public var container: ReplayContainer = .mp4
    public var showCursor = true

    public var appMode: ReplayAppMode = .all
    public var rules: [ReplayAppRule] = []
    public var included: [ReplayApp] = []
    public var censorStyle: ReplayCensorStyle = .blur

    public var systemAudio = true
    public var micEnabled = false
    /// Highest priority first. The first one that is connected is used, switching on connect / disconnect.
    public var micPriority: [ReplayMic] = []
    /// No listed microphone connected (or the list is empty): use the system's default input.
    public var micFallbackToDefault = true
    public var noise: ReplayNoise = .auto
    /// Manual: voice isolation strength (0–100 %), noise gate threshold, low-cut filter.
    public var isolationPercent = 80.0
    public var gateDB = -55.0
    public var highPass = true
    public var micGainDB = 0.0
    public var systemGainDB = 0.0

    public var saveHotkey: ReplayHotkey? = .defaultSave
    public var toggleHotkey: ReplayHotkey? = nil
    public var notify = true
    public var sound = true
    public var notifyMicSwitch = true
    public var pauseWhenLocked = true
    public var showMenuBarIcon = true
    public var minFreeGB = 5
    /// Empty: ~/Movies/Lighthouse Replay.
    public var recordingsPath = ""

    public init() {}

    public var recordingsDir: URL {
        recordingsPath.isEmpty ? Replay.defaultRecordingsDir : URL(fileURLWithPath: (recordingsPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    public static let fpsChoices = [24, 30, 60, 120]
    public static let durationChoices = [15, 30, 60, 120, 180, 300, 600, 900, 1800, 3600, 7200]

    public func sanitized() -> ReplayConfig {
        var c = self
        c.bufferSeconds = min(max(c.bufferSeconds, 10), 8 * 3600)
        c.fps = min(max(c.fps, 10), 120)
        c.isolationPercent = min(max(c.isolationPercent, 0), 100)
        c.gateDB = min(max(c.gateDB, -90), -10)
        c.micGainDB = min(max(c.micGainDB, -20), 20)
        c.systemGainDB = min(max(c.systemGainDB, -20), 20)
        c.minFreeGB = min(max(c.minFreeGB, 1), 500)
        var seen = Set<String>()
        c.rules = c.rules.filter { seen.insert($0.id).inserted }
        seen.removeAll()
        c.included = c.included.filter { seen.insert($0.id).inserted }
        seen.removeAll()
        c.micPriority = c.micPriority.filter { seen.insert($0.uid).inserted }
        if let h = c.saveHotkey, !h.isUsable { c.saveHotkey = nil }
        if let h = c.toggleHotkey, !h.isUsable || h == c.saveHotkey { c.toggleHotkey = nil }
        return c
    }

    /// Settings that change the encoded video: segments written with other settings cannot be joined, so the buffer
    /// starts over when one of them changes.
    public func videoSignature(display: String) -> String {
        "\(display)|\(resolution.rawValue)|\(fps)|\(quality.rawValue)|\(codec.rawValue)"
    }

    /// Reads settings written by any build: keys a newer build added keep their defaults, unknown keys are ignored.
    public static func load(from url: URL) -> ReplayConfig {
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defData = try? JSONEncoder().encode(ReplayConfig()),
              var merged = try? JSONSerialization.jsonObject(with: defData) as? [String: Any] else { return ReplayConfig() }
        for (k, v) in stored where merged.keys.contains(k) || k == "displayID" || k == "toggleHotkey" || k == "saveHotkey" { merged[k] = v }
        guard let out = try? JSONSerialization.data(withJSONObject: merged),
              let cfg = try? JSONDecoder().decode(ReplayConfig.self, from: out) else { return ReplayConfig() }
        return cfg.sanitized()
    }

    public func save(to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard var data = try? enc.encode(self) else { return }
        // Keep "no shortcut" / "main display" as explicit nulls: a missing key would bring the default back on load.
        if var dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for k in ["displayID", "saveHotkey", "toggleHotkey"] where dict[k] == nil { dict[k] = NSNull() }
            if let d = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) { data = d }
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Size estimate

    /// Encoder target for a `w`×`h` picture with these settings (bits per second). Screen content that does not move
    /// needs far less, so real files are usually smaller: this is the upper end.
    public func videoBitrate(width: Int, height: Int) -> Int {
        ReplayVideo.bitrate(width: width, height: height, fps: fps, quality: quality, codec: codec)
    }

    public var audioBitrate: Int { (systemAudio ? ReplayVideo.systemAudioBitrate : 0) + (micEnabled ? ReplayVideo.micAudioBitrate : 0) }

    /// Bytes per second written to the buffer for a display of `w`×`h` pixels.
    public func bytesPerSecond(sourceWidth w: Int, sourceHeight h: Int) -> Double {
        let s = resolution.size(forSource: w, h)
        return Double(videoBitrate(width: s.width, height: s.height) + audioBitrate) / 8
    }
}

/// Shared encoder numbers (service and editor).
public enum ReplayVideo {
    public static let systemAudioBitrate = 192_000
    public static let micAudioBitrate = 128_000
    /// Length of one buffer file. A saved clip may begin up to this much earlier than asked.
    public static let segmentSeconds = 4.0

    public static func fit(width w: Int, height h: Int, maxHeight: Int?) -> (width: Int, height: Int) {
        guard w > 0, h > 0 else { return (1920, 1080) }
        var W = Double(w), H = Double(h)
        if let m = maxHeight, Int(H) > m {
            W = W * Double(m) / H
            H = Double(m)
        }
        // Encoders limit the size (HEVC/H.264 hardware: 8192 wide at most on Apple silicon; be conservative).
        if W > 7680 {
            H = H * 7680 / W
            W = 7680
        }
        return (max(2, Int(W.rounded()) & ~1), max(2, Int(H.rounded()) & ~1))
    }

    public static func bitrate(width: Int, height: Int, fps: Int, quality: ReplayQuality, codec: ReplayCodec) -> Int {
        // Frame rate counts less than linearly: consecutive frames of a screen are very alike.
        let effectiveFPS = 30 * pow(Double(max(fps, 1)) / 30, 0.7)
        var bps = Double(width * height) * effectiveFPS * quality.bitsPerPixel
        if codec == .hevc { bps *= 0.65 }
        return Int(min(max(bps, 1_000_000), 160_000_000))
    }

    public static func compression(codec: ReplayCodec, width: Int, height: Int, bitrate: Int, fps: Int, realtime: Bool) -> [String: Any] {
        var props: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: max(fps * 2, 2),
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 {
            props[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            props[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        return [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: props,
        ]
    }

    public static func aac(channels: Int, bitrate: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Replay.sampleRate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate]
    }
}

// MARK: - Durations

public enum ReplayFormat {
    /// "5 min", "1 h 30 min", "45 s".
    public static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return String(localized: "\(seconds) s") }
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        var parts: [String] = []
        if h > 0 { parts.append(String(localized: "\(h) h")) }
        if m > 0 { parts.append(String(localized: "\(m) min")) }
        if s > 0 && h == 0 { parts.append(String(localized: "\(s) s")) }
        return parts.joined(separator: " ")
    }

    /// "1:02:03" / "2:03.4"
    public static func clock(_ t: Double, tenths: Bool = false) -> String {
        guard t.isFinite else { return "0:00" }
        let total = max(0, t)
        let h = Int(total) / 3600, m = (Int(total) % 3600) / 60, s = Int(total) % 60
        var out = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        if tenths { out += String(format: ".%d", Int((total - floor(total)) * 10)) }
        return out
    }
}
