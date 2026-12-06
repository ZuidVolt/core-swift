# core-swift

An embedded-safe, Foundation-free systems standard library for Swift 6.4, backed by freestanding C++20 (`CoreCxx`).

## Overview

`core-swift` provides deterministic memory allocators, zero-copy span types, SIMD data structures, JSON parsing, and virtualizable OS/I/O primitives that compile under strict Embedded Swift restrictions (`EmbeddedRestrictions` and `PerformanceHints` treated as build errors).

### Products

- **`Core`**: The main standard library (`Sources/Core` + `Sources/CoreCxx`). Zero Foundation dependency in `Sources/`.
- **`CorePico`**: RP2040/RP2350 register and peripheral abstractions built on `Core` (`Sources/CorePico`).

### Key subsystems

- **Memory**: Bump `Arena` (virtual-memory or fixed buffer), `PoolAllocator`, ABA-safe `GenerationalPool` / `FixedGenerationalPool`, and C-convention procedural `Allocator`.
- **Data structures**: `ByteSpan`, `MutableByteSpan`, `StringSpan`, `ByteBuffer`, `InlineByteBuffer`, `ByteReader`, `ByteWriter`, `List`, `FixedList`, `InlineList`, `InlineString`, `StringBuilder`, SIMD SwissTable `HashMap` / `HashSet` / `InlineHashMap` / `InlineHashSet`, and lock-free `SPSCRingBuffer`.
- **Parsers and algorithms**: Zero-allocation SIMD `MicroJSONReader`, `PureJson`, edit distance, and streaming statistics.
- **OS and I/O**: `FS` (`File`, `BorrowedFile`, `Dir`), `IO` (`Backend`, `Pipe`, `BufferedReader`, kqueue/epoll `Reactor.Driver`, deterministic `VirtualIO` double), `Net` (`Socket`, `Tcp`, `Unix`, `URL`, `URLComponents`), `Process` (`Subprocess` sync/async/streaming), `Paths` (`PathSpan`, `PathBuffer`), `Time` (`Duration`, `Instant`, `Stopwatch`, `WallClock`), and `Terminal` (`ANSI`, `Width`, `Progress`).

## Requirements

- **Swift**: 6.4.3+ (`swift-tools-version: 6.4`, see `.swift-version`)
- **Platforms**: macOS 27+, iOS/tvOS/watchOS 27+, Linux (glibc; musl support is in progress), and freestanding/embedded targets (`CORE_FREESTANDING=1`)
- **Optional tooling**: `just`, `clang-format`, `clang-tidy`, `swift-format`, `swiftlint`

## Usage

Add `core-swift` to your `Package.swift` dependencies:

```swift
dependencies: [
    .package(url: "https://github.com/ZuidVolt/core-swift.git", branch: "main"),
]
```

Then add `Core` (or `CorePico`) to your target dependencies:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Core", package: "core-swift"),
    ]
)
```

## Building and testing

```bash
# Build debug / release
swift build
swift build -c release

# Run the full test suite (CoreTests + CorePicoTests)
swift test

# Verify freestanding build
CORE_FREESTANDING=1 swift build --target Core

# Run release benchmarks
swift run -c release CoreBenchmarks
```

If you have `just` installed, see `justfile` for shortcuts (`just test`, `just run`, `just clang-tidy`, `just clang-format-check`, `just proofs`, `just check-cxx-embedded`).

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for notable changes.

## License

This project is licensed under a modified read-only variant of the PolyForm Noncommercial License 1.0.0. See [LICENSE](LICENSE) for the exact terms before using, modifying, or distributing this software.
