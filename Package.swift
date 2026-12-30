// swift-tools-version: 6.4
// swift-sync — Pure Embedded Swift, Apple-Silicon-Native Synchronization Superset
// Zero external dependencies. Designed for ARMv8.1 LSE / ARMv8.3 LDAPR / ARMv8.4 LSE2 / ARMv8.5 SB,
// 128-byte Apple Silicon cache-line isolation, depth-gated adaptive Darwin locks with XNU Priority
// Inheritance, lock-free multi-core SeqLock, writer-preferred RWLock, OnceCell, and futex wait/wake.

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

let hardenedCSettings: [CSetting] = [
    .unsafeFlags([
        "-fbounds-safety",
        "-Wlifetime-safety",
        "-Wfunction-effects",
        "-ftrivial-auto-var-init=zero",
        "-Wall",
        "-Wextra",
        "-Werror",
    ]),
]

let package = Package(
    name: "swift-sync",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "Sync", targets: ["Sync"]),
    ],
    targets: [
        // Minimal hardened C syscall & hardware-hint bridge (<120 LOC).
        .target(
            name: "CSync",
            path: "Sources/CSync",
            publicHeadersPath: "include",
            cSettings: hardenedCSettings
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
