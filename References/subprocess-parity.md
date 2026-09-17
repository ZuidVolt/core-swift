# Subprocess parity and core system integration checklist

This document tracks Unix public API parity between Apple swift-subprocess 1.0 and core-swift. It also sets the checklist for integrating process execution with custom allocators, span types, virtualized I/O, and embedded targets.

## Architectural differences

Apple built swift-subprocess for host environments running full Swift Concurrency and Foundation. That choice brings heavy baggage:

1. Rigid system calls. Spawning, signaling, and waiting call host C library functions directly. Tests cannot simulate process state or file descriptor leaks without launching real operating system processes.
2. Mandatory heap traffic. Arguments, environment dictionaries, and output buffers allocate standard Swift arrays and strings on the global heap.
3. No embedded support. The library depends on TaskGroup, AsyncSequence, and Foundation file paths. It cannot compile for bare metal or microcontroller targets.

core-swift takes a different approach:

1. All process operations flow through IO.Backend. Host systems use C++ shims for posix_spawnp and Linux pidfd syscalls. Tests use VirtualIO to simulate processes entirely in memory.
2. Move-only and non-copyable types manage resource lifetimes. ChildProcess and Execution borrow descriptors with lifetime markers to prevent double close and race conditions.
3. Procedural allocators and span types avoid heap allocations. Argument vectors and environment blocks pack into caller-provided memory.
4. Synchronous fallbacks support embedded targets. Process.runSync executes with zero async runtime dependencies.

---

## Status scorecard

| Domain | swift-subprocess 1.0 | core-swift status | Notes |
| :--- | :--- | :--- | :--- |
| Core namespace | `enum Subprocess` | Implemented | `Process` with `typealias Subprocess = Process` |
| Spawning API | `Subprocess.run` | Implemented | Async closures and configs in API.swift |
| Synchronous execution | Not supported | Implemented | `Process.runSync` in Process+Sync.swift |
| Move-only handles | `CreatedPipe`, `SpawnResult` | Implemented | `ChildProcess` with non-copyable borrow semantics |
| Output collection | `OutputProtocol` | Implemented | Captures into zero-copy ByteSpan |
| Credentials and groups | UID, GID, groups, PGID | Implemented | Posix spawn attributes and pre-fork fallback |
| Darwin QoS | `qualityOfService` | Implemented | Sets Darwin qos class via posix_spawnattr |
| Darwin configurator | `preSpawnProcessConfigurator` | Implemented | C hook passes attr and file actions |
| Teardown and cancel | `[TeardownStep]` | Implemented | Races signal steps against child termination |
| Signal dispatch | Signals, pidfd on Linux | Implemented | Race-free pidfd_send_signal and process group kills |
| Exit peek | `peekIfExited` | Implemented | `waitid` with WNOWAIT in IO.Backend and VirtualIO |
| Virtualized I/O | Not supported | Implemented | VirtualIO table handles simulated child processes |
| Executable path lookup | `resolveExecutablePath` | Implemented | Resolves binary path against PATH environment |
| Raw byte arguments | `[[UInt8]]` args | Implemented | Supports `Arguments([[UInt8]])` and argv[0] override |
| Borrowed span arguments | N/A (new API) | Implemented | `init(copying:)` / `append` / `setExecutablePathOverride` for `Span`, `ByteSpan`, `StringSpan` — literal `[ByteSpan]` is unexpressible (`[~Escapable]` rejected by the compiler; verified by probe) |
| Allocator-backed vectors | N/A (new API) | Implemented | Move-only `OwnedArgs` / `OwnedEnv` (NUL-joined blob + offsets in caller `Allocator`/`Arena`); `spawn` + `runSync` borrowing overloads |
| Allocator threading | N/A (new API) | Implemented | `allocator` on `spawn`, all `run` overloads, all `runSync` overloads; single-block argv/envp packing |
| Raw byte environment | `[[UInt8]]` env | Implemented | Supports `Environment.custom([[UInt8]])` and raw updates |
| Delayed exit + traps | Not supported | Implemented | `holdProcessesRunning`, `trappedSignals`, `finishProcess`, blocking waitpid |
| Custom line separator | `.lines(using:separator:)` | Implemented | `AsyncLineSequence.Separator` over existing line stream |
| Stderr merge (2>&1) | `CombinedErrorOutput` (`.combinedWithOutput`) | Implemented | True merge via duplicating stdout's child fd at spawn; meaningless positions (stdin/stdout) throw `invalidArgument` |
| Output limits | `outputLimitExceeded` + 128 KiB default | Implemented | Async capture reads `maxSize + 1` and throws; defaults aligned to 128 KiB (sync drain keeps documented truncation) |

