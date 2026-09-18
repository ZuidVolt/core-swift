// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Proofs",
    platforms: [
        .macOS(.v27),
        .iOS(.v27),
        .tvOS(.v27),
        .watchOS(.v27),
    ],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/LuizZak/swift-z3.git", branch: "master"),
    ],
    targets: [
        .executableTarget(
            name: "Proofs",
            dependencies: [
                .product(name: "Core", package: "core-swift"),
                .product(name: "SwiftZ3", package: "swift-z3"),
            ],
            path: ".",
            swiftSettings: [
                .swiftLanguageMode(.v6), .defaultIsolation(nil),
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
        )
    ],
    cxxLanguageStandard: .cxx2b
)
