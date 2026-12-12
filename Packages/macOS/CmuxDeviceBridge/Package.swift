// swift-tools-version: 6.0

import PackageDescription

// Fleet's device bridge: lets Xcode and devicectl reach a paired iPhone or iPad that
// is on another network, over Tailscale. The engine (Sources/CmuxDeviceBridge/Engine)
// is RoamRun's bridge (https://github.com/mh-mobile/RoamRun, MIT, see LICENSE-RoamRun)
// with its app, device control, OTA and far-Mac pairing left out; DeviceBridgeHub is
// the part Fleet talks to.
let package = Package(
    name: "CmuxDeviceBridge",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "CmuxDeviceBridge", targets: ["CmuxDeviceBridge"]),
    ],
    targets: [
        .target(
            name: "CmuxDeviceBridge",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "CmuxDeviceBridgeTests",
            dependencies: ["CmuxDeviceBridge"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
