import Foundation

/// Identifiers and locations of PharOS Connect (`io.lighthouse.connect`): a user-level launchd agent ("Lighthouse
/// Connect.app") that shares mouse, keyboard, clipboard and files with computers beside this Mac that run PharOS (or
/// Lighthouse). It starts at login and works whether or not the Lighthouse app runs; everything lives in the user's own
/// folders, so no administrator prompt is needed. The other half of the protocol is `src/system/connect/pharos-connect.c`
/// in the PharOS repository.
public enum Connect {
    public static let label = "io.lighthouse.connect"
    /// Build of the service code. Raise it whenever the service changes: the app then offers "Update".
    public static let serviceBuild = 10

    /// The speakers and microphones of linked computers, as devices of this Mac: a plug-in of Core Audio, the only part that
    /// needs an administrator. Without it everything else works. Raise `soundBuild` with every change of Drivers/ConnectAudio.c.
    public static let soundID = "io.lighthouse.connect.audio"
    public static let soundBuild = 1
    public static let soundPath = "/Library/Audio/Plug-Ins/HAL/Lighthouse Connect Audio.driver"

    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    /// Program, settings, key and control socket: one folder, removed as a whole on uninstall.
    public static var supportDir: URL { home.appendingPathComponent("Library/Application Support/Lighthouse Connect", isDirectory: true) }
    public static var bundleURL: URL { supportDir.appendingPathComponent("Lighthouse Connect.app", isDirectory: true) }
    public static var executableURL: URL { bundleURL.appendingPathComponent("Contents/MacOS/LighthouseConnect") }
    public static var plistURL: URL { home.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    public static var configURL: URL { supportDir.appendingPathComponent("settings.json") }
    public static var keyURL: URL { supportDir.appendingPathComponent("key") }
    public static var socketPath: String { supportDir.appendingPathComponent("control.sock").path }
    /// Files on their way from the other computer; emptied when the service starts.
    public static var stagingDir: URL { home.appendingPathComponent("Library/Caches/\(label)", isDirectory: true) }
    public static var stderrURL: URL { home.appendingPathComponent("Library/Logs/Lighthouse/connect.stderr.log") }
    /// Other traces macOS keeps for the bundle identifier (removed on uninstall).
    public static var traces: [URL] {
        ["Library/Preferences/\(label).plist", "Library/Caches/\(label)", "Library/HTTPStorages/\(label)",
         "Library/Saved Application State/\(label).savedState"].map { home.appendingPathComponent($0) }
    }
    /// Posted by the service (distributed notification) when the user asks for the settings in the Lighthouse app.
    public static let openSettingsNotification = "io.lighthouse.connect.open-settings"
}

/// An edge of a screen; the raw values are the words on the wire.
public enum ConnectSide: String, Codable, Sendable, CaseIterable {
    case left, right, top, bottom
    public var opposite: ConnectSide {
        switch self { case .left: return .right; case .right: return .left; case .top: return .bottom; case .bottom: return .top }
    }
    /// The edge runs from top to bottom.
    public var isVertical: Bool { self == .left || self == .right }
}

/// Everything the app shows; the service sends it whenever something changed.
public struct ConnectStatus: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        /// "pharos" or "mac".
        public var kind: String
        public var online = false
        public var linked = false
        /// Where it stands: beside this edge, and how far its beginning lies after ours along the edge.
        public var side = ConnectSide.right
        public var offset = 0
        public var width = 1920
        public var height = 1080
        /// Six numbers both computers show while a first connection waits for an answer.
        public var code = ""
        /// We were asked (true) or we asked (false).
        public var asksUs = false
        public init(id: String, name: String, kind: String) { self.id = id; self.name = name; self.kind = kind }
    }
    public var build = 0
    public var name = ""
    public var enabled = true
    public var clipboard = true
    /// On mains power this Mac does not sleep while one of the known computers is on.
    public var awake = false
    /// Real screen sizes count for the arrangement, not pixels; nil: a service from before this could be chosen.
    public var real: Bool?
    /// What of this Mac the others may use, and whether a computer that links this Mac brings its own along; nil: a service
    /// from before there was sound.
    public var speaker: Bool?, microphone: Bool?, camera: Bool?, follow: Bool?
    /// macOS lets the service use the microphone.
    public var hearing: Bool?
    /// The same for the camera; nil: this Mac has none.
    public var seeing: Bool?
    public var accessibility = false
    public var width = 1920
    public var height = 1080
    public var known: [Device] = []
    public var near: [Device] = []
    public var waiting: [Device] = []
    public var blocked: [Device] = []
    /// What became of the last question: who declined it, or that nobody answered.
    public var declined = ""
    public var unreachable = false
    public init() {}
}

/// Requests on the control socket: one JSON object a line, {"do": …, "id": device, …}. The answer to every request, and
/// to every change after it, is the whole `ConnectStatus`.
public enum ConnectRequest: String, Sendable {
    case status, quit, find, permission, hearing, seeing
    /// "on": true/false
    case enable, clipboard, awake, real, speaker, microphone, camera, follow
    case ask, accept, reject, block, unblock, link, unlink, forget
    /// "side", "offset"; mark: it would stand there, and lines on both screens show where they meet
    case place, mark
}
