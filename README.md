# Core

A standard library for Swift 6.4 that scales from microcontrollers to servers without making you rewrite your algorithms.

`Core` has zero Foundation dependency by default, so it runs standalone on bare-metal and embedded targets and compiles without pulling in `Foundation`. On macOS and Linux, it works alongside Foundation without fighting it, and you can opt into `Data`, `Date`, and `TimeInterval` convenience bridges via the `FoundationInterop` package trait. You can drop it into an existing app, write quick CLI scripts with it, or compile the same data structures and parsers for an RP2040.

## The performance dial

Most libraries force a choice up front: either write ergonomic high-level code and accept the allocations, or drop to raw pointers and give up readability. `core-swift` takes a different stance. It has strong opinions about performance, and it keeps the dial in your hands.

**Opt in when the hot path matters.** Use bump `Arena` and `PoolAllocator` regions, ABA-safe `GenerationalPool`, move-only `~Copyable` file and socket handles, non-escapable `~Escapable` spans (`ByteSpan`, `StringSpan`, `PathSpan`), SIMD SwissTable `HashMap` and `HashSet`, or zero-allocation `MicroJSONReader`. Every `Core` target compiles with `EmbeddedRestrictions` and `PerformanceHints` set as build errors, so accidental heap copies, existential boxes, and untyped throws fail at compile time instead of showing up in a profiler later.

**Opt out when you just want to get something done.** Reach for owned `String` conveniences (`replacingOccurrences`, `splitLines`, `trimmedWhitespace`), `PureJson`, `FS.open` and `readAll`, or `Subprocess.run` and `Subprocess.runSync`. Write Swift like a scripting language at the edges of your program, and tighten only the loops that actually need it.

The point is one vocabulary across the whole stack. A parser written over `ByteSpan` or `StringSpan`, or a subprocess pipeline written against `IO.Backend`, runs the same logic on a multi-core Linux host, a macOS desktop app, a deterministic `VirtualIO` test double, or a constrained embedded target.

## Products

- **`Core`**: The standard library (`Sources/Core`) backed by freestanding C++20 (`Sources/CoreCxx`) exposed through a pure C11 ABI header (`core_cxx_abi.h`). Consumers do not need C++ interop enabled, and `Core` has no default Foundation dependency.
- **`CorePico`**: RP2040 and RP2350 register and peripheral abstractions (`Sources/CorePico`) built on `Core`.

## What is inside

**Memory.** Virtual-memory and fixed-buffer bump `Arena`, `BufferArena`, intrusive free-list `PoolAllocator`, ABA-safe `GenerationalPool` and `FixedGenerationalPool`, and C-convention procedural `Allocator` hooks.

**Data structures.** `ByteSpan`, `MutableByteSpan`, `StringSpan`, `ByteBuffer`, `InlineByteBuffer`, `ByteReader`, `ByteWriter`, `List`, `FixedList`, `InlineList`, `InlineString`, `StringBuilder`, SIMD SwissTable `HashMap`, `HashSet`, `InlineHashMap`, `InlineHashSet`, and lock-free `SPSCRingBuffer`.

**Parsers, codecs, and algorithms.** Zero-allocation SIMD `MicroJSONReader`, `PureJson` value/reader/writer, `Arena`-backed `Base64` and `Hex`, freestanding cryptographic & non-cryptographic hashing (`SHA256` with ARMv8 SHA2 hardware acceleration, `BLAKE2s`, `AsconHash256`, `RapidHash`, `HMAC.sha256`, `Digest256`), `Squares` counter-based PRNG, `UUID` (v4/v7), edit distance, and streaming statistics.

**OS, I/O, entropy, and testing doubles.** `FS` (`File`, `BorrowedFile`, `Dir`, `Metadata`, `Flags`), `IO` (`Backend` with `with { ... }` builder, `Pipe`, `BufferedReader`, `AsyncLineSequence`, kqueue/epoll `Reactor.Driver`), `Entropy` (`Backend`, `DeterministicSource`, `Generator`), `Net` (`Socket`, `Tcp`, `Unix`, `URL`, `URLComponents`), `Process` (`Subprocess` sync, async, and streaming execution), `Paths` (`PathSpan`, `PathBuffer`, `PathComponent`), `Time` (`Duration`, `Instant`, `Stopwatch`, `WallClock`, `ClockBackend`), and `Terminal` (`ANSI`, `Width`, `Progress`, `Query`). Host I/O and entropy route through `IO.Backend` and `Entropy.Backend`, so `VirtualIO` and `Entropy.withSeed` let you test filesystem, socket, subprocess, and randomness edge cases deterministically without touching the real OS.

