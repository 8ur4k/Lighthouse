import Foundation
import SwiftUI
import LighthouseKit

/// `module.json` of a script module (a module someone wrote: in a folder, made from the template or installed from a
/// file). The SDK it is written against is `lighthouse` (1 for now). What it may use is `permissions`: nothing else is
/// even defined in its JavaScript (an undeclared `lh.fetch` throws an error that says what to add).
struct ModuleManifest: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var version: String
    var description: String?
    var author: String?
    var icon: String?
    var color: String?
    var main: String?
    var lighthouse: Int?
    var permissions: ModulePermissions?
    var homepage: String?
    /// security, network, tools or other: where it lands in the sidebar and the Modules screen. Required.
    var category: String?

    static let sdkVersion = 1
    static let fileName = "module.json"

    var perms: ModulePermissions { permissions ?? ModulePermissions() }
    var mainFile: String { main ?? "main.js" }
    var symbol: String { icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "puzzlepiece.fill" }
    var tint: Color { ModuleColor.named(color) }
    var kind: ModuleKind { category.flatMap(ModuleKind.init(rawValue:)) ?? .other }

    /// Versions compared part by part ("1.10.0" > "1.9.2"); anything that is not a number counts as 0.
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// An author name that would pass a module off as Lighthouse's own ("Lighthouse", "lighthouse team", "LİGHTHOUSE"…).
    static func claimsLighthouse(_ author: String?) -> Bool {
        guard let a = author else { return false }
        let plain = a.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ı", with: "i")
            .filter { $0.isLetter }
        return plain.contains("lighthouse") || plain.contains("lighth0use")
    }

    /// Reads and checks a module folder. Errors are sentences for the module's author (and the AI writing it).
    /// `requireCategory: false` only for copies installed before categories existed (they land in "Other").
    static func load(folder: URL, requireCategory: Bool = true) -> Result<ModuleManifest, ModuleProblem> {
        let url = folder.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else {
            return .failure(ModuleProblem(String(localized: "There is no module.json in this folder.")))
        }
        let m: ModuleManifest
        do { m = try JSONDecoder().decode(ModuleManifest.self, from: data) } catch {
            return .failure(ModuleProblem(String(localized: "module.json cannot be read: \(Self.describe(error))")))
        }
        if let p = m.problem(folder: folder, requireCategory: requireCategory) { return .failure(p) }
        return .success(m)
    }

    func problem(folder: URL, requireCategory: Bool = true) -> ModuleProblem? {
        if id.range(of: #"^[a-z0-9]+(\.[a-z0-9][a-z0-9-]*)+$"#, options: .regularExpression) == nil {
            return ModuleProblem(String(localized: "\"id\" must look like com.yourname.module-name (small letters, digits, dots and dashes)."))
        }
        if id.hasPrefix("io.lighthouse.") { return ModuleProblem(String(localized: "\"id\" may not start with io.lighthouse. (kept for official modules).")) }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return ModuleProblem(String(localized: "\"name\" is empty.")) }
        if Self.claimsLighthouse(author) {
            return ModuleProblem(String(localized: "\"author\" may not be Lighthouse: only official modules are made by Lighthouse. Write your own name."))
        }
        if version.range(of: #"^\d+(\.\d+){0,3}$"#, options: .regularExpression) == nil {
            return ModuleProblem(String(localized: "\"version\" must be like 1.0.0."))
        }
        if let c = category, ModuleKind(rawValue: c) == nil {
            return ModuleProblem(String(localized: "\"category\" must be one of: security, network, tools, other."))
        }
        if category == nil && requireCategory {
            return ModuleProblem(String(localized: "\"category\" is missing: choose security, network, tools or other."))
        }
        if let l = lighthouse, l > Self.sdkVersion {
            return ModuleProblem(String(localized: "This module needs a newer Lighthouse (SDK \(String(l))); this one has SDK \(String(Self.sdkVersion))."))
        }
        let mainURL = folder.appendingPathComponent(mainFile).standardizedFileURL
        guard mainURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else {
            return ModuleProblem(String(localized: "\"main\" must be a file inside the module folder."))
        }
        if !FileManager.default.fileExists(atPath: mainURL.path) {
            return ModuleProblem(String(localized: "The main file \(mainFile) does not exist."))
        }
        for h in perms.network ?? [] where !ModulePermissions.validHost(h) {
            return ModuleProblem(String(localized: "\"\(h)\" in permissions.network is not a host name (write api.example.com, no https:// and no path)."))
        }
        if perms.native == true, !FileManager.default.fileExists(atPath: folder.appendingPathComponent("native/main.swift").path) {
            return ModuleProblem(String(localized: "\"native\": true needs the file native/main.swift."))
        }
        return nil
    }

    private static func describe(_ e: Error) -> String {
        if case DecodingError.keyNotFound(let k, _) = e { return String(localized: "\"\(k.stringValue)\" is missing.") }
        if case DecodingError.typeMismatch(_, let c) = e { return String(localized: "\"\(c.codingPath.map(\.stringValue).joined(separator: "."))\" has the wrong type.") }
        if case DecodingError.dataCorrupted(let c) = e { return c.debugDescription }
        return e.localizedDescription
    }
}

