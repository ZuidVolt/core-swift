# Porting contract: what a subprocess backend must provide

The sync drain, async capture, streaming, and supervision stack runs on
`IO.Backend` — one concrete struct of hooks (`Sources/Core/OS/IO/Backend.swift:142`),
satisfied by the host (real fds) and by VirtualIO (simulated fds). A future
MCU or hosted-freestanding backend only needs the subset below, with the
behavioral rules attached. Signatures alone are not the contract: most of the
load-bearing semantics are behavior (EOF, errno identity, signal effects),
enforced by `Tests/Core/OS/Process/SubprocessBackendContractTests.swift`.

## Hook subset (12 of ~40)

Spawn and plumbing (`Process+Platform.swift`, `API.swift`, `Pipe.swift`):

- `processSpawn`, `pipe`, `duplicate`, `close`, `open`, `setNonBlocking`
- `platform` (selects the errno table for `lastError`)

Sync drain and streaming (`Process+Sync.swift`):

- `read`, `close`, `setNonBlocking`, `lastError`, `usesHostReactor`
- host path additionally: `Reactor.Driver.waitForRead`
- virtual path additionally: `Clock.sleep` (10ms poll quantum)

Async capture (`IO/Output.swift`, `IO/Input.swift`):

- `read`, `write`, `close`, `lastError`
- host path: `Reactor.Driver.waitForRead` / `waitForWrite`

Supervision (`Execution.swift`):

- `processKill`, `processPeekExited`, `processWaitPid`, `lastError`
- `waitForExit` is a `ChildProcess` helper (`Execution.swift:260`), not a hook:
  async poll on `processPeekExited`
- `Clock.sleep` for step-grace polling

Everything else on `Backend` (sockets, files, stat, flock, …) is irrelevant
to subprocess and may trap-not-implemented on a minimal port.

## Behavioral rules (the actual contract)

1. **EINTR is retried transparently; wouldBlock waits.** `.interrupted`
   restarts the read; `.wouldBlock` parks (host reactor or 10ms poll-sleep)
   and retries. Any other errno from a mid-stream read throws
   `failedToReadFromSubprocess` — never truncate (`IO/Output.swift:72`).
2. **Wait for true EOF.** Drains return only on read-0 with all write ends
   closed. A live third party holding a pipe open (grandchild, held child)
   must keep the reader parked, not EOF it. Cancellation and deadlines are
   the only early exits (`.interrupted` / `.timedOut`).
3. **Non-blocking applies to spawn-created parent fds only.** Flip
   post-take, parent side, `.pipe`-gated. Never flip a caller-owned `.file`
   descriptor, and never the child's ends (`Pipe.make` flips both — do not
   use it at spawn).
4. **`usesHostReactor` routing.** Nil-owner backends (real host fds) wait
   on the shared reactor; owned backends (virtual/mock) poll-sleep. A
   nil-owner virtual fd misroutes to the host reactor (fail-fast or wrong-fd
   hang); a host wrapper with owner degrades safely to poll-sleep.
   Assumed, not proven — no such backend exists yet.
5. **Errno is backend-scoped.** Consumers must call `backend.lastError()`,
   never `IO.Error.fromErrno` bare (which defaults to host). Linux EDEADLK
   is not `.wouldBlock`; each platform table must preserve that distinction
   (`SubprocessErrnoPlatformTests`).
6. **Signal effects.** SIGKILL always exits, even held processes; trapped
   signals (VirtualIO `trappedSignals`) are recorded, not acted on.
   VirtualIO is stricter than Unix here: signaling an unreaped zombie
   overwrites its recorded status (Unix preserves it). The sync liveness
   guard (`Execution.swift:193`) relies on this — never signal dead children
   or exit statuses clobber (`terminateReapsExited` proves it).
7. **pidfds (host Linux only).** `core_spawn` best-efforts a CLOEXEC
   pidfd per child (x86_64/aarch64; -1 elsewhere, including all Apple
   platforms). Non-group kills prefer `pidfd_send_signal` (syscall 424 —
   a prior 422 was preadv2 and silently signaled nothing) with an
   EBADF-only pid fallback: ESRCH/EPERM from a valid pidfd is authoritative
   and must NOT fall back, or a recycled pid could be signaled. `ChildProcess`
   (~Copyable, single owner) closes its pidfd exactly once in `deinit`;
   `Execution` and other borrowers hold the int only and tolerate EBADF.
   `waitpid` stays pid-based: reaping your own unreaped child is already
   race-free.
8. **Teardown always ends in SIGKILL.** Both ladders append the terminal kill
   rung unconditionally, including for empty input sequences. The kill rung
   inherits process-group targeting from the last explicit step.
9. **Reaping is single-winner.** Concurrent teardowns/waits must not
   double-reap into ECHILD: one shared reaped-state box per Execution,
   losers replay the winner's status (`ReapedBox`, `Execution.swift:372`).
10. **Virtual fds are monotonic, never reused** (VirtualIO `nextFd` from 100).
   Double-close is harmless. A port may differ but must keep close-idempotent
   and document its reuse discipline, because tests close explicitly.

## Clock rules

- `Instant.now()` follows the task-local clock backend on hosted builds;
  `Clock.sleep` drives all grace/poll timing (10ms drain quantum, step
  graces, `waitForExit` poll interval). A port must wire both to the same
  timebase or deadlines and graces diverge.
- Virtual-clock tests are parallel-safe by construction, but house
  convention keeps clock-swapping suites `.serialized`.

## Memory bounds

- Fixed 4 KiB stack chunk per read; arena-staged accumulation, never
  per-byte heap traffic in the loop.
- `maxLineLength` default 65_536: the splitter throws `.noSpace` past the
  cap rather than growing without bound. Unbounded only up to the caller's
  explicit limit.
- Bounded overloads (`InlineByteBuffer` capacities) truncate silently at
  capacity with zero heap allocation — the one sanctioned truncation, chosen
  by the caller at the type level.

## What is intentionally out of scope

Windows graceful shutdown (WM_CLOSE / CTRL events), pidfd signaling,
`waitid` reaping, fork-EAGAIN retry, Foundation encoding interop, per-process
I/O cancellation with partial return (we throw; upstream returns partial —
parked unless Perch/Vigil ask), throwing `.sequence` (needs Perch sign-off;
`.lines` already throws).

## Enforcement

`Tests/Core/OS/Process/SubprocessBackendContractTests.swift` exercises the
subset on VirtualIO × {darwin, linux}: pipe roundtrip, EBADF identity,
spawn/peek/kill/wait lifecycle, and points at the suites owning the rest
(drain properties, teardown contracts, errno platforms). A new backend
passes the port by passing that file plus the pinned suites — no new
harness required.
