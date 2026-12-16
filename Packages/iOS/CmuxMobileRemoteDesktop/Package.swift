// swift-tools-version: 6.0

import PackageDescription

// The phone's side of Fleet remote desktop: the encrypted UDP video channel,
// hardware H.264 decoding and display, touch/keyboard input, and the
// full-screen viewer.
let package = Package(
    name: "CmuxMobileRemoteDesktop",
    platforms: [
        .iOS(.v18),
        .macOS(.v14),
    ],
    products: [
        .library(name: "CmuxMobileRemoteDesktop", targets: ["CmuxMobileRemoteDesktop"]),
    ],
    dependencies: [
        .package(path: "../../Shared/CMUXMobileCore"),
        .package(path: "../CmuxMobileSupport"),
        .package(path: "../CmuxMobileTransport"),
    ],
    targets: [
        .target(
            name: "CmuxMobileRemoteDesktop",
            dependencies: ["CMUXMobileCore", "CmuxMobileSupport", "CmuxMobileTransport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
        .testTarget(
            name: "CmuxMobileRemoteDesktopTests",
            dependencies: ["CmuxMobileRemoteDesktop", "CMUXMobileCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
    ]
)
