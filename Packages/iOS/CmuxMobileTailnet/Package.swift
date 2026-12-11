// swift-tools-version: 6.0

import PackageDescription

// An in-app Tailscale node (libtailscale, userspace networking): the phone
// joins the tailnet without the system VPN. `Frameworks/TailscaleC.xcframework`
// is built by `scripts/build-libtailscale-ios.sh` and is not checked in.
let package = Package(
    name: "CmuxMobileTailnet",
    platforms: [
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "CmuxMobileTailnet",
            targets: ["CmuxMobileTailnet"]
        ),
    ],
    dependencies: [
        .package(path: "../../Shared/CMUXMobileCore"),
        .package(path: "../CmuxMobileTransport"),
    ],
    targets: [
        .binaryTarget(
            name: "TailscaleC",
            path: "Frameworks/TailscaleC.xcframework"
        ),
        .target(
            name: "CmuxMobileTailnet",
            dependencies: ["TailscaleC", "CMUXMobileCore", "CmuxMobileTransport"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ],
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedLibrary("resolv"),
            ]
        ),
        .testTarget(
            name: "CmuxMobileTailnetTests",
            dependencies: ["CmuxMobileTailnet"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
            ]
        ),
    ]
)
