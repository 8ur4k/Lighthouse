import Foundation
import AVFoundation
import AppKit

/// A saved clip in the recordings folder.
public struct ReplayRecording: Identifiable, Hashable, Sendable {
    public var url: URL
    public var name: String
    public var date: Date
    public var size: Int64
    public var id: String { url.path }
    public init(url: URL, name: String, date: Date, size: Int64) {
        self.url = url; self.name = name; self.date = date; self.size = size
    }
}

public enum ReplayLibrary {
    /// Posted (in-process) when a clip was saved, edited, renamed or deleted.
    public static let changed = Notification.Name("ReplayLibraryChanged")
    /// The same across processes (the editor runs in its own process; the service saves clips).
    public static let changedDistributed = Notification.Name("io.watchtower.replay.libraryChanged")

    /// Tells this process and the others (app, service, editor) that the recordings changed.
    public static func notifyChanged() {
        NotificationCenter.default.post(name: changed, object: nil)
        DistributedNotificationCenter.default().postNotificationName(changedDistributed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    public static func list(in dir: URL) -> [ReplayRecording] {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return items.compactMap { u -> ReplayRecording? in
            guard ["mp4", "mov", "m4v"].contains(u.pathExtension.lowercased()),
                  let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            return ReplayRecording(url: u, name: u.deletingPathExtension().lastPathComponent,
                                   date: v.creationDate ?? v.contentModificationDate ?? Date(), size: Int64(v.fileSize ?? 0))
        }
        .sorted { $0.date > $1.date }
    }

    /// Clips being written right now (hidden `.<name>.saving-….<ext>` files, renamed when complete): `name` is the
    /// name the clip will get, `url` the hidden file. A leftover that has not grown for two minutes is not listed.
    public static func saving(in dir: URL) -> [ReplayRecording] {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: []) else { return [] }
        return items.compactMap { u -> ReplayRecording? in
            let file = u.lastPathComponent
            guard file.hasPrefix("."), ["mp4", "mov", "m4v"].contains(u.pathExtension.lowercased()),
                  let r = file.range(of: ReplayBackgroundSaves.savingMarker),
                  let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  Date().timeIntervalSince(v.contentModificationDate ?? .distantPast) < 120 else { return nil }
            let name = String(file[file.index(after: file.startIndex)..<r.lowerBound])
            return ReplayRecording(url: u, name: name, date: v.creationDate ?? Date(), size: Int64(v.fileSize ?? 0))
        }
        .sorted { $0.date > $1.date }
    }

    /// "Replay 2026-12-12 14.03.22" (+ the app in front, when known).
    public static func clipName(app: String?, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale.current
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        var name = "Replay \(f.string(from: date))"
        if let app, !app.isEmpty {
            let clean = app.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            name += " — \(clean)"
        }
        return name
    }

    public static func uniqueURL(in dir: URL, name: String, ext: String) -> URL {
        var u = dir.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent("\(name) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return u
    }

    public static func duration(of url: URL) async -> Double {
        let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        return d.isFinite ? d : 0
    }

    nonisolated(unsafe) private static let thumbs = NSCache<NSString, NSImage>()

    public static func thumbnail(for url: URL, maxWidth: CGFloat = 320) async -> NSImage? {
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(mod)|\(Int(maxWidth))" as NSString
        if let img = thumbs.object(forKey: key) { return img }
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxWidth * 2, height: maxWidth * 2)
        let d = await duration(of: url)
        let t = CMTime(seconds: min(max(d * 0.5, 0), 3), preferredTimescale: 600)
        guard let cg = try? await gen.image(at: t).image else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        thumbs.setObject(img, forKey: key)
        return img
    }

    public static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        notifyChanged()
    }
}
