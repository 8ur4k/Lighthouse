import Foundation

/// Built-in knowledge about common macOS processes: what they are, why they may be busy, and whether
/// it is safe to stop them. This is the offline "brain" used when AI is not configured.
struct ProcessKnowledge {
    let friendly: String
    let summary: String
    let busyReason: String?
    let safety: Safety
    enum Safety { case critical, system, safeToQuit }
}

enum KnownProcesses {
    static let table: [String: ProcessKnowledge] = [
        "io.watchtower.dpi": .init(friendly: String(localized: "DPI Bypass service"), summary: String(localized: "Lighthouse's DPI Bypass service: it forwards web connections so they get past internet blocks, and encrypts DNS lookups."),
                                   busyReason: String(localized: "It uses resources during heavy downloads or video because it carries the apps' traffic."), safety: .critical),
        "kernel_task": .init(friendly: String(localized: "Kernel (kernel_task)"), summary: String(localized: "The macOS kernel. It manages hardware, memory and drivers."),
                             busyReason: String(localized: "High CPU is usually thermal throttling to prevent overheating; it drops once the Mac cools down."), safety: .critical),
        "launchd": .init(friendly: String(localized: "launchd (system launcher)"), summary: String(localized: "The ancestor of all processes; it starts and manages services."), busyReason: nil, safety: .critical),
        "WindowServer": .init(friendly: String(localized: "Window Server"), summary: String(localized: "Manages everything drawn on screen (windows, animations)."),
                              busyReason: String(localized: "Many windows, high-resolution/multiple displays or animated content raise CPU/GPU use."), safety: .critical),
        "loginwindow": .init(friendly: String(localized: "Login Window"), summary: String(localized: "Manages the user session. Ending it logs you out."), busyReason: nil, safety: .critical),
        "mds": .init(friendly: String(localized: "Spotlight (metadata server)"), summary: String(localized: "Manages the Spotlight search index."), busyReason: String(localized: "Indexes when new files are added or after an update; it is temporary."), safety: .system),
        "mds_stores": .init(friendly: String(localized: "Spotlight index store"), summary: String(localized: "Updates the Spotlight index database."), busyReason: String(localized: "Runs hard after copying files, mounting a new disk or a system update; it can take minutes to hours."), safety: .system),
        "mdworker_shared": .init(friendly: String(localized: "Spotlight worker"), summary: String(localized: "Reads the contents of files for Spotlight."), busyReason: String(localized: "Goes up when there are many new files (e.g. downloads, project folders)."), safety: .system),
        "mdworker": .init(friendly: String(localized: "Spotlight worker"), summary: String(localized: "Indexes file contents for Spotlight."), busyReason: nil, safety: .system),
        "corespotlightd": .init(friendly: "Core Spotlight", summary: String(localized: "Makes in-app content (Notes, Mail...) searchable."), busyReason: nil, safety: .system),
        "photoanalysisd": .init(friendly: String(localized: "Photo analysis"), summary: String(localized: "Analyzes faces and objects in the Photos library."), busyReason: String(localized: "Runs hard when many photos are added, while the Mac is idle and plugged in."), safety: .system),
        "mediaanalysisd": .init(friendly: String(localized: "Media analysis"), summary: String(localized: "Analyzes photo/video content (text recognition, scene detection)."), busyReason: String(localized: "It is temporary; it stops when the analysis is done."), safety: .system),
        "bird": .init(friendly: String(localized: "iCloud Drive sync"), summary: String(localized: "Syncs iCloud Drive files."), busyReason: String(localized: "Uses network and CPU while large files upload/download."), safety: .system),
        "cloudd": .init(friendly: String(localized: "iCloud services"), summary: String(localized: "Syncs CloudKit data (Notes, Photos, app data)."), busyReason: String(localized: "Can create heavy network traffic during sync."), safety: .system),
        "nsurlsessiond": .init(friendly: String(localized: "Background download service"), summary: String(localized: "Downloads/uploads files in the background for apps (updates, podcasts, iCloud)."), busyReason: String(localized: "It may be doing a large download for another app."), safety: .system),
        "softwareupdated": .init(friendly: String(localized: "Software Update"), summary: String(localized: "Checks for and downloads macOS updates."), busyReason: String(localized: "Uses a lot of network while downloading an update."), safety: .system),
        "backupd": .init(friendly: "Time Machine", summary: String(localized: "Makes Time Machine backups."), busyReason: String(localized: "Uses disk and CPU during backups."), safety: .system),
        "XprotectService": .init(friendly: String(localized: "XProtect (malware scanning)"), summary: String(localized: "Apple's built-in malware scanner."), busyReason: String(localized: "Scans when a new app/file is opened."), safety: .system),
        "XProtect": .init(friendly: "XProtect", summary: String(localized: "Apple's built-in malware protection."), busyReason: nil, safety: .system),
        "syspolicyd": .init(friendly: "Gatekeeper", summary: String(localized: "Verifies apps' signatures and notarization."), busyReason: String(localized: "Newly downloaded apps are verified on first launch."), safety: .system),
        "trustd": .init(friendly: String(localized: "Certificate verification"), summary: String(localized: "Verifies SSL and code signing certificates."), busyReason: nil, safety: .system),
        "mDNSResponder": .init(friendly: String(localized: "DNS resolver"), summary: String(localized: "Turns domain names into IP addresses; manages Bonjour services."), busyReason: String(localized: "An app may be making a lot of DNS lookups."), safety: .critical),
        "apsd": .init(friendly: String(localized: "Apple Push notifications"), summary: String(localized: "Keeps Apple's push notification connection open."), busyReason: nil, safety: .system),
        "coreaudiod": .init(friendly: String(localized: "Audio system"), summary: String(localized: "Manages all audio input/output."), busyReason: nil, safety: .critical),
        "bluetoothd": .init(friendly: "Bluetooth", summary: String(localized: "Manages Bluetooth connections."), busyReason: nil, safety: .system),
        "airportd": .init(friendly: String(localized: "Wi-Fi service"), summary: String(localized: "Manages the Wi-Fi connection."), busyReason: String(localized: "Goes up during network scans or connection problems."), safety: .system),
        "configd": .init(friendly: String(localized: "Network configuration"), summary: String(localized: "Manages network settings and interfaces."), busyReason: nil, safety: .critical),
        "symptomsd": .init(friendly: String(localized: "Network diagnostics service"), summary: String(localized: "Collects network usage statistics."), busyReason: nil, safety: .system),
        "rapportd": .init(friendly: String(localized: "Continuity"), summary: String(localized: "Talks to nearby Apple devices (Handoff, AirDrop discovery)."), busyReason: nil, safety: .system),
        "sharingd": .init(friendly: String(localized: "Sharing (AirDrop)"), summary: String(localized: "Manages AirDrop and sharing features."), busyReason: nil, safety: .system),
        "ContinuityCaptureAgent": .init(friendly: String(localized: "Continuity Camera"), summary: String(localized: "Lets the iPhone be used as a camera for the Mac."), busyReason: String(localized: "Creates heavy video traffic on the local network while the iPhone camera is used."), safety: .system),
        "UniversalControl": .init(friendly: String(localized: "Universal Control"), summary: String(localized: "Lets you control an iPad and other Macs with the same keyboard/mouse."), busyReason: nil, safety: .system),
        "suggestd": .init(friendly: String(localized: "Siri Suggestions"), summary: String(localized: "Makes suggestions from data such as Mail and Messages."), busyReason: String(localized: "Analyzes when new data arrives."), safety: .system),
        "knowledge-agent": .init(friendly: String(localized: "Knowledge agent"), summary: String(localized: "Collects information from usage data for suggestions."), busyReason: nil, safety: .system),
        "fileproviderd": .init(friendly: String(localized: "File provider"), summary: String(localized: "Manages cloud folders such as iCloud Drive, Dropbox, OneDrive."), busyReason: String(localized: "Goes up during cloud sync."), safety: .system),
        "secd": .init(friendly: String(localized: "Keychain"), summary: String(localized: "Manages passwords and certificates securely."), busyReason: nil, safety: .critical),
        "accountsd": .init(friendly: "Hesaplar", summary: String(localized: "Manages internet accounts."), busyReason: nil, safety: .system),
        "logd": .init(friendly: String(localized: "System log"), summary: String(localized: "Records the system logs."), busyReason: String(localized: "An app may be writing too many logs."), safety: .critical),
        "powerd": .init(friendly: String(localized: "Power management"), summary: String(localized: "Sleep/wake and energy management."), busyReason: nil, safety: .critical),
        "distnoted": .init(friendly: String(localized: "Notification distributor"), summary: String(localized: "Passes notifications between processes."), busyReason: nil, safety: .system),
        "cfprefsd": .init(friendly: String(localized: "Preferences service"), summary: String(localized: "Reads/writes app settings."), busyReason: String(localized: "An app may be changing its settings too often."), safety: .system),
        "Dock": .init(friendly: "Dock", summary: String(localized: "Dock, Mission Control and Launchpad."), busyReason: nil, safety: .system),
        "Finder": .init(friendly: "Finder", summary: String(localized: "File manager and desktop."), busyReason: String(localized: "Previews of large folders or network disks can slow it down."), safety: .safeToQuit),
        "SystemUIServer": .init(friendly: String(localized: "Menu bar"), summary: String(localized: "System icons in the menu bar."), busyReason: nil, safety: .system),
        "ControlCenter": .init(friendly: String(localized: "Control Center"), summary: String(localized: "Control Center and menu bar items."), busyReason: nil, safety: .system),
        "NotificationCenter": .init(friendly: String(localized: "Notification Center"), summary: String(localized: "Shows notifications and widgets."), busyReason: nil, safety: .system),
        "WallpaperAgent": .init(friendly: String(localized: "Wallpaper"), summary: String(localized: "Draws the desktop background (including dynamic wallpapers)."), busyReason: String(localized: "Moving/dynamic wallpapers use the GPU."), safety: .system),
        "com.apple.WebKit.WebContent": .init(friendly: "Safari / WebKit sekmesi", summary: String(localized: "Runs the content of a web page."), busyReason: String(localized: "A heavy website (video, ads, web app) is running."), safety: .safeToQuit),
        "com.apple.WebKit.Networking": .init(friendly: String(localized: "WebKit network process"), summary: String(localized: "Network traffic of Safari and WebKit-based apps."), busyReason: String(localized: "A download or a heavy page load."), safety: .system),
        "com.apple.WebKit.GPU": .init(friendly: String(localized: "WebKit graphics process"), summary: String(localized: "Graphics/video processing for web pages."), busyReason: String(localized: "Video or WebGL content is playing."), safety: .system),
        "avconferenced": .init(friendly: String(localized: "FaceTime call engine"), summary: String(localized: "Carries audio/video of FaceTime and system calls."), busyReason: String(localized: "Uses a lot of network during a call."), safety: .system),
        "callservicesd": .init(friendly: String(localized: "Call service"), summary: String(localized: "Manages phone and FaceTime calls."), busyReason: nil, safety: .system),
        "imagent": .init(friendly: "iMessage", summary: String(localized: "Messages and the iMessage connection."), busyReason: nil, safety: .system),
        "identityservicesd": .init(friendly: String(localized: "Apple identity services"), summary: String(localized: "iMessage/FaceTime identities and keys."), busyReason: nil, safety: .system),
        "parsecd": .init(friendly: String(localized: "Siri/Spotlight suggestions"), summary: String(localized: "Fetches online suggestions for Spotlight and Safari."), busyReason: nil, safety: .system),
        "siriactionsd": .init(friendly: String(localized: "Siri actions"), summary: String(localized: "Shortcuts and Siri actions."), busyReason: nil, safety: .system),
        "assistantd": .init(friendly: "Siri", summary: String(localized: "Siri assistant."), busyReason: nil, safety: .system),
        "biomed": .init(friendly: String(localized: "Biome (usage data)"), summary: String(localized: "Records app usage data for personalization."), busyReason: nil, safety: .system),
        "amsaccountsd": .init(friendly: String(localized: "App Store account"), summary: String(localized: "App Store account service."), busyReason: nil, safety: .system),
        "appstoreagent": .init(friendly: String(localized: "App Store agent"), summary: String(localized: "Downloads App Store updates."), busyReason: String(localized: "App updates are downloading."), safety: .system),
        "commerce": .init(friendly: String(localized: "App Store purchases"), summary: String(localized: "App Store transactions."), busyReason: nil, safety: .system),
        "spindump": .init(friendly: String(localized: "Hang analysis"), summary: String(localized: "Creates diagnostic reports for apps that are not responding."), busyReason: String(localized: "An app froze and a report is being prepared."), safety: .system),
        "ReportCrash": .init(friendly: String(localized: "Crash reporter"), summary: String(localized: "Creates reports for apps that crashed."), busyReason: String(localized: "An app may be crashing again and again."), safety: .system),
        "diagnosticd": .init(friendly: String(localized: "Diagnostics service"), summary: String(localized: "Collects system diagnostic data."), busyReason: nil, safety: .system),
        "sysmond": .init(friendly: String(localized: "System monitoring"), summary: String(localized: "Provides process information to tools such as Activity Monitor."), busyReason: nil, safety: .system),
        "runningboardd": .init(friendly: String(localized: "Process lifecycle"), summary: String(localized: "Manages apps' background priorities."), busyReason: nil, safety: .critical),
        "thermalmonitord": .init(friendly: String(localized: "Thermal monitoring"), summary: String(localized: "Watches the temperature and throttles performance when needed."), busyReason: nil, safety: .critical),
        "corebrightnessd": .init(friendly: String(localized: "Brightness"), summary: String(localized: "Display brightness and Night Shift."), busyReason: nil, safety: .system),
        "locationd": .init(friendly: String(localized: "Location services"), summary: String(localized: "Provides location information (Wi-Fi based)."), busyReason: nil, safety: .system),
        "nehelper": .init(friendly: String(localized: "Network extension helper"), summary: String(localized: "VPN and content filter configurations."), busyReason: nil, safety: .system),
        "nesessionmanager": .init(friendly: String(localized: "VPN session manager"), summary: String(localized: "Manages VPN connections."), busyReason: nil, safety: .system),
        "neagent": .init(friendly: String(localized: "VPN agent"), summary: String(localized: "Runs network extension (VPN) plug-ins."), busyReason: nil, safety: .system),
        "tccd": .init(friendly: String(localized: "Privacy permissions (TCC)"), summary: String(localized: "Checks permissions such as camera, microphone and file access."), busyReason: nil, safety: .critical),
        "opendirectoryd": .init(friendly: String(localized: "Directory services"), summary: String(localized: "User accounts and authentication."), busyReason: nil, safety: .critical),
        "notifyd": .init(friendly: String(localized: "Notification service"), summary: String(localized: "In-system notifications."), busyReason: nil, safety: .critical),
        "usbd": .init(friendly: String(localized: "USB service"), summary: String(localized: "Manages USB devices."), busyReason: nil, safety: .system),
        "diskarbitrationd": .init(friendly: String(localized: "Disk mounting"), summary: String(localized: "Mounts/unmounts disks."), busyReason: nil, safety: .critical),
        "fseventsd": .init(friendly: String(localized: "File events"), summary: String(localized: "Records file changes (for Time Machine, Spotlight)."), busyReason: String(localized: "Lots of files are changing."), safety: .critical),
        "revisiond": .init(friendly: String(localized: "Document versions"), summary: String(localized: "Automatic version history of documents."), busyReason: nil, safety: .system),
        "hidd": .init(friendly: String(localized: "Input devices"), summary: String(localized: "Keyboard, mouse and trackpad input."), busyReason: nil, safety: .critical),
        "audioclocksyncd": .init(friendly: String(localized: "Audio clock"), summary: String(localized: "Audio device synchronization."), busyReason: nil, safety: .system),
        "softwareupdate_notify_agent": .init(friendly: String(localized: "Update notification"), summary: String(localized: "Shows update notifications."), busyReason: nil, safety: .system),
        "amfid": .init(friendly: String(localized: "Code signature check"), summary: String(localized: "Verifies apps' code signatures while they run."), busyReason: nil, safety: .critical),
        "endpointsecurityd": .init(friendly: "Endpoint Security", summary: String(localized: "Provides system events to security software."), busyReason: nil, safety: .critical),
        "Spotlight": .init(friendly: String(localized: "Spotlight interface"), summary: String(localized: "The Spotlight search window."), busyReason: nil, safety: .system),
        "photolibraryd": .init(friendly: String(localized: "Photos library"), summary: String(localized: "Manages the Photos library and syncs iCloud Photos."), busyReason: String(localized: "Uses a lot of network while iCloud Photos syncs."), safety: .system),
        "cloudphotod": .init(friendly: String(localized: "iCloud Photos"), summary: String(localized: "Syncs photos with iCloud."), busyReason: String(localized: "Photos are uploading/downloading."), safety: .system),
        "AMPDeviceDiscoveryAgent": .init(friendly: String(localized: "Device discovery"), summary: String(localized: "Detects connected iPhones/iPads."), busyReason: nil, safety: .system),
        "MobileDeviceUpdater": .init(friendly: String(localized: "iOS device updater"), summary: String(localized: "Downloads software for connected iOS devices."), busyReason: nil, safety: .system),
        "Google Chrome Helper": .init(friendly: String(localized: "Chrome helper"), summary: String(localized: "A Chrome tab, extension or service process."), busyReason: String(localized: "Open tabs or extensions are using resources."), safety: .safeToQuit),
        "GoogleUpdater": .init(friendly: String(localized: "Google updater"), summary: String(localized: "Updates Chrome and Google apps."), busyReason: String(localized: "Downloading an update."), safety: .safeToQuit),
        "ksfetch": .init(friendly: String(localized: "Google update downloader"), summary: String(localized: "Google Keystone update downloader."), busyReason: String(localized: "Downloading an update."), safety: .safeToQuit),
        "Microsoft AutoUpdate": .init(friendly: String(localized: "Microsoft updater"), summary: String(localized: "Updates Office and Microsoft apps."), busyReason: nil, safety: .safeToQuit),
        "node": .init(friendly: "Node.js", summary: String(localized: "JavaScript runtime (developer tools, servers)."), busyReason: String(localized: "A development server or a build is running."), safety: .safeToQuit),
        "python3": .init(friendly: "Python", summary: String(localized: "Python script."), busyReason: nil, safety: .safeToQuit),
        "Python": .init(friendly: "Python", summary: String(localized: "Python script."), busyReason: nil, safety: .safeToQuit),
        "java": .init(friendly: "Java", summary: String(localized: "Java app (Minecraft, developer tools...)."), busyReason: nil, safety: .safeToQuit),
        "com.docker.backend": .init(friendly: "Docker", summary: String(localized: "Docker Desktop backend."), busyReason: String(localized: "Containers are running."), safety: .safeToQuit),
        "qemu-system-aarch64": .init(friendly: String(localized: "Virtual machine (QEMU)"), summary: String(localized: "Runs a virtual machine."), busyReason: nil, safety: .safeToQuit),
        "HSSHydraNetworkExtension": .init(friendly: String(localized: "Hotspot Shield VPN tunnel"), summary: String(localized: "Carries Hotspot Shield VPN's encrypted tunnel traffic."), busyReason: String(localized: "All traffic going through the VPN passes this process."), safety: .safeToQuit),
        "CloudflareWARP": .init(friendly: "Cloudflare WARP", summary: String(localized: "Cloudflare WARP VPN/DNS client."), busyReason: nil, safety: .safeToQuit),
        "com.apple.geod": .init(friendly: String(localized: "Location and maps service"), summary: String(localized: "Talks to Apple servers for Maps, Weather and location-based features."), busyReason: nil, safety: .system),
        "geod": .init(friendly: String(localized: "Location and maps service"), summary: String(localized: "Talks to Apple servers for Maps, Weather and location-based features."), busyReason: nil, safety: .system),
        "com.apple.Safari.SafeBrowsing.Service": .init(friendly: String(localized: "Safari Safe Browsing"), summary: String(localized: "Keeps the list of harmful and fake sites up to date."), busyReason: nil, safety: .system),
        "IMTransferAgent": .init(friendly: String(localized: "Messages file transfer"), summary: String(localized: "Transfers photos and files sent and received with iMessage."), busyReason: String(localized: "A large photo/video is being sent or received."), safety: .system),
        "wifip2pd": .init(friendly: String(localized: "Wi‑Fi direct connection"), summary: String(localized: "Manages direct device-to-device Wi‑Fi for AirDrop, AirPlay and Sidecar."), busyReason: nil, safety: .system),
        "AddressBookSourceSync": .init(friendly: String(localized: "Contacts sync"), summary: String(localized: "Syncs Contacts with iCloud and other accounts."), busyReason: nil, safety: .system),
        "AMPLibraryAgent": .init(friendly: String(localized: "Music and TV library"), summary: String(localized: "Manages and syncs the library of the Music and TV apps."), busyReason: String(localized: "Library sync or artwork download in progress."), safety: .system),
        "netbiosd": .init(friendly: String(localized: "NetBIOS name service"), summary: String(localized: "Announces the computer's name for file sharing on Windows networks."), busyReason: nil, safety: .system),
        "com.apple.DriverKit-AppleBCMWLAN": .init(friendly: String(localized: "Wi‑Fi driver"), summary: String(localized: "The system driver that runs the Mac's Wi‑Fi hardware."), busyReason: String(localized: "Goes up during heavy Wi‑Fi traffic or network scans."), safety: .critical),
        "usbaudiod": .init(friendly: String(localized: "USB audio service"), summary: String(localized: "Carries sound for USB microphones, headphones and sound cards."), busyReason: String(localized: "A USB audio device is in use."), safety: .system),
        "launchservicesd": .init(friendly: String(localized: "App registration service"), summary: String(localized: "Keeps track of installed apps and which app opens which file."), busyReason: String(localized: "Runs briefly when a new app is installed or many files are opened."), safety: .critical),
        "claude": .init(friendly: "Claude Code", summary: String(localized: "Anthropic's AI coding tool that runs in the command line."), busyReason: String(localized: "Working on a coding task."), safety: .safeToQuit),
    ]