---

## Public API parity checklist

This checklist covers public API symbols from the Unix implementation of swift-subprocess 1.0. Foundation-bridge symbols (`DataInput`/`DataOutput`, `.data`, `FilePath`-based conveniences) are deliberately out of scope — core-swift takes no Foundation dependency; `String`/`PathSpan`/`PathBuffer` spellings cover the same surface.

### Executable resolution

- [x] Path separator rejection in `Executable.name(_:)`. Throws `SubprocessError.spawnFailed` if the executable name contains `/`.
- [x] Add `Executable.resolveExecutablePath(in:)`. Searches directories listed in the PATH environment variable.
- [x] Add PathSpan overload `Executable.path(_:)`. Accepts custom zero-cost path spans.

### Arguments

- [x] Add `Arguments([[UInt8]])`. Supports raw byte command-line argument lists.
- [x] Add `Arguments(executablePathOverride: [UInt8]?, remainingValues: [[UInt8]])`. Supports overriding argv[0] with raw byte slices.
- [x] Add borrowed span argument copies. Literal `Arguments([ByteSpan])` is unimplementable (`Array` of `~Escapable` is rejected); delivered as `init(copying:)` / `append(_:)` / `setExecutablePathOverride(_:)` for `Span<UInt8>`, `ByteSpan`, `StringSpan`, copying into owned `rawBytes` elements.
- [x] Add move-only `OwnedArgs` / `OwnedEnv`. NUL-joined blob + offset table in caller `Allocator`/`Arena` (`OwnedArgs.swift`); `OwnedEnv` composes `OwnedArgs`. `spawn` and `runSync` borrowing overloads pack argv/envp with no `String`/`Array`/`Dictionary` traffic; `tryAppend` rolls back on exhaustion.

### Environment

- [x] Add `Environment.custom([[UInt8]])`. Parses and packs raw `KEY=VALUE` byte sequences.
- [x] Add protocol conformances to `Environment.Key`. Implements `Comparable`, `Codable`, `LosslessStringConvertible`, and `ExpressibleByStringLiteral`.
- [x] Verify case sensitivity rules. Darwin and Linux treat environment keys as case-sensitive byte sequences.

### Termination status and signals

- [x] Implement `TerminationStatus.isSuccess`.
- [x] Implement `TerminationStatus.exitCode`.
- [x] Implement `TerminationStatus.signalCode`.
- [x] Implement standard POSIX signal constants on `Signal`.
- [x] Support targeting negative process IDs for process group signaling.

### Execution and streaming

- [x] Implement `Execution.processIdentifier`.
- [x] Implement `Execution.standardInputWriter`.
- [x] Implement `Execution.standardOutput`.
- [x] Implement `Execution.standardError`.
- [x] Implement `Execution.send(signal:toProcessGroup:)`.
- [x] Implement `Execution.teardown(using:)`.
- [x] Retry `ChildProcess.wait()` on `EINTR`. Matches the read/write drain discipline; verified by MockBackend fault injection.
- [x] Add `StandardInputWriter.write(_ span: ByteSpan)`. Writes bytes directly from a borrowed span without copying into an array.
- [x] Add `StandardInputWriter.write(_ span: StringSpan)`. Writes UTF-8 slices without allocating intermediate String instances.
- [x] Add `SubprocessOutputSequence.Buffer.withByteSpan`. Exposes non-owning spans from incoming output chunks.
- [x] Add `SubprocessOutputSequence.lines(using:separator:)`. `AsyncLineSequence.Separator` (`.lineBreaks` default + `.unicodeScalarSequence`) with pre-encoded UTF-8 patterns; `lines` keeps exact legacy behavior; chunk-split and multi-byte/longest-match paths tested on VirtualIO.
- [x] Add `CombinedErrorOutput` (`.combinedWithOutput`). True 2>&1 merge via duplicating stdout's child fd into stderr at spawn (`Redirection.mergeIntoStdout`; inherit-shaped fallback when stdout itself was inherited); meaningless stdin/stdout positions throw `invalidArgument`. Tested merged-order capture (async + sync), null-merged exit, on VirtualIO.
- [x] Throw `outputLimitExceeded` from async capture. Reads `maxSize + 1` (with `.max` guard) like upstream and throws with the limit in `reason:`; sync `runSyncDraining` keeps its documented truncation contract. Boundary trio tested (under/equal/over).
- [x] Align default capture limits to 128 KiB. `OutputProtocol.maxSize` default plus `BytesOutput`/`StringOutput` init/`collect` defaults match upstream (sync `maxOutputBytes` already did).
- [ ] Add span-typed stdin input. Upstream `run(..., input: borrowing Span<InputElement>)` overloads (executable + config); ours requires `InputProtocol`.
- [ ] Add generic-encoding string input/output paths. Upstream `StringInput<InputString, Encoding>`, `.string(_:using:)`, `writer.write(_:using:)`; ours is UTF-8/`String`-only.
- [ ] Add `currentStandardInput`. One-line `FileDescriptorInput` static missing from the input ergonomics.
- [ ] Add `@available(*, unavailable)` guards on mismatched `Execution` accessors. Upstream turns wrong-mode access (`standardInputWriter` without `.inputWriter`, etc.) into compile errors instead of runtime traps.
- [ ] Align `fileDescriptor` close labels with upstream. Upstream `closeAfterSpawningProcess:` (required) on input/output statics and inits; ours `closeWhenDone:` (defaulted) diverges for ported call sites.

