import Foundation
import CryptoKit

/// The community library: a public GitHub repository (`ModuleLibrary.repo`) with one folder per module and an
/// `index.json` its script builds. Lighthouse reads the index, downloads a chosen `.lhmodule` only from GitHub,
/// checks its SHA-256, then shows the usual review sheet. A module installed from here is updated from here.
struct LibraryEntry: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var version: String
    var description: String?
    var author: String?
    var icon: String?
    var color: String?
    var permissions: ModulePermissions?
    var download: String
    var sha256: String
    var size: Int64?
    var source: String?
    var updated: String?
    var category: String?
    /// The GitHub account that published it (from the id `io.github.<username>.<module>`; the library's pull request
    /// check only lets that account add or change it).
    var publisher: String?

    var kind: ModuleKind { category.flatMap(ModuleKind.init(rawValue:)) ?? .other }
    var perms: ModulePermissions { permissions ?? ModulePermissions() }
}

extension LibraryEntry {
    var githubUser: String? { ModuleLibrary.githubUser(fromID: id) }
}

struct LibraryIndex: Codable {
    var version: Int
    var updated: String?
    var modules: [LibraryEntry]
}

@MainActor
@Observable
final class ModuleLibrary {
    static let repo = "8ur4k/lighthouse-modules"
    static let indexURL = URL(string: "https://raw.githubusercontent.com/\(repo)/main/index.json")!
    static let pageURL = URL(string: "https://github.com/\(repo)")!
    static let shareURL = URL(string: "https://github.com/\(repo)/blob/main/CONTRIBUTING.md")!

    /// The GitHub username in a library id (`io.github.<username>.<module>`), the only publisher name Lighthouse shows
    /// for community modules: it cannot be made up, because the library accepts a module only from that account.
    nonisolated static func githubUser(fromID id: String) -> String? {
        let p = id.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count >= 4, p[0] == "io", p[1] == "github" else { return nil }
        let u = String(p[2])
        guard u.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,37}[a-z0-9])?$"#, options: .regularExpression) != nil else { return nil }
        return u
    }

    nonisolated static func profileURL(_ user: String) -> URL? { URL(string: "https://github.com/\(user)") }
    /// Downloads only from GitHub, over HTTPS.
    static let allowedHosts = ["github.com", "raw.githubusercontent.com", "objects.githubusercontent.com", "codeload.github.com"]

    enum State: Equatable { case idle, loading, loaded, failed(String) }
    private(set) var entries: [LibraryEntry] = []
    private(set) var state: State = .idle
    private(set) var checked: Date?
    var downloading: String?

    private var cacheURL: URL { UserModuleStore.root.appendingPathComponent("library.json") }

    init() {
        if WT.isDemo { entries = DemoData.libraryEntries; state = .loaded; return }
        if let d = try? Data(contentsOf: cacheURL), let i = try? JSONDecoder().decode(LibraryIndex.self, from: d) { entries = i.modules }
    }

    /// Reads the index (at most every 10 minutes unless forced).
    func refresh(force: Bool = false) async {
        guard !WT.isDemo, state != .loading else { return }
        if !force, let c = checked, Date().timeIntervalSince(c) < 600 { return }
        state = .loading
        do {
            var req = URLRequest(url: Self.indexURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("Lighthouse/\(UpdateManager.currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: status == 404
                    ? String(localized: "The library is not online yet.") : String(localized: "GitHub answered \(String(status)).")])
            }
            let idx = try JSONDecoder().decode(LibraryIndex.self, from: data)
            entries = idx.modules.filter { $0.download.hasPrefix("https://") && $0.sha256.count == 64 }
            try? FileManager.default.createDirectory(at: UserModuleStore.root, withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
            checked = Date()
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func entry(_ id: String) -> LibraryEntry? { entries.first { $0.id == id } }

    /// A newer version in the library for a module installed from it.
    func update(for m: UserModule) -> LibraryEntry? {
        guard m.source == "library", let e = entry(m.id), let v = m.manifest?.version,
              ModuleManifest.compare(e.version, v) == .orderedDescending else { return nil }
        return e
    }

    /// Downloads and checks the module file; the caller shows the review sheet.
    func download(_ e: LibraryEntry) async throws -> URL {
        guard let url = URL(string: e.download), url.scheme == "https", let host = url.host?.lowercased(),
              Self.allowedHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            throw URLError(.unsupportedURL, userInfo: [NSLocalizedDescriptionKey: String(localized: "The library points to an address outside GitHub; it was not downloaded.")])
        }
        downloading = e.id
        defer { downloading = nil }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard data.count <= 50_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == e.sha256.lowercased() else {
            throw URLError(.cannotDecodeContentData, userInfo: [NSLocalizedDescriptionKey: String(localized: "The downloaded file does not match the library's checksum; it was not used.")])
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lh-library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(e.id)-\(e.version).lhmodule")
        try data.write(to: file)
        return file
    }
}
