// swift-tools-version: 6.0

import PackageDescription

// Fleet's remote desktop host: captures a Mac display with ScreenCaptureKit,
// encodes it with VideoToolbox, sends it to a paired phone over an encrypted
// UDP channel (or RPC events as a fallback), and injects the phone's input.
// Can also add a virtual display sized for the phone while it is viewed.
let package = Package(
    name: "CmuxRemoteDesktop",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "CmuxRemoteDesktop", targets: ["CmuxRemoteDesktop"]),
    ],
    dependencies: [
        .package(path: "../../Shared/CMUXMobileCore"),
    ],
    targets: [
        // Declarations of CoreGraphics' private CGVirtualDisplay classes.
        .target(
            name: "CmuxRemoteDesktopPrivate",
            path: "Sources/CmuxRemoteDesktopPrivate"
        ),
        .target(
            name: "CmuxRemoteDesktop",
            dependencies: ["CMUXMobileCore", "CmuxRemoteDesktopPrivate"],
            resources: [
                .process("Resources/Localizable.xcstrings"),
            ],
            swiftSettings: [
                // Capture, encoder and network callbacks arrive on their own
                // queues; the stream serializes them on one dispatch queue.
                .swiftLanguageMode(.v5),
            ]
        ),
        .testTarget(
            name: "CmuxRemoteDesktopTests",
            dependencies: ["CmuxRemoteDesktop", "CMUXMobileCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)
