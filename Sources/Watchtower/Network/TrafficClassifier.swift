import Foundation
import SwiftUI

/// What a piece of traffic is *for*. Used to break an app's usage into understandable parts
/// (e.g. Discord: voice chat vs. updates vs. media).
enum TrafficCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case voiceVideo, streaming, updates, downloads, sync, api, realtime, telemetry, ads, web, gaming, p2p, dns, local, system, vpnTunnel, dpiRelay, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voiceVideo: return "Sesli/görüntülü görüşme"
        case .streaming: return "Video & müzik akışı"
        case .updates: return "Güncellemeler"
        case .downloads: return "İndirmeler & içerik (CDN)"
        case .sync: return "Bulut eşitleme & yedekleme"
        case .api: return "Uygulama verisi (API)"
        case .realtime: return "Anlık bağlantı (mesaj/bildirim)"
        case .telemetry: return "Telemetri & analiz"
        case .ads: return "Reklam"
        case .web: return "Web sayfaları"
        case .gaming: return "Oyun sunucuları"
        case .p2p: return "Eşler arası (P2P)"
        case .dns: return "DNS sorguları"
        case .local: return "Yerel ağ"
        case .system: return "Sistem servisleri"
        case .vpnTunnel: return "VPN tüneli (şifreli taşıma)"
        case .dpiRelay: return "DPI Bypass aktarımı"
        case .other: return "Diğer / kısa bağlantılar"
        }
    }

    var symbol: String {
        switch self {
        case .voiceVideo: return "phone.bubble.fill"
        case .streaming: return "play.tv.fill"
        case .updates: return "arrow.triangle.2.circlepath.circle.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .sync: return "icloud.fill"
        case .api: return "curlybraces"
        case .realtime: return "bolt.horizontal.circle.fill"
        case .telemetry: return "chart.bar.doc.horizontal.fill"
        case .ads: return "megaphone.fill"
        case .web: return "safari.fill"
        case .gaming: return "gamecontroller.fill"
        case .p2p: return "point.3.connected.trianglepath.dotted"
        case .dns: return "signpost.right.fill"
        case .local: return "house.fill"
        case .system: return "apple.logo"
        case .vpnTunnel: return "lock.shield.fill"
        case .dpiRelay: return "globe.europe.africa.fill"
        case .other: return "ellipsis.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .voiceVideo: return .green
        case .streaming: return .pink
        case .updates: return .orange
        case .downloads: return .blue
        case .sync: return .cyan
        case .api: return .indigo
        case .realtime: return .mint
        case .telemetry: return .yellow
        case .ads: return .red
        case .web: return .teal
        case .gaming: return .purple
        case .p2p: return .brown
        case .dns: return .gray
        case .local: return Color(white: 0.6)
        case .system: return Color(white: 0.75)
        case .vpnTunnel: return Color(red: 0.4, green: 0.5, blue: 1.0)
        case .dpiRelay: return .mint
        case .other: return Color(white: 0.45)
        }
    }

    /// Short explanation shown in inspectors.
    var explanation: String {
        switch self {
        case .voiceVideo: return "Gerçek zamanlı ses/görüntü paketleri (genellikle UDP). Görüşme sürdükçe sabit bir hızla akar."
        case .streaming: return "Video ya da müzik akışı. Kalite arttıkça kullanım artar."
        case .updates: return "Uygulamanın kendini güncellemesi. Genelde arka planda ve büyük boyutludur."
        case .downloads: return "Resim, ek, oyun dosyası gibi içeriklerin içerik dağıtım ağlarından (CDN) indirilmesi."
        case .sync: return "Dosyaların bulutla eşitlenmesi veya yedeklenmesi. Yükleme (upload) ağırlıklı olabilir."
        case .api: return "Uygulamanın kendi sunucularıyla veri alışverişi (mesajlar, hesap bilgisi, içerik listeleri)."
        case .realtime: return "Sürekli açık tutulan bağlantılar (WebSocket, push). Az veri ama sürekli bağlantı."
        case .telemetry: return "Kullanım istatistikleri, çökme raporları, analiz verileri. Kapatılması çoğu zaman uygulamayı bozmaz."
        case .ads: return "Reklam ağlarıyla iletişim."
        case .web: return "Tarayıcıda açılan web sayfaları."
        case .gaming: return "Çok oyunculu oyun sunucularıyla gerçek zamanlı iletişim."
        case .p2p: return "Diğer bilgisayarlarla doğrudan bağlantılar (torrent, oyun eşleri, dosya paylaşımı)."
        case .dns: return "Alan adı sorguları."
        case .local: return "Evdeki/ofisteki cihazlarla iletişim (AirPlay, yazıcı, iPhone, NAS)."
        case .system: return "macOS sistem servisleri."
        case .vpnTunnel: return "VPN uygulamasının diğer uygulamaların trafiğini şifreleyip taşıdığı tünel. Bu trafik zaten uygulamalara dağıtılarak gösterilir; çift sayılmaz."
        case .dpiRelay: return "DPI Bypass servisinin uygulamalar adına ilettiği web trafiği. Bu trafik zaten uygulamalara dağıtılarak gösterilir; çift sayılmaz."
        case .other: return "Ölçüm aralığı içinde açılıp kapanan kısa bağlantılar veya sınıflandırılamayan trafik."
        }
    }
}

