// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Watchtower",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Watchtower", targets: ["Watchtower"]),
        .executable(name: "WatchtowerHelper", targets: ["WatchtowerHelper"]),
        .executable(name: "watchtower-mcp", targets: ["WatchtowerMCP"]),
        .executable(name: "WatchtowerDPI", targets: ["WatchtowerDPI"]),
        .executable(name: "WatchtowerReplay", targets: ["WatchtowerReplay"]),
        .executable(name: "WatchtowerLab", targets: ["WatchtowerLab"]),
    ],
    targets: [
        // libpcap + Apple pktap extensions (used by the privileged helper for DNS/SNI attribution)
        .systemLibrary(name: "CPcap", path: "Sources/CPcap"),

        // Shared code: JSON values, IPC framing, nettop parsing, protocol definitions
        .target(name: "WatchtowerKit", path: "Sources/WatchtowerKit"),

        // The SwiftUI application
        .executableTarget(
            name: "Watchtower",
            dependencies: ["WatchtowerKit", "WatchtowerReplayKit"],
            path: "Sources/Watchtower",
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
            name: "WatchtowerHelper",
            dependencies: ["WatchtowerKit", "CPcap"],
            path: "Sources/WatchtowerHelper",
            linkerSettings: [.linkedFramework("Security")]
        ),

        // Root launchd daemon io.watchtower.dpi: DPI bypass (pf redirect -> local relay with TCP/TLS desync, DoH DNS).
        // Installed, disabled and removed on its own; works whether or not the app runs.
        .executableTarget(
            name: "WatchtowerDPI",
            dependencies: ["WatchtowerKit", "CPcap"],
            path: "Sources/WatchtowerDPI",
            linkerSettings: [.linkedFramework("Security")]
        ),

        // Replay Buffer: settings, clip joining / export pipeline and the clip editor (shared by the app and the service)
        .target(
            name: "WatchtowerReplayKit",
            dependencies: ["WatchtowerKit"],
            path: "Sources/WatchtowerReplayKit",
            linkerSettings: [.linkedFramework("AVFoundation"), .linkedFramework("AVKit"), .linkedFramework("Carbon"), .linkedFramework("CoreMedia"),
                            .linkedFramework("AudioToolbox")]
        ),

        // User launchd agent io.watchtower.replay ("Watchtower Replay.app", menu bar): keeps the last minutes of the
        // screen on disk and saves them on a hotkey. Installed, disabled and removed on its own; starts at login.
        .executableTarget(
            name: "WatchtowerReplay",
            dependencies: ["WatchtowerKit", "WatchtowerReplayKit"],
            path: "Sources/WatchtowerReplay",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"), .linkedFramework("AVFoundation"), .linkedFramework("CoreImage"),
                .linkedFramework("AudioToolbox"), .linkedFramework("Carbon"), .linkedFramework("UserNotifications"),
                .linkedFramework("CoreAudio"),
            ]
        ),

        // Analysis Lab ("Watchtower Lab.app"): a throwaway macOS virtual machine with its own made-up home network and
        // internet (mediated or fake, HTTPS read in the middle), started by the app for one suspicious file at a time.
        .executableTarget(
            name: "WatchtowerLab",
            dependencies: ["WatchtowerKit"],
            path: "Sources/WatchtowerLab",
            linkerSettings: [.linkedFramework("Virtualization"), .linkedFramework("Security"), .linkedFramework("Network")]
        ),

        // stdio <-> app socket bridge so Claude (MCP clients) can drive Watchtower
        .executableTarget(
            name: "WatchtowerMCP",
            dependencies: ["WatchtowerKit"],
            path: "Sources/WatchtowerMCP"
        ),
    ],
    swiftLanguageModes: [.v5]
)
