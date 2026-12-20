import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Right-hand panel: Quick Look preview + everything macOS knows about the selected item.
struct FileInspector: View {
    private var app: AppModel { AppModel.shared }

    var body: some View {
        let storage = app.storage
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Details").font(.headline)
                    Spacer()
                    Button { storage.select(nil) } label: { Image(systemName: "xmark.circle.fill").font(.title3) }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if let d = storage.details {
                    PreviewBox(details: d)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(d.name).font(.title3.weight(.semibold)).lineLimit(3)
                        Text(d.kind).font(.caption).foregroundStyle(.secondary)
                        Text(AIPrivacy.path(d.path)).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    if let note = d.smartNote {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: (d.risk ?? .review).symbol).foregroundStyle((d.risk ?? .review).color)
                            Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill((d.risk ?? .review).color.opacity(0.10)))
                    }
                    if let v = storage.aiVerdicts[d.path] {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { AIVerdictChip(verdict: v); Text("importance \(v.importance)/100").font(.caption2).foregroundStyle(.secondary) }
                            Text(v.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    InspectorSection(title: String(localized: "Size")) {
                        KV(key: String(localized: "Size on disk"), value: Fmt.bytes(d.allocatedSize))
                        if d.logicalSize != d.allocatedSize && d.logicalSize > 0 { KV(key: String(localized: "Actual size"), value: Fmt.bytes(d.logicalSize)) }
                        if let c = d.itemCount { KV(key: String(localized: "Items inside"), value: c.formatted()) }
                    }
                    InspectorSection(title: String(localized: "Timeline")) {
                        KV(key: String(localized: "Created"), value: TR.date(d.created))
                        KV(key: String(localized: "Changed"), value: TR.date(d.modified))
                        if let o = d.lastOpened { KV(key: String(localized: "Last opened in an app"), value: TR.date(o)) }
                        KV(key: String(localized: "Last opened"), value: TR.date(d.accessed))
                        if let a = d.dateAdded { KV(key: String(localized: "Added to folder"), value: TR.date(a)) }
                        if let u = d.useCount { KV(key: String(localized: "Times opened"), value: "\(u)") }
                    }
                    InspectorSection(title: String(localized: "Source and owner")) {
                        if let c = d.creatorApp { KV(key: String(localized: "Created by app"), value: c) }
                        if let o = d.ownerApp {
                            KV(key: String(localized: "Belongs to app"), value: o + (d.ownerInstalled == false ? String(localized: " (not installed)") : ""))
                        }
                        if let r = d.ownerReason { Text(r).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        if let by = d.downloadedBy { KV(key: String(localized: "Downloaded by"), value: by) }
                        if let at = d.downloadedAt { KV(key: String(localized: "Downloaded from"), value: TR.date(at)) }
                        ForEach(d.whereFrom.prefix(2), id: \.self) { w in
                            Text(w).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        }
                        if let p = d.posixOwner { KV(key: String(localized: "File owner"), value: p) }
                        if let p = d.permissions { KV(key: String(localized: "Permissions"), value: p, mono: true) }
                        if !d.tags.isEmpty { KV(key: "Etiketler", value: d.tags.joined(separator: ", ")) }
                    }
                    InspectorSection(title: String(localized: "Who is using it right now?")) {
                        if storage.detailsUsersLoading {
                            HStack { ProgressView().controlSize(.small); Text("Checking…").font(.caption).foregroundStyle(.secondary) }
                        } else if let users = storage.detailsUsers {
                            if users.isEmpty { Text("No app keeps this item open.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(users, id: \.pid) { u in
                                HStack { Text(u.name).font(.callout); Spacer(); Text("PID \(String(u.pid))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                            }
                        } else {
                            Button("Find apps keeping it open") { storage.findUsers() }.controlSize(.small)
                        }
                    }
                    ActionsRow(details: d)
                    AIExplainButton(kind: d.isDirectory ? String(localized: "folder") : String(localized: "file"), subject: d.name, facts: {
                        var f: [String: String] = [String(localized: "path"): d.path, String(localized: "type"): d.kind, String(localized: "size"): Fmt.bytes(d.allocatedSize), String(localized: "created"): TR.date(d.created), String(localized: "modified"): TR.date(d.modified), String(localized: "last opened"): TR.date(d.accessed)]
                        if let c = d.itemCount { f[String(localized: "item count")] = "\(c)" }
                        if let o = d.ownerApp { f[String(localized: "related app")] = o + (d.ownerInstalled == false ? String(localized: " (not installed)") : "") }
                        if let c = d.creatorApp { f[String(localized: "created by")] = c }
                        if let w = d.whereFrom.first, let host = URL(string: w)?.host { f[String(localized: "downloaded from site")] = host }
                        return f
                    })
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(14)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
    }
}

struct InspectorSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased(with: Locale.current)).font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            content
        }
    }
}

struct PreviewBox: View {
    var details: FileDetails
    var body: some View {
        let url = URL(fileURLWithPath: details.path)
        let previewable = !details.isDirectory || details.isPackage
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.25))
            if !details.isDirectory && PlayingFile.isPlayable(path: details.path) {
                InlineMediaPreview(url: url).clipShape(RoundedRectangle(cornerRadius: 10)).id(details.path)
            } else if !details.isDirectory && InlineGIFPreview.isGIF(path: details.path) && details.allocatedSize < 200_000_000 {
                InlineGIFPreview(url: url).clipShape(RoundedRectangle(cornerRadius: 10)).id(details.path)
            } else if previewable && details.allocatedSize < 2_000_000_000 {
                QuickLookPreview(url: url).clipShape(RoundedRectangle(cornerRadius: 10)).id(details.path)
            } else {
                Image(nsImage: IconCache.shared.icon(forPath: details.path)).resizable().frame(width: 96, height: 96)
            }
        }
        .frame(height: isMedia ? 236 : 200)
    }

    private var isMedia: Bool {
        !details.isDirectory && (PlayingFile.isPlayable(path: details.path) || InlineGIFPreview.isGIF(path: details.path))
    }
}

struct ActionsRow: View {
    private var app: AppModel { AppModel.shared }
    var details: FileDetails
    @ViewState private var confirm = false
    var body: some View {
        let storage = app.storage
        let d = details
        let protected = StorageModel.isProtected(d.path)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: d.path)) }
                Button("Show in Finder") { storage.reveal(d.path) }
            }
            HStack {
                if storage.isCollected(d.path) {
                    Button("Remove from List") { storage.uncollect(d.path) }
                } else {
                    Button("Add to Delete List") { storage.collect(path: d.path, size: d.allocatedSize) }.disabled(protected)
                }
                Button("Move to Trash", role: .destructive) { confirm = true }.disabled(protected)
            }
            if protected { Text("This location is protected so macOS can run; Lighthouse won't let you delete it.").font(.caption2).foregroundStyle(.secondary) }
        }
        .confirmationDialog("Move \(d.name) to the Trash?", isPresented: $confirm) {
            Button("Move to Trash (\(Fmt.bytes(d.allocatedSize)))", role: .destructive) {
                let f = storage.trash([d.path])
                app.flash(f.isEmpty ? String(localized: "Moved to the Trash") : f[0].1, ok: f.isEmpty)
                if f.isEmpty { storage.select(nil) }
            }
        } message: { Text("You can get it back from the Trash if you like.") }
    }
}