struct HostRule {
    let pattern: String
    let category: TrafficCategory
    let label: String?
    let contains: Bool
}

enum TrafficClassifier {
    // MARK: Hostname knowledge base (suffix matches unless `contains`)
    static let rules: [HostRule] = {
        func s(_ p: String, _ c: TrafficCategory, _ l: String? = nil) -> HostRule { HostRule(pattern: p, category: c, label: l, contains: false) }
        func k(_ p: String, _ c: TrafficCategory, _ l: String? = nil) -> HostRule { HostRule(pattern: p, category: c, label: l, contains: true) }
        return [
            // Discord
            s("discord.media", .voiceVideo, "Discord sesli/görüntülü sohbet"),
            s("gateway.discord.gg", .realtime, "Discord anlık mesaj bağlantısı"),
            s("updates.discord.com", .updates, "Discord güncellemesi"),
            s("dl.discordapp.net", .updates, "Discord güncelleme indirmesi"),
            s("cdn.discordapp.com", .downloads, "Discord ekler ve medya"),
            s("media.discordapp.net", .downloads, "Discord resim/video önizlemeleri"),
            s("images-ext-1.discordapp.net", .downloads, "Discord dış bağlantı görselleri"),
            s("discord.com", .api, "Discord API"),
            s("discordapp.com", .api, "Discord API"),
            s("discord.gg", .api, "Discord"),
            // Spotify
            s("audio-ak-spotify-com.akamaized.net", .streaming, "Spotify müzik akışı"),
            s("audio4-ak-spotify-com.akamaized.net", .streaming, "Spotify müzik akışı"),
            k("audio-fa.scdn.co", .streaming, "Spotify müzik akışı"),
            k("audio4-fa.scdn.co", .streaming, "Spotify müzik akışı"),
            s("i.scdn.co", .downloads, "Spotify kapak görselleri"),
            s("scdn.co", .streaming, "Spotify içerik"),
            s("dealer.spotify.com", .realtime, "Spotify anlık bağlantı"),
            s("spclient.wg.spotify.com", .api, "Spotify API"),
            s("spotify.com", .api, "Spotify"),
            s("spotifycdn.com", .downloads, "Spotify CDN"),
            // Video
            s("googlevideo.com", .streaming, "YouTube video akışı"),
            s("youtube.com", .web, "YouTube"),
            s("ytimg.com", .downloads, "YouTube küçük resimleri"),
            s("nflxvideo.net", .streaming, "Netflix video akışı"),
            s("nflximg.net", .downloads, "Netflix görselleri"),
            s("netflix.com", .api, "Netflix"),
            s("ttvnw.net", .streaming, "Twitch yayını"),
            s("jtvnw.net", .streaming, "Twitch içerik"),
            s("twitch.tv", .web, "Twitch"),
            s("aiv-cdn.net", .streaming, "Prime Video"),
            s("pv-cdn.net", .streaming, "Prime Video"),
            s("dssott.com", .streaming, "Disney+"),
            s("bamgrid.com", .streaming, "Disney+"),
            s("vimeocdn.com", .streaming, "Vimeo"),
            s("sndcdn.com", .streaming, "SoundCloud"),
            s("dzcdn.net", .streaming, "Deezer"),
            s("tiktokcdn.com", .streaming, "TikTok video"),
            s("tiktokv.com", .streaming, "TikTok"),
            s("byteoversea.com", .streaming, "TikTok"),
            s("aod.itunes.apple.com", .streaming, "Apple Music akışı"),
            s("hls.itunes.apple.com", .streaming, "Apple TV/Music akışı"),
            s("play.itunes.apple.com", .streaming, "Apple Music"),
            s("hls-svod.itunes.apple.com", .streaming, "Apple TV+ video"),
            s("fbcdn.net", .downloads, "Facebook/Instagram medya"),
            s("cdninstagram.com", .downloads, "Instagram medya"),
            s("twimg.com", .downloads, "X (Twitter) medya"),
            // Calls
            s("zoom.us", .api, "Zoom"),
            s("zoomgov.com", .api, "Zoom"),
            s("teams.microsoft.com", .api, "Microsoft Teams"),
            k("relay.teams", .voiceVideo, "Teams görüşme aktarımı"),
            k("trouter", .realtime, "Teams anlık bağlantı"),
            s("skype.com", .voiceVideo, "Skype"),
            s("webex.com", .voiceVideo, "Webex"),
            s("meet.google.com", .voiceVideo, "Google Meet"),
            s("whatsapp.net", .api, "WhatsApp"),
            k("mmg.whatsapp.net", .downloads, "WhatsApp medya"),
            s("whatsapp.com", .api, "WhatsApp"),
            s("telegram.org", .api, "Telegram"),
            s("t.me", .api, "Telegram"),
            s("signal.org", .api, "Signal"),
            k("stun.", .voiceVideo, "Görüşme NAT geçişi (STUN)"),
            k("turn.", .voiceVideo, "Görüşme aktarımı (TURN)"),
            s("slack-edge.com", .downloads, "Slack içerik"),
            k("wss-", .realtime, "Anlık bağlantı (WebSocket)"),
            s("slack.com", .api, "Slack"),
            s("facetime.apple.com", .voiceVideo, "FaceTime"),
            // Apple
            s("swcdn.apple.com", .updates, "macOS yazılım güncellemesi"),
            s("swdist.apple.com", .updates, "Apple güncelleme dağıtımı"),
            s("swscan.apple.com", .updates, "Güncelleme denetimi"),
            s("updates.cdn-apple.com", .updates, "Apple güncellemesi"),
            s("mesu.apple.com", .updates, "Apple güncelleme kataloğu"),
            s("gdmf.apple.com", .updates, "Apple güncelleme denetimi"),
            s("oscdn.apple.com", .updates, "macOS indirmesi"),
            s("appldnld.apple.com", .updates, "Apple indirmesi"),
            s("osrecovery.apple.com", .updates, "macOS kurtarma"),
            s("push.apple.com", .realtime, "Apple anlık bildirim (APNs)"),
            s("icloud-content.com", .sync, "iCloud Drive/Fotoğraflar içerik"),
            s("icloud.com", .sync, "iCloud"),
            s("apple-cloudkit.com", .sync, "iCloud (CloudKit) eşitleme"),
            s("mzstatic.com", .downloads, "App Store / Apple içerik"),
            s("xp.apple.com", .telemetry, "Apple kullanım analitiği"),
            s("metrics.icloud.com", .telemetry, "iCloud ölçümleri"),
            s("metrics.apple.com", .telemetry, "Apple ölçümleri"),
            s("securemetrics.apple.com", .telemetry, "Apple ölçümleri"),
            s("iadsdk.apple.com", .ads, "Apple reklam altyapısı"),
            s("api-adservices.apple.com", .ads, "Apple reklam altyapısı"),
            s("ocsp.apple.com", .system, "Sertifika doğrulama (OCSP)"),
            s("ocsp2.apple.com", .system, "Sertifika doğrulama (OCSP)"),
            s("aaplimg.com", .downloads, "Apple CDN"),
            s("cdn-apple.com", .downloads, "Apple CDN"),
            s("apple.com", .system, "Apple servisleri"),
            s("apple-dns.net", .system, "Apple servisleri"),
            // Google
            s("update.googleapis.com", .updates, "Google güncellemesi"),
            s("dl.google.com", .updates, "Google indirmesi"),
            s("gvt1.com", .updates, "Google güncelleme/indirme"),
            s("gvt2.com", .updates, "Google güncelleme"),
            s("mtalk.google.com", .realtime, "Google anlık bildirim (FCM)"),
            s("googleusercontent.com", .downloads, "Google içerik"),
            s("drive.google.com", .sync, "Google Drive"),
            s("clients4.google.com", .sync, "Google eşitleme"),
            s("clients6.google.com", .api, "Google API"),
            s("googleapis.com", .api, "Google API"),
            s("gstatic.com", .downloads, "Google statik içerik"),
            s("google-analytics.com", .telemetry, "Google Analytics"),
            s("app-measurement.com", .telemetry, "Firebase analitik"),
            s("firebaselogging-pa.googleapis.com", .telemetry, "Firebase günlükleri"),
            s("crashlytics.com", .telemetry, "Crashlytics çökme raporu"),
            s("doubleclick.net", .ads, "Google reklam"),
            s("googlesyndication.com", .ads, "Google reklam"),
            s("googleadservices.com", .ads, "Google reklam"),
            s("adservice.google.com", .ads, "Google reklam"),
            s("google.com", .web, "Google"),
            // Microsoft
            s("officecdn.microsoft.com", .updates, "Microsoft Office güncellemesi"),
            s("officecdn-microsoft-com.akamaized.net", .updates, "Office güncellemesi"),
            s("delivery.mp.microsoft.com", .updates, "Microsoft güncellemesi"),
            s("update.code.visualstudio.com", .updates, "VS Code güncellemesi"),
            s("vscode-update.azurewebsites.net", .updates, "VS Code güncellemesi"),
            s("events.data.microsoft.com", .telemetry, "Microsoft telemetri"),
            s("vortex.data.microsoft.com", .telemetry, "Microsoft telemetri"),
            s("telemetry.microsoft.com", .telemetry, "Microsoft telemetri"),
            s("appcenter.ms", .telemetry, "App Center analitik"),
            s("onedrive.live.com", .sync, "OneDrive"),
            s("storage.live.com", .sync, "OneDrive depolama"),
            s("1drv.com", .sync, "OneDrive"),
            s("sharepoint.com", .sync, "SharePoint/OneDrive"),
            s("office.com", .api, "Microsoft 365"),
            s("office.net", .api, "Microsoft 365"),
            s("microsoft.com", .api, "Microsoft"),
            // Dev / packages
            s("objects.githubusercontent.com", .downloads, "GitHub indirmesi"),
            s("release-assets.githubusercontent.com", .downloads, "GitHub sürüm indirmesi"),
            s("githubusercontent.com", .downloads, "GitHub içerik"),
            s("github.com", .api, "GitHub"),
            s("registry.npmjs.org", .downloads, "npm paketleri"),
            s("files.pythonhosted.org", .downloads, "Python paketleri"),
            s("pypi.org", .downloads, "Python paketleri"),
            s("crates.io", .downloads, "Rust paketleri"),
            s("proxy.golang.org", .downloads, "Go modülleri"),
            s("ghcr.io", .downloads, "Homebrew/konteyner paketleri"),
            s("formulae.brew.sh", .updates, "Homebrew güncelleme"),
            s("docker.io", .downloads, "Docker imajları"),
            s("docker.com", .downloads, "Docker"),
            s("anthropic.com", .api, "Anthropic (Claude)"),
            s("claude.ai", .api, "Claude"),
            s("openai.com", .api, "OpenAI"),
            s("deepseek.com", .api, "DeepSeek"),
            // Gaming
            s("steamcontent.com", .updates, "Steam oyun indirmesi/güncellemesi"),
            s("steampipe.akamaized.net", .updates, "Steam oyun indirmesi"),
            s("steamserver.net", .gaming, "Steam bağlantı sunucusu"),
            s("steamstatic.com", .downloads, "Steam görselleri"),
            s("steampowered.com", .api, "Steam"),
            s("steamcommunity.com", .web, "Steam Topluluk"),
            s("valve.net", .gaming, "Valve oyun sunucusu"),
            s("rbxcdn.com", .downloads, "Roblox içerik/oyun dosyaları"),
            s("roblox.com", .api, "Roblox API"),
            s("epicgames-download1.akamaized.net", .updates, "Epic Games indirmesi"),
            s("download.epicgames.com", .updates, "Epic Games indirmesi"),
            s("epicgames.com", .api, "Epic Games"),
            s("epicgames.dev", .gaming, "Epic Online Services"),
            s("riotgames.com", .gaming, "Riot Games"),
            s("battle.net", .gaming, "Battle.net"),
            s("blizzard.com", .gaming, "Blizzard"),
            s("playfabapi.com", .gaming, "PlayFab oyun servisi"),
            s("xboxlive.com", .gaming, "Xbox Live"),
            s("minecraft.net", .gaming, "Minecraft"),
            s("mojang.com", .gaming, "Minecraft"),
            // Cloud storage
            s("dropbox.com", .sync, "Dropbox"),
            s("dropboxapi.com", .sync, "Dropbox"),
            s("dropboxusercontent.com", .sync, "Dropbox içerik"),
            s("box.com", .sync, "Box"),
            s("mega.nz", .sync, "MEGA"),
            s("mega.co.nz", .sync, "MEGA"),
            s("backblazeb2.com", .sync, "Backblaze yedekleme"),
            s("s3.amazonaws.com", .sync, "Amazon S3 depolama"),
            // Telemetry & analytics vendors
            s("sentry.io", .telemetry, "Sentry hata raporu"),
            s("segment.io", .telemetry, "Segment analitik"),
            s("segment.com", .telemetry, "Segment analitik"),
            s("amplitude.com", .telemetry, "Amplitude analitik"),
            s("mixpanel.com", .telemetry, "Mixpanel analitik"),
            s("datadoghq.com", .telemetry, "Datadog izleme"),
            s("datadoghq.eu", .telemetry, "Datadog izleme"),
            s("newrelic.com", .telemetry, "New Relic izleme"),
            s("nr-data.net", .telemetry, "New Relic izleme"),
            s("bugsnag.com", .telemetry, "Bugsnag hata raporu"),
            s("statsig.com", .telemetry, "Statsig deney/analitik"),
            s("featuregates.org", .telemetry, "Statsig"),
            s("launchdarkly.com", .telemetry, "LaunchDarkly özellik bayrakları"),
            s("appsflyer.com", .telemetry, "AppsFlyer izleme"),
            s("adjust.com", .telemetry, "Adjust izleme"),
            s("branch.io", .telemetry, "Branch izleme"),
            s("braze.com", .telemetry, "Braze pazarlama"),
            s("hotjar.com", .telemetry, "Hotjar"),
            s("clarity.ms", .telemetry, "Microsoft Clarity"),
            s("scorecardresearch.com", .telemetry, "Ölçümleme"),
            s("chartbeat.net", .telemetry, "Chartbeat"),
            k("telemetry", .telemetry, "Telemetri"),
            k("analytics", .telemetry, "Analitik"),
            k("metrics", .telemetry, "Ölçümler"),
            k("crashreport", .telemetry, "Çökme raporu"),
            k("tracking", .telemetry, "İzleme"),
            // Ads
            s("adnxs.com", .ads, "Reklam ağı"),
            s("criteo.com", .ads, "Criteo reklam"),
            s("criteo.net", .ads, "Criteo reklam"),
            s("taboola.com", .ads, "Taboola reklam"),
            s("outbrain.com", .ads, "Outbrain reklam"),
            s("applovin.com", .ads, "AppLovin reklam"),
            s("unityads.unity3d.com", .ads, "Unity reklam"),
            s("adsrvr.org", .ads, "Reklam ağı"),
            s("rubiconproject.com", .ads, "Reklam ağı"),
            s("pubmatic.com", .ads, "Reklam ağı"),
            s("amazon-adsystem.com", .ads, "Amazon reklam"),
            s("moatads.com", .ads, "Reklam ölçümü"),
            k("adserver", .ads, "Reklam sunucusu"),
            // Generic CDN / keywords
            s("akamaized.net", .downloads, "Akamai CDN"),
            s("akamaihd.net", .downloads, "Akamai CDN"),
            s("akamaitechnologies.com", .downloads, "Akamai CDN"),
            s("cloudfront.net", .downloads, "Amazon CloudFront CDN"),
            s("fastly.net", .downloads, "Fastly CDN"),
            s("fastlylb.net", .downloads, "Fastly CDN"),
            s("edgecastcdn.net", .downloads, "Edgecast CDN"),
            s("azureedge.net", .downloads, "Azure CDN"),
            s("b-cdn.net", .downloads, "Bunny CDN"),
            s("jsdelivr.net", .downloads, "jsDelivr CDN"),
            k("update", .updates, "Güncelleme"),
            k("upgrade", .updates, "Güncelleme"),
            k("download", .downloads, "İndirme"),
            k("cdn", .downloads, "İçerik dağıtım ağı"),
            k("static", .downloads, "Statik içerik"),
            k("media", .downloads, "Medya"),
            k("push", .realtime, "Anlık bildirim"),
            k("gateway", .realtime, "Anlık bağlantı"),
            k("websocket", .realtime, "WebSocket"),
            k("realtime", .realtime, "Anlık bağlantı"),
        ]
    }()

