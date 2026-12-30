// swift-tools-version: 6.4

import PackageDescription

let syncSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("Lifetimes"),
    .enableExperimentalFeature("RawLayout"),
    .enableExperimentalFeature("StaticExclusiveOnly"),
    .enableExperimentalFeature("BuiltinModule"),
    .enableExperimentalFeature("Extern"),
]

let consumerSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableExperimentalFeature("Lifetimes"),
]

let package = Package(
    name: "swift-sync",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "Sync", targets: ["Sync"]),
    ],
    targets: [
        // The few calls into the system. `Tools/audit.sh` compiles them with bounds safety and all warnings: flags like these can't be here,
        // as SwiftPM takes no package with `unsafeFlags` as a dependency with a version.
        .target(
            name: "CSync",
            path: "Sources/CSync",
            publicHeadersPath: "include"
        ),
        .target(
            name: "Sync",
            dependencies: ["CSync"],
            swiftSettings: syncSwiftSettings
        ),
        .executableTarget(
            name: "SyncBench",
            dependencies: ["Sync"],
            swiftSettings: consumerSwiftSettings
        ),
        .testTarget(
            name: "SyncTests",
            dependencies: ["Sync"],
            swiftSettings: consumerSwiftSettings
        ),
    ]
)
