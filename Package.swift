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
    ],
    targets: [
        // libpcap + Apple pktap extensions (used by the privileged helper for DNS/SNI attribution)
        .systemLibrary(name: "CPcap", path: "Sources/CPcap"),

        // Shared code: JSON values, IPC framing, nettop parsing, protocol definitions
        .target(name: "WatchtowerKit", path: "Sources/WatchtowerKit"),

        // The SwiftUI application
        .executableTarget(
            name: "Watchtower",
            dependencies: ["WatchtowerKit"],
            path: "Sources/Watchtower",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO"),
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

        // stdio <-> app socket bridge so Claude (MCP clients) can drive Watchtower
        .executableTarget(
            name: "WatchtowerMCP",
            dependencies: ["WatchtowerKit"],
            path: "Sources/WatchtowerMCP"
        ),
    ],
    swiftLanguageModes: [.v5]
)
