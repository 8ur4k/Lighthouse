// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lighthouse",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Lighthouse", targets: ["Lighthouse"]),
        .executable(name: "LighthouseHelper", targets: ["LighthouseHelper"]),
        .executable(name: "lighthouse-mcp", targets: ["LighthouseMCP"]),
        .executable(name: "LighthouseDPI", targets: ["LighthouseDPI"]),
        .executable(name: "LighthouseReplay", targets: ["LighthouseReplay"]),
        .executable(name: "LighthouseConnect", targets: ["LighthouseConnect"]),
        .executable(name: "LighthouseLab", targets: ["LighthouseLab"]),
    ],
    targets: [
        // libpcap + Apple pktap extensions (used by the privileged helper for DNS/SNI attribution)
        .systemLibrary(name: "CPcap", path: "Sources/CPcap"),

        // Shared code: JSON values, IPC framing, nettop parsing, protocol definitions
        .target(name: "LighthouseKit", dependencies: ["CHeat"], path: "Sources/LighthouseKit"),
        // Temperatures and fans: the system controller and the sensors macOS names itself (its functions are C only)
        .target(name: "CHeat", path: "Sources/CHeat", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),

        // The SwiftUI application
        .executableTarget(
            name: "Lighthouse",
            dependencies: ["LighthouseKit", "LighthouseReplayKit", "LighthouseFlow"],
            path: "Sources/Lighthouse",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Quartz"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("Security"),
                .linkedLibrary("sqlite3"),
            ]
        ),

        // Root launchd daemon: firewall (pf/dummynet), packet attribution, privileged actions
        .executableTarget(
            name: "LighthouseHelper",
            dependencies: ["LighthouseKit", "CPcap", "CHeat"],
            path: "Sources/LighthouseHelper",
            linkerSettings: [.linkedFramework("Security")]
        ),

        // Root launchd daemon io.lighthouse.dpi: DPI bypass (pf redirect -> local relay with TCP/TLS desync, DoH DNS).
        // Installed, disabled and removed on its own; works whether or not the app runs.
        .executableTarget(
            name: "LighthouseDPI",
            dependencies: ["LighthouseKit", "CPcap"],
            path: "Sources/LighthouseDPI",
            linkerSettings: [.linkedFramework("Security")]
        ),

        // Replay Buffer: settings, clip joining / export pipeline and the clip editor (shared by the app and the service)
        .target(
            name: "LighthouseReplayKit",
            dependencies: ["LighthouseKit"],
            path: "Sources/LighthouseReplayKit",
            linkerSettings: [.linkedFramework("AVFoundation"), .linkedFramework("AVKit"), .linkedFramework("Carbon"), .linkedFramework("CoreMedia"),
                            .linkedFramework("AudioToolbox")]
        ),

        // User launchd agent io.lighthouse.replay ("Lighthouse Replay.app", menu bar): keeps the last minutes of the
        // screen on disk and saves them on a hotkey. Installed, disabled and removed on its own; starts at login.
        .executableTarget(
            name: "LighthouseReplay",
            dependencies: ["LighthouseKit", "LighthouseReplayKit", "LighthouseFlow"],
            path: "Sources/LighthouseReplay",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"), .linkedFramework("AVFoundation"), .linkedFramework("CoreImage"),
                .linkedFramework("AudioToolbox"), .linkedFramework("Carbon"), .linkedFramework("UserNotifications"),
                .linkedFramework("CoreAudio"),
            ]
        ),

        // User launchd agent io.lighthouse.connect ("Lighthouse Connect.app"): shares mouse, keyboard, clipboard and files
        // with a computer beside this Mac that runs PharOS. Installed and removed on its own; starts at login.
        .executableTarget(
            name: "LighthouseConnect",
            dependencies: ["LighthouseKit", "LighthouseFlow"],
            path: "Sources/LighthouseConnect",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Carbon"), .linkedFramework("Network"), .linkedFramework("AVFoundation")]
        ),
        // The part of its sound that is written in C, and of the Sound Mixer (Loud.c); Drivers/ConnectAudio.c (the devices of the other computers) uses flow.h too.
        .target(name: "LighthouseFlow", path: "Sources/LighthouseFlow", linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]),

        // Analysis Lab ("Lighthouse Lab.app"): a throwaway macOS virtual machine with its own made-up home network and
        // internet (mediated or fake, HTTPS read in the middle), started by the app for one suspicious file at a time.
        .executableTarget(
            name: "LighthouseLab",
            dependencies: ["LighthouseKit"],
            path: "Sources/LighthouseLab",
            linkerSettings: [.linkedFramework("Virtualization"), .linkedFramework("Security"), .linkedFramework("Network")]
        ),

        // stdio <-> app socket bridge so Claude (MCP clients) can drive Lighthouse
        .executableTarget(
            name: "LighthouseMCP",
            dependencies: ["LighthouseKit"],
            path: "Sources/LighthouseMCP"
        ),
    ],
    swiftLanguageModes: [.v5]
)