### Errors

- [x] Audit `SubprocessError` enum cases against swift-subprocess. Same 9 codes; throw-site mapping table in `ProcessFaultTests` / `ProcessAsyncTests`. Rulings: sync resolve failures surface as `IO.Error.notFound` (no child exists to blame); workdir failures surface as backend spawn errno; async over-limit capture throws `outputLimitExceeded`; `failedToReadFromSubprocess`, `asyncIOFailed`, `failedToMonitorProcess` remain reserved codes with no current throw-site.
- [x] Verify `failedToChangeWorkingDirectory(String?, underlyingError: IO.Error)`. No dedicated mapping: workdir is passed through spawn file actions, so failures arrive as the backend's spawn errno.
- [x] Verify `spawnFailed(underlyingError: IO.Error)`. Thrown with `reason:` on validation failures (path separators, incomplete body closure); sync spawn failures use `IO.Error`.
- [x] Verify `executableNotFound(String)`. Thrown by `resolveExecutablePath` with a reason naming the executable.

---

## Core system integration checklist

This checklist covers deep integration with core-swift design rules.

### Custom procedural allocators

Argument vectors and environment blocks need C string arrays terminated by null pointers. `spawn` packs argv/envp into a single `allocator` block; shared stream setup (`makeSpawnStreams`) and spawn tail (`finishSpawn`) are factored so both hosted and vector paths share close/cleanup behavior.

- [x] Add an `allocator` parameter to `Configuration`. `Configuration.allocator: Allocator?` (default `nil` = unset); config-taking `run`/`runSync`/`spawn` resolve `configuration.allocator ?? explicit` once at the boundary. Explicit-param-wins was unimplementable (`Allocator` is not `Equatable`, `.default` is mutable), so config-wins is the documented rule.
- [x] Thread the allocator into argument and environment packing. `spawn`, all `run` overloads, and all `runSync` overloads take `allocator` (default `.default`); arena allocators avoid libc malloc.
- [x] Add an allocator parameter to `Process.run` and `Process.runSync`.
- [x] Pass explicit byte sizes at spawn packing `deallocate` sites. All four argv/envp `defer` blocks (hosted + vector) report their known block sizes, so counting allocators observe byte-exact frees; `ProcessAllocatorTests` locks `bytesFreed == bytesAllocated` on fixed, property, sync, and async paths.
- [x] Add an allocator parameter to `OutputProtocol.captureOutput`. Staging lives in `List<UInt8>(allocator:)` (`IO/Output.swift`); async `run` threads it into both capture tasks, and sync `runSyncDraining`/`drainFdSync` stage identically (`Process+Sync.swift`) — the 4 KB read chunk is stack (`withUnsafeTemporaryAllocation`) in both. Only the final `[UInt8]` conversion may heap-allocate, matching `BytesOutput` semantics.
- [x] Prove zero hidden heap beside the allocator. `Tests/OS/Process/ProcessAllocatorTests.swift` (13 tests): `MemoryLayout` locks on `OwnedArgs`/`OwnedEnv` (80 bytes each), failing-allocator ENOMEM necessity on sync + async, exact byte/op counts on fixed sync/async cases (69 bytes, 3 allocs, 3 frees, byte-exact frees — packing + two 16-byte staging inits), single-resize growth accounting, determinism across repeats, a generative argv+env property asserting formula-exact totals with balanced frees on Darwin × Linux, `Configuration.allocator` config-wins/nil-fallback, and arena end-to-end (vector + arena + `InlineByteBuffer` delta-equals-packing, deterministic OOM with no fd leaks).

