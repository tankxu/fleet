// swift-tools-version: 6.0

import PackageDescription

// Fleet's Chief engine: drives the user's own `claude -p` (stream-json both
// ways) as a long-lived process, answers its tool permission requests with a
// conservative shell policy, and keeps the Chief's memory on disk. Ported from
// upstream cmux's classic-shell Chief (origin/main, Packages/macOS/CmuxChief)
// without its Home UI and cloud flows.
let package = Package(
    name: "CmuxChief",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "CmuxChief", targets: ["CmuxChief"]),
    ],
    targets: [
        .target(
            name: "CmuxChief",
            resources: [
                .process("Resources/Localizable.xcstrings"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "CmuxChiefTests",
            dependencies: ["CmuxChief"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)