    static func matchRule(host: String) -> HostRule? {
        let h = host.lowercased()
        // Suffix rules first (more specific), then substring rules.
        var best: HostRule?
        for r in rules where !r.contains {
            if h == r.pattern || h.hasSuffix("." + r.pattern) {
                if best == nil || r.pattern.count > best!.pattern.count { best = r }
            }
        }
        if let best { return best }
        for r in rules where r.contains {
            if h.contains(r.pattern) { return r }
        }
        return nil
    }

    static let browserNames: Set<String> = ["Safari", "Google Chrome", "Firefox", "Arc", "Microsoft Edge", "Brave Browser", "Opera", "Vivaldi", "Chromium", "Orion", "Zen Browser", "DuckDuckGo"]
    static let callApps: Set<String> = ["Discord", "zoom.us", "Zoom", "Microsoft Teams", "FaceTime", "WhatsApp", "Telegram", "Skype", "Slack", "Webex", "Signal", "Messenger"]

    struct Result: Sendable {
        var category: TrafficCategory
        var label: String?
    }

    /// Classifies a flow using hostname rules, ports, protocol, traffic class and the owning app.
    static func classify(host: String?, remoteIP: String, remotePort: Int, localPort: Int, isUDP: Bool,
                         trafficClass: String, appName: String, execName: String, isVPNCarrier: Bool, isAppleSystem: Bool,
                         viaVPN: Bool = false) -> Result {
        if isVPNCarrier { return Result(category: .vpnTunnel, label: "Şifreli VPN tüneli") }
        // "Local" must mean the bytes never left the local network: totals for the internet leave it out.
        if remoteIP == "*" || remoteIP.isEmpty {
            // A socket with no fixed peer (listeners, WebRTC, QUIC pools) can carry internet traffic too; only the
            // discovery ports are surely local.
            if [5353, 1900, 137, 138].contains(localPort) { return Result(category: .local, label: IPKit.localLabel(remoteIP, port: localPort)) }
        } else if !viaVPN && IPKit.isLocal(remoteIP) {
            // A private address reached through a VPN is a remote (company) network, not this one.
            return Result(category: .local, label: IPKit.localLabel(remoteIP, port: remotePort))
        }
        if remotePort == 53 || remotePort == 853 || remotePort == 5353 { return Result(category: .dns, label: remotePort == 853 ? "Şifreli DNS (DoT)" : "DNS") }

        // Process-specific knowledge for system daemons
        switch execName {
        case "softwareupdated", "softwareupdate", "mobileassetd", "MobileAssetUpdater": return Result(category: .updates, label: "Apple yazılım güncellemesi")
        case "apsd": return Result(category: .realtime, label: "Apple anlık bildirim (APNs)")
        case "bird", "cloudd", "cloudphotod", "photolibraryd", "fileproviderd": return Result(category: .sync, label: "iCloud eşitleme")
        case "avconferenced": return Result(category: .voiceVideo, label: "FaceTime görüşmesi")
        case "backupd": return Result(category: .sync, label: "Time Machine ağ yedeklemesi")
        case "mDNSResponder": return Result(category: .dns, label: "DNS çözümleme")
        case "appstoreagent", "storedownloadd": return Result(category: .updates, label: "App Store indirmesi")
        default: break
        }

        if let host, !host.isEmpty, let r = matchRule(host: host) {
            var cat = r.category
            // UDP to a call/streaming provider during a call app session is real-time media
            if isUDP && callApps.contains(appName) && (cat == .api || cat == .realtime) { cat = .voiceVideo }
            if browserNames.contains(appName) && cat == .api { cat = .web }
            return Result(category: cat, label: r.label)
        }

        let tc = trafficClass.uppercased()
        if tc == "VO" || tc == "VI" || tc == "AV" { return Result(category: .voiceVideo, label: "Ses/görüntü önceliğinde trafik") }

        if let org = IPKit.organization(remoteIP) {
            if org.contains("Discord") && isUDP { return Result(category: .voiceVideo, label: "Discord ses sunucusu") }
            if org.contains("Valve") { return Result(category: .gaming, label: org) }
            if org.contains("Roblox") { return Result(category: isUDP ? .gaming : .api, label: isUDP ? "Roblox oyun sunucusu" : "Roblox") }
            if org.contains("Netflix") { return Result(category: .streaming, label: "Netflix video") }
            if org.contains("Zoom") { return Result(category: isUDP ? .voiceVideo : .api, label: "Zoom") }
        }

        if isUDP && remotePort != 443 {
            if callApps.contains(appName) { return Result(category: .voiceVideo, label: "Gerçek zamanlı medya (UDP)") }
            if remotePort >= 1024 && localPort >= 1024 {
                return Result(category: .gaming, label: "Gerçek zamanlı UDP (oyun/görüşme)")
            }
        }
        if tc == "BK" || tc == "BK_SYS" { return Result(category: .downloads, label: "Arka plan aktarımı") }
        if browserNames.contains(appName) { return Result(category: .web, label: nil) }
        if isAppleSystem { return Result(category: .system, label: nil) }
        if remotePort == 443 || remotePort == 80 { return Result(category: .api, label: nil) }
        return Result(category: .other, label: nil)
    }
}