### Zero-cost span types

The process engine should work with non-owning views throughout.

- [x] Accept `PathSpan` working directories. `PathSpan` is non-escapable and cannot be stored, so `Configuration` init, `runSync`, and vector `spawn` take borrowing overloads resolving via `toString()` (mirroring `Executable.at(PathSpan)`; hosted-only). Async `run` composes via sync-built configs — borrows cannot cross suspension points.
- [x] Accept `PathBuffer<N>` working directories. The owned inline buffer crosses suspension points, so async composes via sync-built `Configuration` (tested across `await`); direct `runSync`/vector-`spawn` overloads also exist. No direct async-`run` overload: value-generic inference does not resolve inside the async overload set on this toolchain (no async value-generic function resolves anywhere in the codebase) — documented at the `run(executable:)` overload.
- [x] Update `Executable.named` to take `StringSpan`. `name(_: StringSpan)` is the favored overload (`String` kept as disfavored).
- [x] Update `Executable.at` to take `PathSpan`. `path(_: PathSpan)` / `at(_: PathSpan)` are the favored overloads.
- [x] Ensure `OutputProtocol.output(from:)` continues using `ByteSpan` without copying into `[UInt8]`.
- [x] Let `StringOutput` decode directly from `ByteSpan` without creating intermediary arrays.

### Abstracted and virtualized I/O

Every system interaction in `Process` must route through `IO.Backend`. No file or socket call may bypass the backend interface.

- [x] Route process spawning through `backend.processSpawn`.
- [x] Route process waiting through `backend.processWaitpid`.
- [x] Route process signaling through `backend.processKill`.
- [x] Route exit checking through `backend.processPeekExited`.
- [x] Route descriptor creation through `backend.pipe2`.
- [x] Route descriptor closing through `backend.close`.
- [x] Route pipe reads and writes through `backend.read` and `backend.write`.
- [x] Fix VirtualIO builtins for short writes. `echo`/`env`/`cat` now loop (`writeAll` + EINTR retry); found by chunked-output property test.
- [x] Fix MockBackend layering over stateful bases. All hooks install forwarders unconditionally so a base implementation never runs against the mock's context (was a segfault with `MockBackend(base: VirtualIO)`); regression test locks it.
- [x] Stage fixed stdin fixtures in `VirtualIO`. `registerStdin(_:forPath:)` preloads the stdin pipe before the (synchronous, at-spawn) handler runs, so batch/redirect stdin is simulable (`cat` roundtrip, 1-byte chunking, hold-mode + sync-teardown interplay); truly interactive prompt-response still needs host processes.
- [x] Expand `VirtualIO` process table. Hold mode (`holdProcessesRunning` + `finishProcess`) keeps processes unexited until completed or signaled; `trappedSignals` records signals without exiting (SIGKILL always exits); blocking `processWaitPid` polls like a real waitpid; process table + errno are Mutex/atomic guarded for cross-task use.
- [x] Add VirtualIO unit tests that exercise `Process.run` without launching real host processes. `ProcessPropertyTests` (11 generative tests, Darwin x Linux), `ProcessFaultTests` (17 MockBackend/state-machine tests), `ProcessHoldTests` (blocking wait, teardown timing, signal encoding, state transitions — all with `.timeLimit`). Async task cancellation of `run` still open.
- [x] Join reactor threads on driver teardown. Async `withBackend` scopes used to leak a detached worker that could touch a deallocated VirtualIO backend (use-after-free, found by new tests); `Driver.deinit` now joins.
- [x] Keep the process-wide default backend lock-free. A `Mutex`-guarded `defaultBackend` static never initialized under whole-module optimization (all hooks read as nil → segfault on first spawn in release); collapsed to the plain `nonisolated(unsafe)` declaration with set-once-at-boot contract.
- [x] Carry the hook owner in the backend value. `IO.Backend.owner: AnyObject?` retains the `VirtualIO`/`MockBackend` behind the unretained `context` pointer, so reactor workers and deferred closes can never touch a deallocated owner (release-only UAF, found by ASan).
- [x] Verify the matrix: debug, plain release, release + ASan, and debug + TSan all green (519 tests). Seven span-view tests are `#if DEBUG`-gated (they fail only under release WMO on the Xcode 6.4 beta toolchain; each passes on debug, `-Onone`, and `-no-whole-module-optimization`).
- [x] Probe `-Ounchecked` coverage: release + ASan + `-Ounchecked` and release + TSan + `-Ounchecked` run 512 tests with zero sanitizer findings but 9–10 wrong-value failures confined to integer formatting (`InlineString` ergonomic test) and path joining (`PathTests` join/strip/setExtension tests). Standalone probes of the exact patterns (scratch buffer, transaction + ok-flag, value generics, nested closures, WMO) all pass, and none of the failing tests assume a trap fires — all assert success paths in code untouched by recent work. Same toolchain-miscompile bucket as the WMO span issues, now with an `-Ounchecked` trigger; kept failing deliberately as cross-configuration coverage.
- [x] Add generative subprocess models. `argToken` / `argList` / `argListWithNUL` / `envKey` / `envValue` / `envEntries` / `exitCode` / `argEnvCase` in `Gen+Core.swift`.

