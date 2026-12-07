# Post-mortem: Ubuntu 26.04 GitHub Actions parallel `swift test` hang

Date: 2026-12-06
Status: Open (reproduced 3/3 on GitHub Actions `ubuntu-26.04` under parallel `swift test`; passes 100% under `swift test --no-parallel`; does not reproduce on macOS, `cachyos` Linux, or Ubuntu 24.04 `swift:6.4-noble`).

## Summary

Running parallel `swift test` on GitHub Actions `ubuntu-latest` (`ubuntu-26.04`, `x86_64-unknown-linux-gnu`, Swift 6.4.3) finishes ~700+ tests in 35 to 55 seconds and then hangs indefinitely until cancelled. Every hung run leaves the exact same orphan process tree:

```text
swift-test -> CoreTests-test-runner -> bash -> sleep
```

Only one test in the repository spawns `/bin/bash` with a `sleep` loop: `testTeardownSequenceExecution` in `Tests/Core/OS/Process/ProcessPlatformOptionsTests.swift`.

## Observed evidence

- **Run 1 (`workflow-full.log`, before `.timeLimit`):**
  - 715 tests printed `passed` between `04:13:21` and `04:13:31`, then 6 minutes of silence until manual cancel at `04:19:33`.
  - Orphans killed at cancel: `swift-test` (2862), `CoreTests-test-runner` (3309), `bash` (3393), `sleep` (5634).
  - PID delta (`5634 - 3393 = 2241` over `397s`, ~5.6 spawns/sec) proves `bash` passed `echo ready` and ran `while true; do sleep 0.2 & wait $!; done` for the entire 6.5 minutes without receiving `SIGKILL`.
- **Run 2 (after adding `.timeLimit(.minutes(1))` to `ProcessPlatformOptionsTests` and `Task.isCancelled` guards to `ReactorDriver.waitForRead`/`waitForWrite`):**
  - 734 tests printed `passed` by `04:44:22`, then 5+ minutes of silence until cancel at `04:49:41`.
  - Orphans killed at cancel: `swift-test` (2676), `CoreTests-test-runner` (3135), `bash` (3433), `sleep` (5205).
  - Crucially, `.timeLimit(.minutes(1))` did not kill `bash` at the 1-minute mark. In Swift Testing, `.timeLimit` cancels the test task and awaits unwind; if `withAsyncTaskCleanupHandler`'s `onCleanup` had been scheduled, `execution.teardown` would have sent `SIGKILL` to `bash`. That points to the cooperative concurrency pool or epoll/task scheduling stalling on `ubuntu-26.04`.
- **Run 3 (`stdbuf -oL -eL swift test --no-parallel` on `ubuntu-26.04`):**
  - Passed 100% cleanly with zero hangs.
- **Run 4 (back to parallel `swift test` on `ubuntu-26.04`):**
  - Hung again identically.

## Environment matrix tested

| Environment | Arch | OS | Swift | Mode | Result |
|---|---|---|---|---|---|
| Local Mac | arm64 | macOS 27.2 | 6.4.3 | parallel | Pass (~12s) |
| `cachyos` box (`Scripts/Remote`) | x86_64 | CachyOS Linux 7.3.4 | 6.4.2 | parallel (4 CPU) | Pass (~18s) |
| `cachyos` box (`taskset -c 0,1`) | x86_64 | CachyOS Linux 7.3.4 | 6.4.2 | parallel (2 CPU, `< /dev/null`) | Pass (~18s) |
| Apple `container` (`swift:6.4-noble`) | arm64 | Ubuntu 24.04 | 6.4.3 | parallel (4 CPU, 2 CPU x5, `POOL_WIDTH=1`) | 0/7 hangs (~18s each) |
| Apple `container` (`swift:6.4-noble`) | arm64 | Ubuntu 24.04 | 6.4.3 | `trap '' INT QUIT` on `testTeardownSequenceExecution` | Pass (1.12s) |
| GitHub Actions `ubuntu-latest` | x86_64 | Ubuntu 26.04 | 6.4.3 | `--no-parallel` | Pass |
| GitHub Actions `ubuntu-latest` | x86_64 | Ubuntu 26.04 | 6.4.3 | parallel | **Hang (3/3)** |

## What we already ruled out

- **Inherited `SIG_IGN` on `SIGINT`/`SIGQUIT`:** `core_spawn` passes `POSIX_SPAWN_SETSIGDEF`, and testing under `trap '' INT QUIT` passed on both macOS and Ubuntu 24.04.
- **Simple low-CPU starvation (1 or 2 CPUs):** Passed 5/5 under `taskset -c 0,1` and 1/1 under `SWIFT_CONCURRENCY_COOPERATIVE_POOL_WIDTH=1` in Ubuntu 24.04 (Swift 6.4.3), and passed under `taskset -c 0,1` on `cachyos` (x86_64).
- **Missing `Task.isCancelled` check in `ReactorDriver.waitForRead`/`waitForWrite`:** Fixed in `Sources/Core/OS/IO/Reactor/ReactorDriver.swift`, did not stop the `ubuntu-26.04` hang.
- **Missing `defer { readyContinuation.finish() }` in `ProcessPlatformOptionsTests`:** Fixed, did not stop the `ubuntu-26.04` hang.
- **Bonus bug found during container repro (fixed):** `Sources/Core/OS/FS/Flags.swift` hardcoded `O_DIRECTORY = 65_536` (x86_64), which is `O_DIRECT` on arm64 Linux (`O_DIRECTORY` is `16_384` there). Fixed and verified in the arm64 container.

## Next diagnostic step when revisiting

The one decisive piece of data we do not have yet is the live thread state of `CoreTests-test-runner` on `ubuntu-26.04` while it is hung. To capture it in one manual `workflow_dispatch` run:

1. Run `stdbuf -oL -eL swift test` (parallel) under a 120s watchdog on `ubuntu-26.04`.
2. When the watchdog trips, dump:
   - `ps -ef` for `CoreTests-test-runner`, `bash`, `sleep`, `sh`
   - `/proc/<pid>/task/*/wchan` and `/proc/<pid>/task/*/stack` (or `gdb`/`lldb --batch -p <pid> -o "thread backtrace all"`)
   - `/proc/<pid>/fd` for `CoreTests-test-runner` and `bash`
3. That backtrace will immediately distinguish between:
   - A Swift 6.4.3 runtime / `libdispatch` / glibc 2.43 cooperative-pool deadlock on `ubuntu-26.04`,
   - An `epoll` / `ReactorDriver` thread exit or missed wakeup specific to x86_64 `ubuntu-26.04`, or
   - A specific blocking syscall inside a parallel test holding the cooperative pool threads.
