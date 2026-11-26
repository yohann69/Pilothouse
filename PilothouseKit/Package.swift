// swift-tools-version: 6.2
import PackageDescription

var products: [Product] = [
    .library(name: "PilothouseKit", targets: ["PilothouseKit"]),
    .library(name: "PilothouseFixtures", targets: ["PilothouseFixtures"]),
    .executable(name: "pilothouse-fixtures", targets: ["pilothouse-fixtures"])
]

var targets: [Target] = [
    // Networking, providers, MediaGraph, store. No UI; builds on Linux for CI.
    .target(
        name: "PilothouseKit",
        dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
        swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    // Fixture recorder, anonymizer, synthetic catalog and replay server (docs: Fixtures/README.md).
    // The HTTP server uses Network.framework and is compiled on Apple platforms only; the rest
    // (recorder, anonymizer, generators) builds wherever PilothouseKit does.
    .target(
        name: "PilothouseFixtures",
        dependencies: ["PilothouseKit"],
        swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
        name: "pilothouse-fixtures",
        dependencies: ["PilothouseFixtures", "PilothouseKit"],
        swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .testTarget(
        name: "PilothouseKitTests",
        dependencies: ["PilothouseKit", "PilothouseFixtures"],
        resources: [.copy("Resources")],
        swiftSettings: [.swiftLanguageMode(.v6)]
    )
]

#if canImport(Darwin)
// Design system: tokens, components, motion. macOS only (SwiftUI), so it is left out of
// Linux builds, where `swift build` / `swift test` would otherwise try to compile it.
products.append(.library(name: "PilothouseUI", targets: ["PilothouseUI"]))
targets.append(
    .target(
        name: "PilothouseUI",
        dependencies: ["PilothouseKit"],
        swiftSettings: [.swiftLanguageMode(.v6)]
    )
)
#endif

let package = Package(
    name: "PilothouseKit",
    platforms: [.macOS(.v26)],
    products: products,
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: targets
)