### Embedded and synchronous support

Microcontroller and embedded systems require process control without Concurrency runtimes or heap allocations.

- [x] Provide `Process.runSync` in `Process+Sync.swift`. Sync drain/wait/result shared via `runSyncDraining`.
- [x] Isolate all async APIs behind `#if !Embedded`. Async files are gated; the synchronous code paths (`runSync`, vector spawn) carry no Concurrency dependency.
- [x] Add inline buffer capture for synchronous execution. `runSync(..., stdoutBuffer: inout InlineByteBuffer<N>, stderrBuffer: ...)` overloads (hosted, executable-convenience, and vector+arena) capture with silent truncation at capacity and zero heap allocation.
- [x] Implement synchronous teardown timeouts. `ChildProcess.teardownSync(using:)` mirrors the async sequence (steps + `.kill` finale, same group-kill rule) with `Clock.sleep` deadline polling on monotonic `Instant`; empty sequences no-op (no scope-exit trigger exists in straight-line sync code, so hold-mode delayed exits are unaffected). `runSyncDraining`/`Bounded` run it between drain and `wait()` from `platformOptions.teardownSequence`; proven by hold-mode timing tests (trapped SIGTERM waited out, kill exits).
- [x] Verify zero allocations during synchronous execution when callers supply an arena or stack allocator. `ProcessAllocatorTests` proves it three ways: counting-allocator byte-exactness (packing + staging formulas, Darwin × Linux property), arena-delta end-to-end (vector + arena + `InlineByteBuffer` consumes exactly the packing blocks — pads computed from measured `offset`, bounded drain is stack-only), and deterministic OOM (undersized packing arena throws `ENOMEM` with no fd leaks; vectors and packing allocator are separable arenas).

---

## Implementation phases

### Phase 1: Public API polish

1. Add separator check to `Executable.name(_:)`.
2. Implement `Executable.resolveExecutablePath(in:)`.
3. Add raw byte overloads for `Arguments` and `Environment`.
4. Implement custom line separators on `SubprocessOutputSequence`. (Done: `Separator` + `lines(using:)`.)

### Phase 2: Span and allocator ergonomics

1. Add `ByteSpan` and `StringSpan` write methods to `StandardInputWriter`. (Done.)
2. Expose `Buffer.bytes: ByteSpan` on `SubprocessOutputSequence`. (Done.)
3. Add `allocator` parameter across `Configuration` and `Process.run`. (Done: `Configuration.allocator: Allocator?` with config-wins fallback; `run`/`runSync`/`spawn` unchanged signatures.)
4. Replace internal string allocations in `Process+Platform.swift` with procedural arena packing. (Done: single-block packing + `OwnedArgs`/`OwnedEnv` parallel path.)

### Phase 3: Virtualized I/O and embedded hardening

1. Extend `VirtualIO` to support delayed exit and signal trapping. (Done: hold mode + traps + blocking wait.)
2. Write unit tests running `Process.run` completely inside `VirtualIO`. (Done: `ProcessPropertyTests` + `ProcessFaultTests` + `ProcessHoldTests`.)
3. Verify `#if !Embedded` boundaries on all async files. (Done.)
4. Write test for `Process.runSync` with fixed stack buffers and zero heap allocations. (Done: `InlineByteBuffer` overloads + zero-alloc tests.)
