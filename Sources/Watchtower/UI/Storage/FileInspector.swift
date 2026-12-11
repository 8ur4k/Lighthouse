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
                    Text("Ayrıntılar").font(.headline)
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
                            HStack { AIVerdictChip(verdict: v); Text("önem \(v.importance)/100").font(.caption2).foregroundStyle(.secondary) }
                            Text(v.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    InspectorSection(title: "Boyut") {
                        KV(key: "Diskte kapladığı", value: Fmt.bytes(d.allocatedSize))
                        if d.logicalSize != d.allocatedSize && d.logicalSize > 0 { KV(key: "Gerçek boyut", value: Fmt.bytes(d.logicalSize)) }
                        if let c = d.itemCount { KV(key: "İçindeki öğe", value: c.formatted()) }
                    }
                    InspectorSection(title: "Zaman çizelgesi") {
                        KV(key: "Oluşturuldu", value: TR.date(d.created))
                        KV(key: "Değiştirildi", value: TR.date(d.modified))
                        if let o = d.lastOpened { KV(key: "Son açılış", value: TR.date(o)) }
                        KV(key: "Son erişim", value: TR.date(d.accessed))
                        if let a = d.dateAdded { KV(key: "Klasöre eklendi", value: TR.date(a)) }
                        if let u = d.useCount { KV(key: "Kaç kez açıldı", value: "\(u)") }
                    }
                    InspectorSection(title: "Kaynak ve sahip") {
                        if let c = d.creatorApp { KV(key: "Oluşturan uygulama", value: c) }
                        if let o = d.ownerApp {
                            KV(key: "Ait olduğu uygulama", value: o + (d.ownerInstalled == false ? " (yüklü değil)" : ""))
                        }
                        if let r = d.ownerReason { Text(r).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        if let by = d.downloadedBy { KV(key: "İndiren", value: by) }
                        if let at = d.downloadedAt { KV(key: "İndirilme", value: TR.date(at)) }
                        ForEach(d.whereFrom.prefix(2), id: \.self) { w in
                            Text(w).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        }
                        if let p = d.posixOwner { KV(key: "Dosya sahibi", value: p) }
                        if let p = d.permissions { KV(key: "İzinler", value: p, mono: true) }
                        if !d.tags.isEmpty { KV(key: "Etiketler", value: d.tags.joined(separator: ", ")) }
                    }
                    InspectorSection(title: "Şu an kim kullanıyor?") {
                        if storage.detailsUsersLoading {
                            HStack { ProgressView().controlSize(.small); Text("Kontrol ediliyor…").font(.caption).foregroundStyle(.secondary) }
                        } else if let users = storage.detailsUsers {
                            if users.isEmpty { Text("Hiçbir uygulama bu öğeyi açık tutmuyor.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(users, id: \.pid) { u in
                                HStack { Text(u.name).font(.callout); Spacer(); Text("PID \(String(u.pid))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                            }
                        } else {
                            Button("Açık tutan uygulamaları bul") { storage.findUsers() }.controlSize(.small)
                        }
                    }
                    ActionsRow(details: d)
                    AIExplainButton(kind: d.isDirectory ? "klasör" : "dosya", subject: d.name, facts: {
                        var f: [String: String] = ["yol": d.path, "tür": d.kind, "boyut": Fmt.bytes(d.allocatedSize), "oluşturulma": TR.date(d.created), "değiştirilme": TR.date(d.modified), "son erişim": TR.date(d.accessed)]
                        if let c = d.itemCount { f["öğe sayısı"] = "\(c)" }
                        if let o = d.ownerApp { f["ilişkili uygulama"] = o + (d.ownerInstalled == false ? " (yüklü değil)" : "") }
                        if let c = d.creatorApp { f["oluşturan"] = c }
                        if let w = d.whereFrom.first, let host = URL(string: w)?.host { f["indirildiği site"] = host }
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
            Text(title.uppercased(with: Locale(identifier: "tr_TR"))).font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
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
            if previewable && details.allocatedSize < 2_000_000_000 {
                QuickLookPreview(url: url).clipShape(RoundedRectangle(cornerRadius: 10)).id(details.path)
            } else {
                Image(nsImage: IconCache.shared.icon(forPath: details.path)).resizable().frame(width: 96, height: 96)
            }
        }
        .frame(height: 200)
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
                Button("Aç") { NSWorkspace.shared.open(URL(fileURLWithPath: d.path)) }
                Button("Finder'da Göster") { storage.reveal(d.path) }
            }
            HStack {
                if storage.isCollected(d.path) {
                    Button("Listeden Çıkar") { storage.uncollect(d.path) }
                } else {
                    Button("Silme Listesine Ekle") { storage.collect(path: d.path, size: d.allocatedSize) }.disabled(protected)
                }
                Button("Çöp Sepetine Taşı", role: .destructive) { confirm = true }.disabled(protected)
            }
            if protected { Text("Bu konum macOS'un çalışması için korunuyor; Watchtower silmenize izin vermez.").font(.caption2).foregroundStyle(.secondary) }
        }
        .confirmationDialog("\(d.name) Çöp Sepetine taşınsın mı?", isPresented: $confirm) {
            Button("Çöp Sepetine Taşı (\(Fmt.bytes(d.allocatedSize)))", role: .destructive) {
                let f = storage.trash([d.path])
                app.flash(f.isEmpty ? "Çöp Sepetine taşındı" : f[0].1, ok: f.isEmpty)
                if f.isEmpty { storage.select(nil) }
            }
        } message: { Text("İsterseniz Çöp Sepeti'nden geri alabilirsiniz.") }
    }
}
