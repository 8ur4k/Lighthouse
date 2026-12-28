import Foundation

/// A per-application network rule enforced by the privileged helper with pf (block) and dummynet (limit).
public struct NetPolicyRule: Codable, Hashable, Sendable, Identifiable {
    public enum Action: String, Codable, Sendable { case block, limit }

    public var id: String
    public var appName: String
    /// Bundle paths (e.g. /Applications/Discord.app) or executable paths. A process matches when its
    /// executable path equals one of these or lives inside it.
    public var matchPaths: [String]
    public var action: Action
    public var downKbps: Int?
    public var upKbps: Int?
    /// Optional scope: only flows whose remote hostname ends with one of these suffixes.
    public var hostSuffixes: [String]?
    /// Optional scope: only flows to these remote IP addresses. With `hostSuffixes` too, a flow matching either counts.
    public var remoteAddrs: [String]?
    /// Optional human label for the scope (e.g. "Updates").
    public var scopeLabel: String?
    public var enabled: Bool
    public var createdAt: Date

    /// True when the rule covers the whole app (no host / address scope).
    public var isAppWide: Bool { (hostSuffixes ?? []).isEmpty && (remoteAddrs ?? []).isEmpty }

    public init(id: String = UUID().uuidString, appName: String, matchPaths: [String], action: Action,
                downKbps: Int? = nil, upKbps: Int? = nil, hostSuffixes: [String]? = nil, remoteAddrs: [String]? = nil, scopeLabel: String? = nil,
                enabled: Bool = true, createdAt: Date = Date()) {
        self.id = id
        self.appName = appName
        self.matchPaths = matchPaths
        self.action = action
        self.downKbps = downKbps
        self.upKbps = upKbps
        self.hostSuffixes = hostSuffixes
        self.remoteAddrs = remoteAddrs
        self.scopeLabel = scopeLabel
        self.enabled = enabled
        self.createdAt = createdAt
    }

    public func matches(executablePath: String) -> Bool {
        for p in matchPaths {
            if executablePath == p { return true }
            let prefix = p.hasSuffix("/") ? p : p + "/"
            if executablePath.hasPrefix(prefix) { return true }
        }
        return false
    }
}

public struct NetPolicy: Codable, Sendable, Equatable {
    public var rules: [NetPolicyRule]
    public var blockedDomains: [String]
    public init(rules: [NetPolicyRule] = [], blockedDomains: [String] = []) {
        self.rules = rules
        self.blockedDomains = blockedDomains
    }
}

/// Command names understood by the helper. Requests: {"id":N,"cmd":"...","args":{...}}
/// Responses: {"id":N,"ok":true,"result":...} or {"id":N,"ok":false,"error":"..."}
/// Events (pushed after `subscribe`): {"event":"...","data":...}
public enum HelperCmd {
    public static let hello = "hello"
    public static let subscribe = "subscribe"
    public static let setPolicy = "setPolicy"
    public static let signal = "signal"
    public static let setPriority = "setPriority"
    public static let setBackground = "setBackground"
    public static let procStats = "procStats"
    public static let purge = "purge"
    public static let flushDNS = "flushDNS"
    public static let power = "power"
    public static let btm = "btm"
    public static let deletePaths = "deletePaths"
    public static let captureFile = "captureFile"
    public static let watchPackets = "watchPackets"
    public static let fsUsage = "fsUsage"
    public static let disableLaunchItem = "disableLaunchItem"
    public static let uninstall = "uninstall"
    /// Helper build 3: Install Detective backups (see the helper's `InstallBackups`).
    public static let snapshotMount = "snapshotMount"
    public static let snapshotUnmount = "snapshotUnmount"
    public static let installBackupSave = "installBackupSave"
    public static let installBackupRestore = "installBackupRestore"
    public static let installBackupDelete = "installBackupDelete"
    /// Helper build 4: whether the helper has Full Disk Access (mounting a snapshot needs it, even as root).
    public static let fullDiskAccess = "fullDiskAccess"
    /// Helper build 5: Endpoint Security events through eslogger (see the helper's `ESWatcher`).
    public static let esWatch = "esWatch"
    public static let esSample = "esSample"
    /// Helper build 7: the fans, args = `FanWish.json`; without them it only answers who steers.
    public static let fans = "fans"
    public static let runDiagnostics = "diagnostics"
}

public enum HelperEvent {
    /// {"map":[["ip","host","dns|sni|http"],...]}
    public static let hosts = "hosts"
    /// {"q":[[epoch,pid,epid,"proc","name","type"],...]}
    public static let dns = "dns"
    /// {"p":[[epoch,pid,"proc","dir","proto","src","dst",len,"info","base64 of the IP packet (headers + up to 1 KB payload)"],...]}
    public static let packets = "packets"
    /// {"e":[[epoch,pid,"proc","op","path",bytes],...]}
    public static let fs = "fs"
    /// {"e":[[epoch,pid,ppid,origPpid,respPid,"exe","signingID","teamID",platform,"op","path","path2",euid],...],"lost":N,"capped":N,
    /// "stopped":bool?,"error":"…"?} (helper build 5)
    public static let es = "es"
    /// {"blocked":N,"limited":N,"rules":N,"lastError":"..."}
    public static let enforcement = "enforcement"
    public static let log = "log"
}