    static func lookup(_ execName: String) -> ProcessKnowledge? {
        if let k = table[execName] { return k }
        // Chromium/Electron helpers: "X Helper (Renderer)" etc.
        if execName.contains(" Helper") {
            let base = execName.components(separatedBy: " Helper").first ?? execName
            return ProcessKnowledge(friendly: String(localized: "\(base) helper process"), summary: String(localized: "A subprocess of \(base) (tab, graphics or network service)."),
                                    busyReason: String(localized: "An open window/tab or extension in \(base) is using resources."), safety: .safeToQuit)
        }
        if execName.hasPrefix("com.apple.") {
            return ProcessKnowledge(friendly: execName, summary: String(localized: "Apple system service (XPC)."), busyReason: nil, safety: .system)
        }
        return nil
    }

    static func friendlyName(_ execName: String) -> String? {
        if let f = table[execName]?.friendly { return f }
        if execName.hasPrefix("com.apple.DriverKit-") { return String(localized: "Driver: ") + execName.dropFirst("com.apple.DriverKit-".count) }
        return nil
    }

    /// Processes that must never be terminated from Lighthouse.
    static let protectedNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "logd", "opendirectoryd", "configd", "notifyd",
        "securityd", "secd", "tccd", "amfid", "diskarbitrationd", "fseventsd", "powerd", "runningboardd", "hidd", "coreaudiod",
        "mDNSResponder", "thermalmonitord", "Lighthouse", "Watchtower", "io.watchtower.helper", "io.watchtower.dpi",
    ]
}