**Verification.** `Tests/Core` and `Tests/CorePico` include property-based tests, MC/DC coverage gates, and `VirtualIO` fault injection. `Proofs/` holds Z3 SMT proofs for core invariants, and `Benchmarks/` tracks release numbers for allocators, JSON parsing, hash tables, file I/O, and string operations.

## Requirements

- **Swift**: 6.4.3+ (`swift-tools-version: 6.4`, see `.swift-version`)
- **Platforms**: macOS 27+, iOS/tvOS/watchOS 27+, Linux glibc, Static Linux musl (`x86_64` and ARMv8.1+ `aarch64`; see note below), and freestanding builds (`CORE_FREESTANDING=1`)
- **Optional local tools**: `just`, `clang-format`, `clang-tidy`, `swift-format`, `swiftlint`

### Static Linux (musl)

`Core` compiles and links cleanly with the Swift 6.4.3 Static Linux SDK (`swift-6.4.3-RELEASE_static-linux-0.1.0`):

- **`x86_64-swift-linux-musl`**: supported (downstream static executables build and run).
- **`aarch64-swift-linux-musl` (ARMv8.1+ with LSE)**: supported (verified under `qemu-aarch64 -cpu max`).
- **`aarch64-swift-linux-musl` (ARMv8.0 without LSE, e.g. Raspberry Pi Zero 2W / Cortex-A53)**: blocked upstream. The Swift 6.4.3 Static Linux SDK compiles its bundled `mimalloc.o` member inside `libc.a` with unconditional ARMv8.1 LSE atomics (`ldaddal` in `_mi_options_init`), so every Swift static-musl `aarch64` binary terminates with `SIGILL` (exit 132) before `main` on Cortex-A53.
- **`swift test`**: the Static Linux SDK does not ship `swift-testing` (`Testing.swiftmodule`), so `swift test` runs on macOS and Linux glibc while musl is verified via downstream executables.

## Adding to your package

```swift
dependencies: [
    .package(url: "https://github.com/ZuidVolt/core-swift.git", branch: "main"),
]
```

### Package Traits

`Core` uses Swift 6.4 Package Traits so embedded and minimal targets can compile out unused subsystems:

- **Enabled by default:** `FS`, `Parsers`, `AsyncIO`, `Net` (implies `AsyncIO`), `Process` (implies `FS`, `AsyncIO`), `Terminal`, `VirtualIO` (implies `FS`, `AsyncIO`, `Net`, `Process`).
- **Opt-in:** `FoundationInterop` (adds `Foundation.Data`, `Date`, and `TimeInterval` bridges on `ByteBuffer`, `ByteSpan`, `UnixMoment`, and `Duration`).
- **Bare-metal / Essential OS:** Disable default traits (`--disable-default-traits` or `traits: []`) to compile only core data structures, allocators, codecs, hashing, `Entropy.Backend`, `UUID`, `Time`, and the 9-hook Essential OS `IO.Backend`.

```swift
dependencies: [
    .package(
        url: "https://github.com/ZuidVolt/core-swift.git",
        branch: "main",
        traits: ["FoundationInterop"] // or traits: [] for bare-metal Essential OS
    ),
]
```

Then depend on `Core` (or `CorePico`) in your target:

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
# Build debug or release
swift build
swift build -c release

# Run the test suite (CoreTests + CorePicoTests)
swift test
swift test --traits FoundationInterop --scratch-path .build-foundation

# Check freestanding compilation
CORE_FREESTANDING=1 swift build --target Core

# Run release benchmarks
swift run -c release CoreBenchmarks
```

If you use `just`, see `justfile` for shortcuts (`just test`, `just run`, `just clang-tidy`, `just clang-format-check`, `just proofs`, `just check-cxx-embedded`).

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## License

This repository uses a modified read-only variant of the PolyForm Noncommercial License 1.0.0. Read [LICENSE](LICENSE) before using, modifying, or distributing this code.
