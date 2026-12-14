# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- `Core` standard library foundation targeting Swift 6.4 (`~Copyable`, `~Escapable`, typed throws, freestanding C++20 backend over a pure C11 ABI, zero default Foundation dependency).
- Opt-in `FoundationInterop` Swift 6.4 package trait (off by default) for `Data`, `Date`, and `TimeInterval` bridges on `ByteBuffer`, `ByteSpan`, `UnixMoment`, and `Duration`.
- Modular Swift 6.4 package traits (`FS`, `Parsers`, `AsyncIO`, `Net`, `Process`, `Terminal`, `VirtualIO`, all enabled by default) and Essential OS `IO.Backend` hook gating (shrinking bare-metal `IO.Backend` from 52 fields to 9).
- `IO.Backend.with { ... }` mutating-closure builder for ergonomic, trait-independent backend configuration.
- `Entropy.Backend` (with `@TaskLocal` scoping, `arc4random_buf`/`getrandom`, `Entropy.withSeed`, and `Entropy.Generator`), `Squares` stateless O(1) counter-based PRNG, and 16-byte `BitwiseCopyable` `UUID` (v4/v7).
- Freestanding hashing suite in `CoreCxx` + `Core`: `Digest256` (with `constantTimeEquals`), `SHA256` (header-free ARMv8 SHA2 hardware kernel + scalar fallback), `BLAKE2s`, `AsconHash256` (NIST SP 800-232), `RapidHash` (with 32-bit embedded fallback), and `HMAC.sha256` (RFC 4231).
- `Arena`-backed `Base64` and `Hex` encode/decode variants and hosted `Hex.encode(_:) -> String` parity.
- Linked ELF `.text`/`.rodata`/`.data`/`.bss` flash/RAM telemetry, clean-`main` JSON history tracking (`Benchmarks/embedded-sizes.json`), and minimal `blinky` + `crypto_arena` QEMU firmware examples in `Scripts/EmbeddedCheck.swift`.
- Memory subsystem: `Arena`, `BufferArena`, `PoolAllocator`, `GenerationalPool`, `FixedGenerationalPool`, and C-convention procedural `Allocator`.
- Data structures: `ByteSpan`, `MutableByteSpan`, `StringSpan`, `ByteBuffer`, `InlineByteBuffer`, `ByteReader`, `ByteWriter`, `List`, `FixedList`, `InlineList`, `InlineString`, `StringBuilder`, SIMD SwissTable `HashMap`/`HashSet`/`InlineHashMap`/`InlineHashSet`, and lock-free `SPSCRingBuffer`.
- Parsers and algorithms: zero-allocation SIMD `MicroJSONReader`, `PureJson` value/reader/writer, edit distance, and streaming statistics.
- OS abstraction layer with deterministic `VirtualIO` test doubles: `FS` (`File`, `BorrowedFile`, `Dir`, `Metadata`, `Flags`), `IO` (`Backend`, `Pipe`, `BufferedReader`, `AsyncLineSequence`, kqueue/epoll `Reactor.Driver`), `Net` (`Socket`, `Tcp`, `Unix`, `URL`, `URLComponents`), `Process` (`Subprocess` sync/async/streaming parity), `Time` (`Duration`, `Instant`, `Stopwatch`, `WallClock`, `ClockBackend`), `Paths` (`PathSpan`, `PathBuffer`, `PathComponent`), and `Terminal` (`ANSI`, `Width`, `Progress`, `Query`).
- `CorePico` RP2040/RP2350 hardware abstraction target (`PicoGPIO`, `PicoIO`, `PicoClock`, `PicoPWM`, `PicoSIO`, `PicoInterrupts`, `PicoWatchdog`, `PicoVirtualPlatform`).
- Initial musl support: `canImport(Musl)` gates across `Sources/`, C++20 baseline for Static Linux SDK libc++ compatibility, and best-effort Alpine Linux musl guest verification in `Scripts/EmbeddedCheck.swift`.
- Compiler gates: `treatAllWarnings(as: .error)`, `EmbeddedRestrictions` as errors, and `PerformanceHints` as errors with documented scoped `@diagnose` exceptions.
- Formal verification (`Proofs/` Z3 suites), MC/DC coverage tests, property-based tests, and `CoreBenchmarks`.
- GitHub Actions CI workflow (`.github/workflows/ci.yml`) covering Ubuntu and macOS-27 builds/tests, `CORE_FREESTANDING=1` verification, and `clang-format`/`clang-tidy` checks.

### Changed
- Bumped `.swift-version` to `6.4.3`.
- Updated `justfile` for Swift 6.4's default `swiftbuild` output layout (`.build/debug` and `.build/release`) and C++20 `clang-tidy` flags.
- Decoupled unused transitive `#include` directives from `Sources/CoreCxx/include/core_arena.hpp`.
- Exposed `CoreCxx` through a pure C11 freestanding ABI header (`Sources/CoreCxx/include/core_cxx_abi.h`), moving internal C++20 headers to `Sources/CoreCxx/priv/` and dropping `.interoperabilityMode(.Cxx)` from `Core` and downstream consumers. This also unblocks Swift 6.4 local CAS compilation caching (`-cache-compile-job -cas-path`).
- Split `Sources/Core/OS/IO/VirtualIO.swift` and `Tests/Core/OS/FS/FSTests.swift` into smaller focused files for faster incremental and parallel compilation.
- Fixed arm64/arm Linux `O_DIRECTORY` flag value (`16_384` vs `65_536` on x86_64) in `Sources/Core/OS/FS/Flags.swift`.
- Pruned 289 `@inlinable` annotations from public non-generic OS syscall wrappers to reduce `.swiftmodule` size without changing the public API.

### Removed
- Removed unused `swift-subprocess` (and transitive `swift-system`) package dependency from `Package.swift`.
