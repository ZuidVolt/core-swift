# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- `Core` standard library foundation targeting Swift 6.4 (`~Copyable`, `~Escapable`, typed throws, C++20 interop, zero Foundation dependency in `Sources/`).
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
- Pruned 289 `@inlinable` annotations from public non-generic OS syscall wrappers to reduce `.swiftmodule` size without changing the public API.

### Removed
- Removed unused `swift-subprocess` (and transitive `swift-system`) package dependency from `Package.swift`.
