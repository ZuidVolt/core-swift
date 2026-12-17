// swift-tools-version: 6.4

import Foundation
import PackageDescription

let coreFreestanding = ProcessInfo.processInfo.environment["CORE_FREESTANDING"] == "1"
let coreHostThreads = ProcessInfo.processInfo.environment["CORE_ENABLE_HOST_THREADS"] == "1"
let coreVMProvider = ProcessInfo.processInfo.environment["CORE_VM_PROVIDER"] ?? "auto"

var capabilitySwiftSettings: [SwiftSetting] = []
if coreFreestanding {
    capabilitySwiftSettings.append(.define("CORE_FREESTANDING"))
}
if coreHostThreads {
    capabilitySwiftSettings.append(.define("CORE_ENABLE_HOST_THREADS"))
}

var capabilityCxxSettings: [CXXSetting] = []
if coreFreestanding {
    capabilityCxxSettings.append(.define("CORE_FREESTANDING", to: "1"))
}
if coreVMProvider == "external" {
    capabilityCxxSettings.append(.define("CORE_VM_PROVIDER_EXTERNAL", to: "1"))
} else if coreVMProvider == "stub" {
    capabilityCxxSettings.append(.define("CORE_VM_PROVIDER_STUB", to: "1"))
}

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
    .treatAllWarnings(as: .error),
]

// Strict embedded restrictions for the core library only
let coreSettings: [SwiftSetting] =
    baseSwiftSettings + capabilitySwiftSettings + [
        .treatWarning("EmbeddedRestrictions", as: .error),
        // PerformanceHints as errors: runtime-costly constructs (untyped
        // throws, existential boxes, implicit array copies) fail the build.
        // Deliberate exceptions carry scoped @diagnose(..., as: ignored)
        // with a documented reason at the annotated site.
        .treatWarning("PerformanceHints", as: .error),
    ]

// Host settings for test targets: No embedded restrictions
let testSettings: [SwiftSetting] = baseSwiftSettings + capabilitySwiftSettings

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
        ),
        .library(
            name: "CorePico",
            targets: ["CorePico"]
        ),
        .library(
            name: "CoreESP",
            targets: ["CoreESP"]
        ),
    ],
    traits: [
        .default(enabledTraits: ["FS", "Parsers", "AsyncIO", "Net", "Process", "Terminal", "VirtualIO"]),
        .trait(
            name: "FS",
            description:
                "Enables FS (File, BorrowedFile, Dir, Lock, Metadata, Flags), Pipe, and POSIX filesystem backend hooks."
        ),
        .trait(
            name: "Parsers",
            description: "Enables MicroJSONReader, PureJson, and JSONArray parsers."
        ),
        .trait(
            name: "AsyncIO",
            description: "Enables Reactor, AsyncLineSequence, BlockingExecutor, File/Pipe async I/O, and NativeThread."
        ),
        .trait(
            name: "Net",
            description: "Enables Net.Socket, Tcp, Unix, URL, and URLComponents.",
            enabledTraits: ["AsyncIO"]
        ),
        .trait(
            name: "Process",
            description: "Enables Subprocess spawning, capture, Signal, and ThisProcess.",
            enabledTraits: ["FS", "AsyncIO"]
        ),
        .trait(
            name: "Terminal",
            description: "Enables ANSI, Width, Progress, and Query terminal utilities."
        ),
        .trait(
            name: "VirtualIO",
            description: "Enables deterministic VirtualIO and MockBackend test doubles.",
            enabledTraits: ["FS", "AsyncIO", "Net", "Process"]
        ),
        .trait(
            name: "FoundationInterop",
            description:
                "Enables Foundation Data, Date, and TimeInterval convenience bridges on ByteBuffer, ByteSpan, UnixMoment, and Duration."
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/x-sheep/swift-property-based.git", from: "2.0.0")
    ],
    targets: [
        .target(
            name: "CoreCxx",
            cxxSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("priv"),
            ] + capabilityCxxSettings
        ),
        .target(
            name: "Core",
            dependencies: ["CoreCxx"],
            swiftSettings: coreSettings
        ),
        .target(
            name: "CorePico",
            dependencies: ["Core"],
            swiftSettings: coreSettings
        ),
        .target(
            name: "CoreESP",
            dependencies: ["Core"],
            swiftSettings: coreSettings
        ),
        .testTarget(
            name: "CoreTests",
            dependencies: [
                "Core",
                .product(name: "PropertyBased", package: "swift-property-based"),
            ],
            path: "Tests/Core",
            swiftSettings: testSettings
        ),
        .testTarget(
            name: "CorePicoTests",
            dependencies: [
                "CorePico",
                "Core",
                .product(name: "PropertyBased", package: "swift-property-based"),
            ],
            path: "Tests/CorePico",
            swiftSettings: testSettings
        ),
        .testTarget(
            name: "CoreESPTests",
            dependencies: [
                "CoreESP",
                "Core",
                .product(name: "PropertyBased", package: "swift-property-based"),
            ],
            path: "Tests/CoreESP",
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
