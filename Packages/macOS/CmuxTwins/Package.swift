// swift-tools-version: 6.0

import PackageDescription

// Fleet's admin for LevelUp work twins (the local gatekeeper daemon in
// warmup/work-twin). `CmuxTwins` is the data layer and the observable models:
// the twin registry, the gatekeeper's read-only loopback API, and the
// work-twin scripts that do every write. `CmuxTwinsUI` is the Chief panel's
// "Twins" pages. No third-party dependencies.
let package = Package(
    name: "CmuxTwins",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "CmuxTwins", targets: ["CmuxTwins"]),
        .library(name: "CmuxTwinsUI", targets: ["CmuxTwinsUI"]),
    ],
    targets: [
        // Exposes <membership.h> to Swift (ACL qualifier UUID → uid/gid).
        .target(name: "CTwinMembership"),
        .target(
            name: "CmuxTwins",
            dependencies: ["CTwinMembership"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .target(
            name: "CmuxTwinsUI",
            dependencies: ["CmuxTwins"],
            resources: [
                .process("Resources/Localizable.xcstrings"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "CmuxTwinsTests",
            dependencies: ["CmuxTwins"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
