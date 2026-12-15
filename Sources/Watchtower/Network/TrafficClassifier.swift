import Foundation
import SwiftUI

/// What a piece of traffic is *for*. Used to break an app's usage into understandable parts
/// (e.g. Discord: voice chat vs. updates vs. media).
enum TrafficCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case voiceVideo, streaming, updates, downloads, sync, api, realtime, telemetry, ads, web, gaming, p2p, dns, local, system, vpnTunnel, dpiRelay, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .voiceVideo: return String(localized: "Voice/video calls")
        case .streaming: return String(localized: "Video & music streaming")
        case .updates: return String(localized: "Updates")
        case .downloads: return String(localized: "Downloads & content (CDN)")
        case .sync: return String(localized: "Cloud sync & backup")
        case .api: return String(localized: "App data (API)")
        case .realtime: return String(localized: "Live connection (messages/notifications)")
        case .telemetry: return String(localized: "Telemetry & analytics")
        case .ads: return String(localized: "Ads")
        case .web: return String(localized: "Web pages")
        case .gaming: return String(localized: "Game servers")
        case .p2p: return String(localized: "Peer to peer (P2P)")
        case .dns: return String(localized: "DNS lookups")
        case .local: return String(localized: "Local network")
        case .system: return String(localized: "System services")
        case .vpnTunnel: return String(localized: "VPN tunnel (encrypted carrier)")
        case .dpiRelay: return String(localized: "DPI Bypass relay")
        case .other: return String(localized: "Other / short connections")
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
        case .voiceVideo: return String(localized: "Real-time audio/video packets (usually UDP). They flow at a steady rate while the call lasts.")
        case .streaming: return String(localized: "Video or music streaming. Higher quality means more usage.")
        case .updates: return String(localized: "The app updating itself. Usually in the background and large.")
        case .downloads: return String(localized: "Content such as images, attachments and game files downloaded from content delivery networks (CDNs).")
        case .sync: return String(localized: "Files syncing to or backing up to the cloud. Can be mostly upload.")
        case .api: return String(localized: "The app exchanging data with its own servers (messages, account info, content lists).")
        case .realtime: return String(localized: "Connections kept open all the time (WebSocket, push). Little data but always connected.")
        case .telemetry: return String(localized: "Usage statistics, crash reports, analytics data. Turning it off usually doesn't break the app.")
        case .ads: return String(localized: "Communication with ad networks.")
        case .web: return String(localized: "Web pages opened in the browser.")
        case .gaming: return String(localized: "Real-time communication with multiplayer game servers.")
        case .p2p: return String(localized: "Direct connections to other computers (torrents, game peers, file sharing).")
        case .dns: return String(localized: "Domain name lookups.")
        case .local: return String(localized: "Communication with devices at home/office (AirPlay, printer, iPhone, NAS).")
        case .system: return String(localized: "macOS system services.")
        case .vpnTunnel: return String(localized: "The tunnel through which the VPN app encrypts and carries other apps' traffic. This traffic is already shown split across the apps; it isn't counted twice.")
        case .dpiRelay: return String(localized: "Web traffic the DPI Bypass service forwards for apps. This traffic is already shown split across the apps; it isn't counted twice.")
        case .other: return String(localized: "Short connections opened and closed within the measuring interval, or traffic that could not be classified.")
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
            s("discord.media", .voiceVideo, String(localized: "Discord voice/video chat")),
            s("gateway.discord.gg", .realtime, String(localized: "Discord live message connection")),
            s("updates.discord.com", .updates, String(localized: "Discord update")),
            s("dl.discordapp.net", .updates, String(localized: "Discord update download")),
            s("cdn.discordapp.com", .downloads, String(localized: "Discord attachments and media")),
            s("media.discordapp.net", .downloads, String(localized: "Discord image/video previews")),
            s("images-ext-1.discordapp.net", .downloads, String(localized: "Discord external link images")),
            s("discord.com", .api, "Discord API"),
            s("discordapp.com", .api, "Discord API"),
            s("discord.gg", .api, "Discord"),
            // Spotify
            s("audio-ak-spotify-com.akamaized.net", .streaming, String(localized: "Spotify music streaming")),
            s("audio4-ak-spotify-com.akamaized.net", .streaming, String(localized: "Spotify music streaming")),
            k("audio-fa.scdn.co", .streaming, String(localized: "Spotify music streaming")),
            k("audio4-fa.scdn.co", .streaming, String(localized: "Spotify music streaming")),
            s("i.scdn.co", .downloads, String(localized: "Spotify cover images")),
            s("scdn.co", .streaming, String(localized: "Spotify content")),
            s("dealer.spotify.com", .realtime, String(localized: "Spotify live connection")),
            s("spclient.wg.spotify.com", .api, "Spotify API"),
            s("spotify.com", .api, "Spotify"),
            s("spotifycdn.com", .downloads, "Spotify CDN"),
            // Video
            s("googlevideo.com", .streaming, String(localized: "YouTube video streaming")),
            s("youtube.com", .web, "YouTube"),
            s("ytimg.com", .downloads, String(localized: "YouTube thumbnails")),
            s("nflxvideo.net", .streaming, String(localized: "Netflix video streaming")),
            s("nflximg.net", .downloads, String(localized: "Netflix images")),
            s("netflix.com", .api, "Netflix"),
            s("ttvnw.net", .streaming, String(localized: "Twitch stream")),
            s("jtvnw.net", .streaming, String(localized: "Twitch content")),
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
            s("aod.itunes.apple.com", .streaming, String(localized: "Apple Music streaming")),
            s("hls.itunes.apple.com", .streaming, String(localized: "Apple TV/Music streaming")),
            s("play.itunes.apple.com", .streaming, "Apple Music"),
            s("hls-svod.itunes.apple.com", .streaming, "Apple TV+ video"),
            s("fbcdn.net", .downloads, String(localized: "Facebook/Instagram media")),
            s("cdninstagram.com", .downloads, String(localized: "Instagram media")),
            s("twimg.com", .downloads, String(localized: "X (Twitter) media")),
            // Calls
            s("zoom.us", .api, "Zoom"),
            s("zoomgov.com", .api, "Zoom"),
            s("teams.microsoft.com", .api, "Microsoft Teams"),
            k("relay.teams", .voiceVideo, String(localized: "Teams call relay")),
            k("trouter", .realtime, String(localized: "Teams live connection")),
            s("skype.com", .voiceVideo, "Skype"),
            s("webex.com", .voiceVideo, "Webex"),
            s("meet.google.com", .voiceVideo, "Google Meet"),
            s("whatsapp.net", .api, "WhatsApp"),
            k("mmg.whatsapp.net", .downloads, String(localized: "WhatsApp media")),
            s("whatsapp.com", .api, "WhatsApp"),
            s("telegram.org", .api, "Telegram"),
            s("t.me", .api, "Telegram"),
            s("signal.org", .api, "Signal"),
            k("stun.", .voiceVideo, String(localized: "Call NAT traversal (STUN)")),
            k("turn.", .voiceVideo, String(localized: "Call relay (TURN)")),
            s("slack-edge.com", .downloads, String(localized: "Slack content")),
            k("wss-", .realtime, String(localized: "Live connection (WebSocket)")),
            s("slack.com", .api, "Slack"),
            s("facetime.apple.com", .voiceVideo, "FaceTime"),
            // Apple
            s("swcdn.apple.com", .updates, String(localized: "macOS software update")),
            s("swdist.apple.com", .updates, String(localized: "Apple update distribution")),
            s("swscan.apple.com", .updates, String(localized: "Update check")),
            s("updates.cdn-apple.com", .updates, String(localized: "Apple update")),
            s("mesu.apple.com", .updates, String(localized: "Apple update catalog")),
            s("gdmf.apple.com", .updates, String(localized: "Apple update check")),
            s("oscdn.apple.com", .updates, String(localized: "macOS download")),
            s("appldnld.apple.com", .updates, String(localized: "Apple download")),
            s("osrecovery.apple.com", .updates, String(localized: "macOS recovery")),
            s("push.apple.com", .realtime, String(localized: "Apple push notifications (APNs)")),
            s("icloud-content.com", .sync, String(localized: "iCloud Drive/Photos content")),
            s("icloud.com", .sync, "iCloud"),
            s("apple-cloudkit.com", .sync, String(localized: "iCloud (CloudKit) sync")),
            s("mzstatic.com", .downloads, String(localized: "App Store / Apple content")),
            s("xp.apple.com", .telemetry, String(localized: "Apple usage analytics")),
            s("metrics.icloud.com", .telemetry, String(localized: "iCloud metrics")),
            s("metrics.apple.com", .telemetry, String(localized: "Apple metrics")),
            s("securemetrics.apple.com", .telemetry, String(localized: "Apple metrics")),
            s("iadsdk.apple.com", .ads, String(localized: "Apple ad infrastructure")),
            s("api-adservices.apple.com", .ads, String(localized: "Apple ad infrastructure")),
            s("ocsp.apple.com", .system, String(localized: "Certificate check (OCSP)")),
            s("ocsp2.apple.com", .system, String(localized: "Certificate check (OCSP)")),
            s("aaplimg.com", .downloads, "Apple CDN"),
            s("cdn-apple.com", .downloads, "Apple CDN"),
            s("apple.com", .system, String(localized: "Apple services")),
            s("apple-dns.net", .system, String(localized: "Apple services")),
            // Google
            s("update.googleapis.com", .updates, String(localized: "Google update")),
            s("dl.google.com", .updates, String(localized: "Google download")),
            s("gvt1.com", .updates, String(localized: "Google update/download")),
            s("gvt2.com", .updates, String(localized: "Google update")),
            s("mtalk.google.com", .realtime, String(localized: "Google push notifications (FCM)")),
            s("googleusercontent.com", .downloads, String(localized: "Google content")),
            s("drive.google.com", .sync, "Google Drive"),
            s("clients4.google.com", .sync, String(localized: "Google sync")),
            s("clients6.google.com", .api, "Google API"),
            s("googleapis.com", .api, "Google API"),
            s("gstatic.com", .downloads, String(localized: "Google static content")),
            s("google-analytics.com", .telemetry, "Google Analytics"),
            s("app-measurement.com", .telemetry, String(localized: "Firebase analytics")),
            s("firebaselogging-pa.googleapis.com", .telemetry, String(localized: "Firebase logs")),
            s("crashlytics.com", .telemetry, String(localized: "Crashlytics crash report")),
            s("doubleclick.net", .ads, String(localized: "Google ads")),
            s("googlesyndication.com", .ads, String(localized: "Google ads")),
            s("googleadservices.com", .ads, String(localized: "Google ads")),
            s("adservice.google.com", .ads, String(localized: "Google ads")),
            s("google.com", .web, "Google"),
            // Microsoft
            s("officecdn.microsoft.com", .updates, String(localized: "Microsoft Office update")),
            s("officecdn-microsoft-com.akamaized.net", .updates, String(localized: "Office update")),
            s("delivery.mp.microsoft.com", .updates, String(localized: "Microsoft update")),
            s("update.code.visualstudio.com", .updates, String(localized: "VS Code update")),
            s("vscode-update.azurewebsites.net", .updates, String(localized: "VS Code update")),
            s("events.data.microsoft.com", .telemetry, String(localized: "Microsoft telemetry")),
            s("vortex.data.microsoft.com", .telemetry, String(localized: "Microsoft telemetry")),
            s("telemetry.microsoft.com", .telemetry, String(localized: "Microsoft telemetry")),
            s("appcenter.ms", .telemetry, String(localized: "App Center analytics")),
            s("onedrive.live.com", .sync, "OneDrive"),
            s("storage.live.com", .sync, String(localized: "OneDrive storage")),
            s("1drv.com", .sync, "OneDrive"),
            s("sharepoint.com", .sync, "SharePoint/OneDrive"),
            s("office.com", .api, "Microsoft 365"),
            s("office.net", .api, "Microsoft 365"),
            s("microsoft.com", .api, "Microsoft"),
            // Dev / packages
            s("objects.githubusercontent.com", .downloads, String(localized: "GitHub download")),
            s("release-assets.githubusercontent.com", .downloads, String(localized: "GitHub release download")),
            s("githubusercontent.com", .downloads, String(localized: "GitHub content")),
            s("github.com", .api, "GitHub"),
            s("registry.npmjs.org", .downloads, String(localized: "npm packages")),
            s("files.pythonhosted.org", .downloads, String(localized: "Python packages")),
            s("pypi.org", .downloads, String(localized: "Python packages")),
            s("crates.io", .downloads, String(localized: "Rust packages")),
            s("proxy.golang.org", .downloads, String(localized: "Go modules")),
            s("ghcr.io", .downloads, String(localized: "Homebrew/container packages")),
            s("formulae.brew.sh", .updates, String(localized: "Homebrew update")),
            s("docker.io", .downloads, String(localized: "Docker images")),
            s("docker.com", .downloads, "Docker"),
            s("anthropic.com", .api, "Anthropic (Claude)"),
            s("claude.ai", .api, "Claude"),
            s("openai.com", .api, "OpenAI"),
            s("deepseek.com", .api, "DeepSeek"),
            // Gaming
            s("steamcontent.com", .updates, String(localized: "Steam game download/update")),
            s("steampipe.akamaized.net", .updates, String(localized: "Steam game download")),
            s("steamserver.net", .gaming, String(localized: "Steam connection server")),
            s("steamstatic.com", .downloads, String(localized: "Steam images")),
            s("steampowered.com", .api, "Steam"),
            s("steamcommunity.com", .web, String(localized: "Steam Community")),
            s("valve.net", .gaming, String(localized: "Valve game server")),
            s("rbxcdn.com", .downloads, String(localized: "Roblox content/game files")),
            s("roblox.com", .api, "Roblox API"),
            s("epicgames-download1.akamaized.net", .updates, String(localized: "Epic Games download")),
            s("download.epicgames.com", .updates, String(localized: "Epic Games download")),
            s("epicgames.com", .api, "Epic Games"),
            s("epicgames.dev", .gaming, "Epic Online Services"),
            s("riotgames.com", .gaming, "Riot Games"),
            s("battle.net", .gaming, "Battle.net"),
            s("blizzard.com", .gaming, "Blizzard"),
            s("playfabapi.com", .gaming, String(localized: "PlayFab game service")),
            s("xboxlive.com", .gaming, "Xbox Live"),
            s("minecraft.net", .gaming, "Minecraft"),
            s("mojang.com", .gaming, "Minecraft"),
            // Cloud storage
            s("dropbox.com", .sync, "Dropbox"),
            s("dropboxapi.com", .sync, "Dropbox"),
            s("dropboxusercontent.com", .sync, String(localized: "Dropbox content")),
            s("box.com", .sync, "Box"),
            s("mega.nz", .sync, "MEGA"),
            s("mega.co.nz", .sync, "MEGA"),
            s("backblazeb2.com", .sync, String(localized: "Backblaze backup")),
            s("s3.amazonaws.com", .sync, String(localized: "Amazon S3 storage")),
            // Telemetry & analytics vendors
            s("sentry.io", .telemetry, String(localized: "Sentry error report")),
            s("segment.io", .telemetry, String(localized: "Segment analytics")),
            s("segment.com", .telemetry, String(localized: "Segment analytics")),
            s("amplitude.com", .telemetry, String(localized: "Amplitude analytics")),
            s("mixpanel.com", .telemetry, String(localized: "Mixpanel analytics")),
            s("datadoghq.com", .telemetry, String(localized: "Datadog monitoring")),
            s("datadoghq.eu", .telemetry, String(localized: "Datadog monitoring")),
            s("newrelic.com", .telemetry, String(localized: "New Relic monitoring")),
            s("nr-data.net", .telemetry, String(localized: "New Relic monitoring")),
            s("bugsnag.com", .telemetry, String(localized: "Bugsnag error report")),
            s("statsig.com", .telemetry, String(localized: "Statsig experiments/analytics")),
            s("featuregates.org", .telemetry, "Statsig"),
            s("launchdarkly.com", .telemetry, String(localized: "LaunchDarkly feature flags")),
            s("appsflyer.com", .telemetry, String(localized: "AppsFlyer tracking")),
            s("adjust.com", .telemetry, String(localized: "Adjust tracking")),
            s("branch.io", .telemetry, String(localized: "Branch tracking")),
            s("braze.com", .telemetry, String(localized: "Braze marketing")),
            s("hotjar.com", .telemetry, "Hotjar"),
            s("clarity.ms", .telemetry, "Microsoft Clarity"),
            s("scorecardresearch.com", .telemetry, String(localized: "Telemetry")),
            s("chartbeat.net", .telemetry, "Chartbeat"),
            k("telemetry", .telemetry, String(localized: "Telemetry")),
            k("analytics", .telemetry, String(localized: "Analytics")),
            k("metrics", .telemetry, String(localized: "Metrics")),
            k("crashreport", .telemetry, String(localized: "Crash report")),
            k("tracking", .telemetry, String(localized: "Tracking")),
            // Ads
            s("adnxs.com", .ads, String(localized: "Ad network")),
            s("criteo.com", .ads, String(localized: "Criteo ads")),
            s("criteo.net", .ads, String(localized: "Criteo ads")),
            s("taboola.com", .ads, String(localized: "Taboola ads")),
            s("outbrain.com", .ads, String(localized: "Outbrain ads")),
            s("applovin.com", .ads, String(localized: "AppLovin ads")),
            s("unityads.unity3d.com", .ads, String(localized: "Unity ads")),
            s("adsrvr.org", .ads, String(localized: "Ad network")),
            s("rubiconproject.com", .ads, String(localized: "Ad network")),
            s("pubmatic.com", .ads, String(localized: "Ad network")),
            s("amazon-adsystem.com", .ads, String(localized: "Amazon ads")),
            s("moatads.com", .ads, String(localized: "Ad measurement")),
            k("adserver", .ads, String(localized: "Ad server")),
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
            k("update", .updates, String(localized: "Update")),
            k("upgrade", .updates, String(localized: "Update")),
            k("download", .downloads, String(localized: "Download")),
            k("cdn", .downloads, String(localized: "Content delivery network")),
            k("static", .downloads, String(localized: "Static content")),
            k("media", .downloads, String(localized: "Media")),
            k("push", .realtime, String(localized: "Push notification")),
            k("gateway", .realtime, String(localized: "Live connection")),
            k("websocket", .realtime, "WebSocket"),
            k("realtime", .realtime, String(localized: "Live connection")),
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
        if isVPNCarrier { return Result(category: .vpnTunnel, label: String(localized: "Encrypted VPN tunnel")) }
        // "Local" must mean the bytes never left the local network: totals for the internet leave it out.
        if remoteIP == "*" || remoteIP.isEmpty {
            // A socket with no fixed peer (listeners, WebRTC, QUIC pools) can carry internet traffic too; only the
            // discovery ports are surely local.
            if [5353, 1900, 137, 138].contains(localPort) { return Result(category: .local, label: IPKit.localLabel(remoteIP, port: localPort)) }
        } else if !viaVPN && IPKit.isLocal(remoteIP) {
            // A private address reached through a VPN is a remote (company) network, not this one.
            return Result(category: .local, label: IPKit.localLabel(remoteIP, port: remotePort))
        }
        if remotePort == 53 || remotePort == 853 || remotePort == 5353 { return Result(category: .dns, label: remotePort == 853 ? String(localized: "Encrypted DNS (DoT)") : "DNS") }

        // Process-specific knowledge for system daemons
        switch execName {
        case "softwareupdated", "softwareupdate", "mobileassetd", "MobileAssetUpdater": return Result(category: .updates, label: String(localized: "Apple software update"))
        case "apsd": return Result(category: .realtime, label: String(localized: "Apple push notifications (APNs)"))
        case "bird", "cloudd", "cloudphotod", "photolibraryd", "fileproviderd": return Result(category: .sync, label: String(localized: "iCloud sync"))
        case "avconferenced": return Result(category: .voiceVideo, label: String(localized: "FaceTime call"))
        case "backupd": return Result(category: .sync, label: String(localized: "Time Machine network backup"))
        case "mDNSResponder": return Result(category: .dns, label: String(localized: "DNS lookup"))
        case "appstoreagent", "storedownloadd": return Result(category: .updates, label: String(localized: "App Store download"))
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
        if tc == "VO" || tc == "VI" || tc == "AV" { return Result(category: .voiceVideo, label: String(localized: "Traffic with audio/video priority")) }

        if let org = IPKit.organization(remoteIP) {
            if org.contains("Discord") && isUDP { return Result(category: .voiceVideo, label: String(localized: "Discord voice server")) }
            if org.contains("Valve") { return Result(category: .gaming, label: org) }
            if org.contains("Roblox") { return Result(category: isUDP ? .gaming : .api, label: isUDP ? String(localized: "Roblox game server") : "Roblox") }
            if org.contains("Netflix") { return Result(category: .streaming, label: "Netflix video") }
            if org.contains("Zoom") { return Result(category: isUDP ? .voiceVideo : .api, label: "Zoom") }
        }

        if isUDP && remotePort != 443 {
            if callApps.contains(appName) { return Result(category: .voiceVideo, label: String(localized: "Real-time media (UDP)")) }
            if remotePort >= 1024 && localPort >= 1024 {
                return Result(category: .gaming, label: String(localized: "Real-time UDP (game/call)"))
            }
        }
        if tc == "BK" || tc == "BK_SYS" { return Result(category: .downloads, label: String(localized: "Background transfer")) }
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
        case 1900: return String(localized: "UPnP/SSDP discovery")
        case 137, 138, 139, 445: return String(localized: "File sharing (SMB)")
        case 548: return String(localized: "AFP file sharing")
        case 7000, 7100: return "AirPlay"
        case 631: return String(localized: "Printer (IPP)")
        case 22: return "SSH"
        case 5900: return String(localized: "Screen sharing")
        case 3689: return String(localized: "Music sharing")
        default: break
        }
        if ip.hasPrefix("127.") || ip == "::1" { return "Bu Mac (loopback)" }
        if ip.lowercased().hasPrefix("fe80") || ip.hasPrefix("169.254.") { return String(localized: "Link-local (AirDrop/Continuity/USB)") }
        if ip.hasPrefix("224.") || ip.hasPrefix("239.") || ip.lowercased().hasPrefix("ff") { return String(localized: "Multicast") }
        return String(localized: "Local network device")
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