/// IP address helpers: locality checks and a small owner database for unresolved addresses.
enum IPKit {
    static func isLocal(_ ip: String) -> Bool {
        if ip == "*" || ip.isEmpty { return true }
        if ip.contains(":") {
            let l = ip.lowercased()
            return l == "::1" || l.hasPrefix("fe80") || l.hasPrefix("fc") || l.hasPrefix("fd") || l.hasPrefix("ff")
        }
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        if p[0] == 10 || p[0] == 127 { return true }
        if p[0] == 172 && (16...31).contains(p[1]) { return true }
        if p[0] == 192 && p[1] == 168 { return true }
        if p[0] == 169 && p[1] == 254 { return true }
        if p[0] >= 224 { return true }
        return false
    }

    static func isCGNAT(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        return p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
    }

    static func localLabel(_ ip: String, port: Int) -> String {
        switch port {
        case 5353: return "Bonjour (mDNS)"
        case 1900: return "UPnP/SSDP keşfi"
        case 137, 138, 139, 445: return "Dosya paylaşımı (SMB)"
        case 548: return "AFP dosya paylaşımı"
        case 7000, 7100: return "AirPlay"
        case 631: return "Yazıcı (IPP)"
        case 22: return "SSH"
        case 5900: return "Ekran paylaşımı"
        case 3689: return "Müzik paylaşımı"
        default: break
        }
        if ip.hasPrefix("127.") || ip == "::1" { return "Bu Mac (loopback)" }
        if ip.lowercased().hasPrefix("fe80") || ip.hasPrefix("169.254.") { return "Bağlantı-yerel (AirDrop/Continuity/USB)" }
        if ip.hasPrefix("224.") || ip.hasPrefix("239.") || ip.lowercased().hasPrefix("ff") { return "Çok noktaya yayın" }
        return "Yerel ağ cihazı"
    }

