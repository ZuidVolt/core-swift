# Swift 6.4 (`swiftbuild`) compile-time optimization playbook

Empirical notes from optimizing `core-swift` (Swift 6.4.3, Apple Silicon, 112 Swift files / 32.9k LOC + 9 C/C++ files) from `15.75s` cold debug down to `7.38s` (`~4.8s` actual compilation excluding local test-dependency resolution) without hurting runtime performance, public API, or directory layout.

This document is written for future engineers and coding agents. Read it before touching `Package.swift`, splitting targets, or tuning compiler flags.

---

## 1. How to measure before changing anything

Compile-time intuition in Swift is frequently wrong. Never trust a single run, and never optimize without profiling the exact phase that dominates wall time.

1. **Always use 3-run medians with fresh scratch paths.**
   - Cold builds: `swift build --scratch-path /tmp/b-probe-N --target Core` (delete `/tmp/b-probe-N` between runs).
   - Warm builds: build once into `/tmp/b-warm`, append a comment to a representative leaf file (`EditDistance.swift`) or heavy file (`VirtualIO.swift`), and time 3 consecutive rebuilds.
   - Keep the machine quiet. Running `clangd --check` or another build concurrently added `+5s` to `+8s` of noise in our probes and completely masked a real win.
2. **Timestamp the build stream first.**
   - Pipe `swift build --scratch-path /tmp/b-profile --target Core` through a Python line-timestamper to separate four distinct buckets:
     1. SwiftPM manifest evaluation + dependency resolution (before `Building for debugging...`).
     2. C/C++ target compilation (`CoreCxx`).
     3. Explicit SDK module precompilation (`SDKExplicitPrecompiledModules`).
     4. Swift frontend compilation, `.swiftmodule` emission, and linking.
3. **Audit `SDKExplicitPrecompiledModules` on a fresh scratch path.**
   - List `<scratch>/out/SDKExplicitPrecompiledModules` and sum its size. A single stray `public import Foundation` in 3 files bloated `Core` from **21 SDK modules (`8.5 MB`)** to **47 SDK modules (`34.9 MB`)** (`Foundation.pcm`, `Foundation.swiftmodule`, `CoreServices.pcm`, `IOKit.pcm`, `Security.pcm`, `CoreFoundation.pcm`, `Combine`, `CFNetwork`, `ObjectiveC`, `XPC`), adding **`~5.0s`** to every cold build.
4. **Profile per-function type-checking before rewriting Swift code.**
   - Run with `-Xswiftc -debug-time-function-bodies`.
   - Watch out for a classic misread: the top N spikes (one per CPU core, ~600 to 850 ms each) are often **one-time per-process Clang/Darwin/C++ module-load costs** attributed to whichever function happened to trigger the first import on that worker, not slow Swift expressions. Look past the first N spikes to see real type-check times (in `Core`, the slowest real function was `87ms`, and every other function was `<40ms`).
5. **Always verify runtime parity and downstream binaries.**
   - Run `swift run -c release CoreBenchmarks` after any `@inlinable` or ABI change.
   - Build a tiny standalone downstream package in `/tmp` (no `.interoperabilityMode(.Cxx)`, default traits) and inspect it with `otool -L`, `size`, `strip -x`, and `nm -U`.

---

## 2. What actually worked (real numbers)

All timings are 3-run medians on macOS arm64 (Swift 6.4.3, `swiftbuild`) for `--target Core` unless noted:

| Change | Measured impact | Why it worked |
| :--- | :--- | :--- |
| **Opt-in `FoundationInterop` package trait** (off by default in `Package.swift`, guarding 3 `public import Foundation` blocks) | Cold Debug: `12.30s -> 7.38s` (**-40%**) <br> Cold Release: `22.86s -> 20.23s` (**-11.5%**) <br> SDK PCMs: `47 (34.9 MB) -> 21 (8.5 MB)` (**-76%**) | Eliminated precompiling `Foundation`, `CoreServices`, `IOKit`, `Security`, `CoreFoundation`, `Combine`, and `CFNetwork` for every non-Foundation build. |
| **Pure C11 ABI header (`core_cxx_abi.h`) + drop `.interoperabilityMode(.Cxx)`** (keep `.cpp` files in C++20, move `.hpp` headers to `priv/`) | Warm leaf edit: `4.40s -> 3.51s` (**-20%**) <br> Swift 6.4 CAS caching: **Unblocked** (`6.95s` cold populate, `6.71s` fresh-scratch hit) | Eliminated per-worker C++20 Clang module-load tax, removed the `libcxxshim.modulemap` warning-as-error that broke `-cache-compile-job`, removed consumer C++ interop requirement, and unblocked static musl linking (`libswiftCxx.a` bug). |
| **Prune `@inlinable` on public non-generic OS syscall wrappers** (289 annotations across `Sources/Core/OS/`) | Cold Debug: `15.75s -> 12.98s` (**-17.6%**) <br> `Core.swiftmodule`: `3.6 MB -> 3.4 MB` | Stopped serializing and deserializing large syscall wrapper SIL bodies across module boundaries where syscall overhead already dominates. Zero runtime regression. |
| **Split giant outlier files** (`VirtualIO.swift` 3,418 LOC -> 4 files; `FSTests.swift` 1,480 LOC / 227 `#expect` macros -> 3 files) | Warm `VirtualIO.swift` edit: `10.65s -> 4.58s` (**-57%, 2.3x**) <br> Cold `--build-tests`: `52.12s -> 43.81s` (**-16%**) | Removed single-core stragglers in per-file parallel compilation and macro expansion without changing module boundaries or cold target overhead. |

