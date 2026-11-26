// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PilothouseKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "PilothouseKit", targets: ["PilothouseKit"]),
        .library(name: "PilothouseUI", targets: ["PilothouseUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        // Networking, providers, MediaGraph, store. No UI; builds on Linux for CI.
        .target(
            name: "PilothouseKit",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Design system: tokens, components, motion. macOS only.
        .target(
            name: "PilothouseUI",
            dependencies: ["PilothouseKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "PilothouseKitTests",
            dependencies: ["PilothouseKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
