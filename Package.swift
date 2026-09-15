// swift-tools-version: 6.4

import PackageDescription

let baseSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(nil),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("ImmutableWeakCaptures"),
    .enableUpcomingFeature("NoncopyableGenerics"),
    .enableUpcomingFeature("NonescapableTypes"),
    .enableExperimentalFeature("Lifetimes"),
    .enableExperimentalFeature("BorrowingSequence"),
    .interoperabilityMode(.Cxx),
    .treatAllWarnings(as: .error),
]

// Strict embedded restrictions for the core library only
let coreSettings: [SwiftSetting] =
    baseSwiftSettings + [
        .treatWarning("EmbeddedRestrictions", as: .error)
    ]

// Host settings for test targets: No embedded restrictions
let testSettings: [SwiftSetting] = baseSwiftSettings

let package = Package(
    name: "Core",
    platforms: [
        .macOS(.v27),
        .iOS(.v27),
        .tvOS(.v27),
        .watchOS(.v27),
    ],
    products: [
        .library(
            name: "Core",
            targets: ["Core"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/x-sheep/swift-property-based.git", from: "2.0.0"),
        .package(url: "https://github.com/LuizZak/swift-z3.git", branch: "master"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "CoreCxx",
            cxxSettings: [
                .headerSearchPath("include")
            ]
        ),
        .target(
            name: "Core",
            dependencies: ["CoreCxx"],
            swiftSettings: coreSettings
        ),
        .testTarget(
            name: "CoreTests",
            dependencies: [
                "Core",
                .product(name: "PropertyBased", package: "swift-property-based"),
            ],
            path: "Tests",
            swiftSettings: testSettings
        ),
        .testTarget(
            name: "Proofs",
            dependencies: [
                "Core",
                "CoreCxx",
                .product(name: "SwiftZ3", package: "swift-z3"),
            ],
            path: "Proofs",
            swiftSettings: testSettings
        ),
        .executableTarget(
            name: "CoreBenchmarks",
            dependencies: ["Core"],
            path: "Benchmarks",
            swiftSettings: testSettings
        ),
    ],
    cxxLanguageStandard: .cxx2b
)