    private struct Range { let bytes: [UInt8]; let prefix: Int; let org: String }

    private static let ranges: [Range] = {
        let table: [(String, String)] = [
            ("17.0.0.0/8", "Apple"), ("2620:149::/32", "Apple"), ("2a01:b740::/32", "Apple"),
            ("104.16.0.0/13", "Cloudflare"), ("104.24.0.0/14", "Cloudflare"), ("172.64.0.0/13", "Cloudflare"), ("162.158.0.0/15", "Cloudflare"),
            ("141.101.64.0/18", "Cloudflare"), ("108.162.192.0/18", "Cloudflare"), ("188.114.96.0/20", "Cloudflare"), ("173.245.48.0/20", "Cloudflare"),
            ("198.41.128.0/17", "Cloudflare"), ("1.1.1.0/24", "Cloudflare DNS"), ("1.0.0.0/24", "Cloudflare DNS"), ("162.159.0.0/16", "Cloudflare"),
            ("2606:4700::/32", "Cloudflare"), ("2400:cb00::/32", "Cloudflare"), ("2a06:98c0::/29", "Cloudflare"),
            ("142.250.0.0/15", "Google"), ("172.217.0.0/16", "Google"), ("216.58.192.0/19", "Google"), ("172.253.0.0/16", "Google"),
            ("74.125.0.0/16", "Google"), ("64.233.160.0/19", "Google"), ("108.177.0.0/17", "Google"), ("173.194.0.0/16", "Google"),
            ("209.85.128.0/17", "Google"), ("216.239.32.0/19", "Google"), ("8.8.8.0/24", "Google DNS"), ("8.8.4.0/24", "Google DNS"),
            ("2607:f8b0::/32", "Google"), ("2a00:1450::/32", "Google"), ("2001:4860::/32", "Google"), ("2404:6800::/32", "Google"),
            ("157.240.0.0/16", "Meta (Facebook/Instagram/WhatsApp)"), ("31.13.64.0/18", "Meta"), ("31.13.24.0/21", "Meta"), ("129.134.0.0/16", "Meta"),
            ("185.60.216.0/22", "Meta"), ("2a03:2880::/32", "Meta"),
            ("151.101.0.0/16", "Fastly CDN"), ("199.232.0.0/16", "Fastly CDN"), ("146.75.0.0/16", "Fastly CDN"), ("2a04:4e40::/32", "Fastly CDN"),
            ("23.0.0.0/12", "Akamai CDN"), ("2.16.0.0/13", "Akamai CDN"), ("104.64.0.0/10", "Akamai CDN"), ("184.24.0.0/13", "Akamai CDN"),
            ("23.192.0.0/11", "Akamai CDN"), ("95.100.0.0/15", "Akamai CDN"), ("88.221.0.0/16", "Akamai CDN"), ("2600:1400::/24", "Akamai CDN"), ("2a02:26f0::/32", "Akamai CDN"),
            ("13.64.0.0/11", "Microsoft Azure"), ("20.0.0.0/8", "Microsoft Azure"), ("40.64.0.0/10", "Microsoft"), ("52.96.0.0/12", "Microsoft 365"),
            ("52.112.0.0/14", "Microsoft Teams"), ("13.107.0.0/16", "Microsoft"), ("204.79.197.0/24", "Microsoft Bing"),
            ("3.0.0.0/8", "Amazon AWS"), ("54.0.0.0/8", "Amazon AWS"), ("18.128.0.0/9", "Amazon AWS"),
            ("13.32.0.0/15", "Amazon CloudFront"), ("13.224.0.0/14", "Amazon CloudFront"), ("99.84.0.0/16", "Amazon CloudFront"), ("143.204.0.0/16", "Amazon CloudFront"),
            ("18.64.0.0/14", "Amazon CloudFront"), ("108.138.0.0/15", "Amazon CloudFront"), ("52.84.0.0/15", "Amazon CloudFront"), ("2600:9000::/28", "Amazon CloudFront"),
            ("2600:1f00::/24", "Amazon AWS"),
            ("66.22.192.0/18", "Discord"),
            ("128.116.0.0/17", "Roblox"),
            ("155.133.224.0/19", "Valve (Steam)"), ("162.254.192.0/21", "Valve (Steam)"), ("208.64.200.0/22", "Valve (Steam)"), ("146.66.152.0/21", "Valve (Steam)"), ("185.25.180.0/22", "Valve (Steam)"),
            ("45.57.0.0/17", "Netflix"), ("198.38.96.0/19", "Netflix"), ("23.246.0.0/18", "Netflix"), ("108.175.32.0/20", "Netflix"), ("2a00:86c0::/32", "Netflix"),
            ("185.199.108.0/22", "GitHub"), ("140.82.112.0/20", "GitHub"), ("192.30.252.0/22", "GitHub"),
            ("149.154.160.0/20", "Telegram"), ("91.108.4.0/22", "Telegram"), ("91.108.56.0/22", "Telegram"),
            ("170.114.0.0/16", "Zoom"), ("206.247.0.0/16", "Zoom"),
            ("104.244.40.0/21", "X (Twitter)"), ("199.59.148.0/22", "X (Twitter)"),
            ("100.64.0.0/10", "CGNAT / Tailscale"),
        ]
        return table.compactMap { cidr, org in
            let parts = cidr.split(separator: "/")
            guard parts.count == 2, let prefix = Int(parts[1]), let bytes = parse(String(parts[0])) else { return nil }
            return Range(bytes: bytes, prefix: prefix, org: org)
        }
    }()

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var orgCache: [String: String?] = [:]