struct ModuleProblem: Error, Equatable {
    var message: String
    init(_ m: String) { message = m }
}

/// What a script module may use. Each one turns on a part of `lh` in its JavaScript.
struct ModulePermissions: Codable, Equatable, Sendable {
    /// `lh.system`: CPU, memory, GPU, disk, battery-free system figures (read only).
    var system: Bool?
    /// `lh.processes`: running apps and processes with their CPU and memory (read only).
    var processes: Bool?
    /// `lh.notify`: macOS notifications (at most one every 10 seconds).
    var notifications: Bool?
    /// `lh.storage`: a small private store (5 MB) kept between launches.
    var storage: Bool?
    /// `lh.fetch`: HTTPS requests, only to these hosts (and their subdomains).
    var network: [String]?
    /// `lh.worker`: the module's own program, built from `native/*.swift` (entry `native/main.swift`). It runs as a
    /// separate process of Lighthouse and is NOT confined like the JavaScript part.
    var native: Bool?

    /// Everything as tags for cards and the review sheet.
    var tags: [ModulePermissionTag] {
        var t: [ModulePermissionTag] = []
        if system == true { t.append(.system) }
        if processes == true { t.append(.processes) }
        if notifications == true { t.append(.notifications) }
        if storage == true { t.append(.storage) }
        for h in network ?? [] { t.append(.network(h)) }
        if native == true { t.append(.native) }
        return t
    }

    func allowsHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return (network ?? []).contains { allowed in
            let a = allowed.lowercased()
            return h == a || h.hasSuffix("." + a)
        }
    }

    static func validHost(_ h: String) -> Bool {
        h.range(of: #"^([a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}$"#, options: .regularExpression) != nil
    }
}

enum ModulePermissionTag: Hashable, Identifiable {
    case system, processes, notifications, storage, network(String), native
    var id: String { title }

    var title: String {
        switch self {
        case .system: return String(localized: "System Info")
        case .processes: return String(localized: "Processes")
        case .notifications: return String(localized: "Notifications")
        case .storage: return String(localized: "Own Storage")
        case .network(let h): return String(localized: "Internet: \(h)")
        case .native: return String(localized: "Own Program")
        }
    }

    var explanation: String {
        switch self {
        case .system: return String(localized: "Reads CPU, memory, GPU and disk figures. Reads nothing personal.")
        case .processes: return String(localized: "Sees which apps and processes run and what they use.")
        case .notifications: return String(localized: "May show macOS notifications (at most one every 10 seconds).")
        case .storage: return String(localized: "Keeps up to 5 MB of its own data between launches.")
        case .network(let h): return String(localized: "May send and receive data, only to \(h) and its subdomains. Lighthouse blocks every other address.")
        case .native: return String(localized: "Runs its own program (built from the Swift code in its native folder). That program is not confined like the JavaScript part: it can use what Lighthouse is allowed to use and reach any address.")
        }
    }

    /// Sending data out is what can do harm: shown in orange.
    var isRisk: Bool {
        switch self {
        case .network, .native: return true
        default: return false
        }
    }
}

enum ModuleColor {
    static func named(_ n: String?) -> Color {
        switch (n ?? "").lowercased() {
        case "blue": return .blue
        case "green": return .green
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "purple": return .purple
        case "pink": return .pink
        case "teal": return .teal
        case "cyan": return .cyan
        case "mint": return .mint
        case "indigo": return .indigo
        case "brown": return .brown
        case "gray", "grey": return .gray
        case "secondary": return .secondary
        case "primary": return .primary
        default: return .wtAccent
        }
    }
}