---

## 3. What NOT to try (verified regressions, no-ops, and DX traps)

Do not repeat these experiments unless the underlying Swift toolchain changes substantially:

1. **Do NOT switch to `--build-system native` for speed.**
   - Measured `18.90s` cold debug vs `12.30s` on `swiftbuild` (**35% to 54% slower**), and `native` is deprecated in Swift 6.4.
2. **Do NOT split `Core` into unbalanced small leaf targets (e.g. `CoreBase` 95% + 3 small leaf modules).**
   - Made warm leaf edits faster (`1.49s`), **but regressed Cold Debug by +31% (`12.30s -> 16.17s`) and Cold Release by +12% (`22.86s -> 25.64s`)**.
   - Why: every target boundary adds a serial `EmitSwiftModule` + `MergeSwiftModule` + `ld -r` barrier and forces downstream targets to serialize on `.swiftmodule` emission. Unless targets are large and genuinely parallelizable, extra targets hurt downstream cold builds and complicate imports.
3. **Do NOT pass `-Xswiftc -num-threads N` expecting faster Release WMO builds.**
   - Measured `23.16s` vs `22.86s` baseline (pure noise). `swiftbuild` already parallelizes WMO LLVM codegen across cores.
4. **Do NOT pass `-Xswiftc -debug-info-format -Xswiftc none` expecting faster Debug builds.**
   - Measured `12.57s` vs `12.30s` cold, `4.63s` vs `4.40s` warm (no measurable gain).
5. **Do NOT chase Swift expression type-checking micro-optimizations in `Core` without profiling first.**
   - Almost every function in `Core` already type-checks in `<40ms` (with the slowest at `87ms`). Adding explicit type annotations to clean code hurts readability for zero wall-time gain.
6. **Do NOT import a C++ header from a Swift target without `.interoperabilityMode(.Cxx)`.**
   - SwiftPM compiles the C target's umbrella modulemap in C11/ObjC mode for pure-Swift consumers; any C++ spelling (`using`, `noexcept`, `constexpr`, member functions) fails `CoreCxx.pcm` compilation. Keep `Sources/CoreCxx/include/` 100% pure C11 (`core_cxx_abi.h`, `core_vm_abi.h`) and put all `.hpp` files in `Sources/CoreCxx/priv/`.
7. **Do NOT toggle `--traits` in-place on an existing `.build/` directory.**
   - In Swift 6.4.3 `swiftbuild`, running `swift test --traits FoundationInterop` on top of a `.build/` previously built without the trait caused a `SIGSEGV` in `swiftpm-testing-helper`. Always use a separate `--scratch-path` (e.g. `.build-foundation`) or `swift package clean` when switching traits.
8. **Do NOT assume `-Xlinker -dead_strip` or `-Xswiftc -lto=llvm-thin` will strip unused subsystems from hosted Swift binaries.**
   - On hosted macOS (non-Embedded), every `public` type in `Core` emits `no_dead_strip` runtime/reflection metadata (`__swift5_types`, `__swift5_proto`, `__swift5_fieldmd`), pinning unused subsystems (`VirtualIO`, `Reactor`, `Subprocess`, `Socket`) as live. `-O` and `-O + -dead_strip` produced byte-for-byte identical binaries (`1120 KB __TEXT`, `1830 KB` stripped).
   - `-Xswiftc -lto=llvm-thin` / `-lto=llvm-full` currently fails in `swiftbuild` at the `ld -r Core.o` relocatable object merge step.
   - What *does* work for hosted binary size today:
     - `-Xswiftc -Osize`: cuts `__TEXT` by **-20%** (`1120 KB -> 896 KB`, stripped `1830 KB -> 1608 KB`).
     - `-Xlinker -dead_strip_dylibs`: removes the unused `Foundation.framework` load command from `otool -L`.
     - **Embedded Swift**: eliminates reflection metadata so unused subsystems dead-strip cleanly down to a few KB.

---

## 4. Knowing when to stop (diminishing returns)

After removing `Foundation` by default and dropping C++ interop, a cold debug build of `Core` breaks down to:
- `~2.5s`: local SwiftPM resolution of test-only `swift-property-based` (downstream consumers do not pay this).
- `~0.4s`: compiling all 9 files in `CoreCxx`.
- `~1.0s`: precompiling the 21 minimal Darwin/Builtin SDK PCMs (`8.5 MB`).
- `~3.4s`: compiling all 112 Swift files (32.9k LOC), emitting `Core.swiftmodule`, and linking.

Actual compilation of the entire library is **`~4.8s` cold** and **`3.5s` warm**. At this point, further micro-optimizations to source files yield diminishing returns. Only revisit compile-time work if:
1. A new dependency or `public import` sneaks back into `SDKExplicitPrecompiledModules` (check count/MB periodically).
2. A single file grows past ~1,500 to 2,000 lines or accumulates 150+ `#expect` macros and becomes a parallel straggler.
3. SwiftPM/swiftbuild ships native LTO support or default local CAS caching that can be enabled cleanly.