    static func parse(_ ip: String) -> [UInt8]? {
        var clean = ip
        if let pct = clean.firstIndex(of: "%") { clean = String(clean[..<pct]) }
        if clean.contains(":") {
            var a = in6_addr()
            guard inet_pton(AF_INET6, clean, &a) == 1 else { return nil }
            return withUnsafeBytes(of: &a) { Array($0) }
        } else {
            var a = in_addr()
            guard inet_pton(AF_INET, clean, &a) == 1 else { return nil }
            return withUnsafeBytes(of: &a) { Array($0) }
        }
    }

    static func organization(_ ip: String) -> String? {
        cacheLock.lock()
        if let c = orgCache[ip] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        var result: String?
        if let b = parse(ip) {
            var bestPrefix = -1
            for r in ranges where r.bytes.count == b.count && r.prefix > bestPrefix {
                let full = r.prefix / 8, rem = r.prefix % 8
                var ok = true
                for i in 0..<full where b[i] != r.bytes[i] { ok = false; break }
                if ok && rem > 0 {
                    let mask = UInt8(0xFF << (8 - rem) & 0xFF)
                    ok = (b[full] & mask) == (r.bytes[full] & mask)
                }
                if ok { result = r.org; bestPrefix = r.prefix }
            }
        }
        cacheLock.lock()
        if orgCache.count > 20000 { orgCache.removeAll() }
        orgCache[ip] = result
        cacheLock.unlock()
        return result
    }

    /// True for an IP address ("142.250.1.2", "fe80::1%en0"), also in the "ip (owner)" form flows display.
    static func isIPLiteral(_ host: String) -> Bool {
        let bare = host.components(separatedBy: " (").first ?? host
        if bare.contains(":") { return true }
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.count <= 3 && $0.allSatisfy(\.isNumber) }
    }

    /// Registrable domain approximation (eTLD+1) for grouping hosts. IP addresses stay whole.
    static func baseDomain(_ host: String) -> String {
        if isIPLiteral(host) { return host }
        let parts = host.lowercased().split(separator: ".")
        guard parts.count > 2 else { return host.lowercased() }
        let twoLevelTLDs: Set<String> = ["co.uk", "com.tr", "org.tr", "net.tr", "gov.tr", "edu.tr", "com.au", "co.jp", "com.br", "co.kr", "com.cn", "co.in", "akamaized.net", "cloudfront.net", "amazonaws.com", "azureedge.net", "googleusercontent.com", "github.io", "herokuapp.com"]
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if twoLevelTLDs.contains(lastTwo), parts.count >= 3 { return parts.suffix(3).joined(separator: ".") }
        return lastTwo
    }
}
