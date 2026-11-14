// Tests/OS/Process/ProcessHoldTests.swift
//
// Delayed-exit and signal-trap tests for VirtualIO hold mode.
// A held process stays unexited until `finishProcess` or an untrapped signal,
// so blocking wait, teardown timing, and signal encoding run entirely in
// memory. Blocking tests carry a `.timeLimit` trait instead of internal
// deadlines, mirroring real waitpid semantics.

import Core
import Foundation
import PropertyBased
import Testing

@Suite("Process Hold Mode & Signal Trap Tests")
struct ProcessHoldTests {

    @Test("Blocking wait returns promptly after concurrent finish", .timeLimit(.minutes(1)))
    func testBlockingWaitTiming() async throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        let backend = vIO.makeBackend()
        let child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["held"]),
            backend: backend
        )
        let pid = child.pid
        _ = child.pid  // Keep the handle alive until scope end; deinit cleanup is ESRCH-safe.
        let start = ContinuousClock.now
        let waiterStatus = try await withThrowingTaskGroup(of: Int32.self) { group in
            group.addTask {
                var st: Int32 = 0
                let r = backend.processWaitPid(pid, -1, &st, 0)
                guard r == pid else {
                    throw IO.Error.other(r)
                }
                return st
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(100))
                let finished = vIO.finishProcess(pid: pid, exitStatus: 42)
                guard finished else {
                    throw IO.Error.other(-2)
                }
                return Int32(-1)
            }
            var waiter: Int32?
            for try await value in group {
                if value != -1 {
                    waiter = value
                }
            }
            return waiter
        }
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(80))
        #expect(waiterStatus == (42 << 8))
        // The hook-level wait above already reaped the entry; the handle must
        // not wait again (its ECHILD mapping would read ambient errno, not the
        // child's backend). Deinit cleanup is safe: kill/WNOHANG ignore ESRCH.
        #expect(vIO.processes.isEmpty)
    }

    @Test("Teardown waits out trapped SIGTERM then kills", .timeLimit(.minutes(1)))
    func testTeardownTimingTrapped() async throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.trappedSignals = [15]
        vIO.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
        let backend = vIO.makeBackend()
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/sleeper")),
            backend: backend
        )
        let pid = child.pid
        let execution = Execution<NoInput, DiscardedOutput, DiscardedOutput>(
            processIdentifier: pid,
            backend: backend,
            inputWriter: nil,
            outputStream: nil,
            errorStream: nil
        )
        let start = ContinuousClock.now
        let token = await execution.teardown(using: [
            TeardownStep.send(
                signal: .terminate, toProcessGroup: false, allowedDurationToNextStep: .milliseconds(60))
        ])
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(40))
        // The implicit terminal SIGKILL reaps: teardown returns the status,
        // wait honors the token instead of double-reaping into ECHILD.
        #expect(token == .signaled(9))
        let status = try child.wait(reapedElsewhere: token)
        #expect(status == .signaled(9))
    }

    @Test("Kill signals encode as signaled termination status")
    func testKillSignalEncodingProperty() async {
        let sigGen = Generator<Int, Shrink.None<Int>> { rng in
            Int.random(in: 1...31, using: &rng)
        }

        await propertyCheck(input: sigGen) { sig in
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            do {
                var child = try Subprocess.spawn(
                    Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                    backend: backend
                )
                let rc = backend.processKill(child.pid, -1, Int32(sig), 0)
                guard rc == 0 else {
                    Issue.record("Kill failed for signal \(sig)")
                    return
                }
                let status = try child.wait()
                if status != .signaled(Int32(sig)) {
                    Issue.record("Expected signaled(\(sig)), got \(status)")
                }
                if status.isSuccess {
                    Issue.record("Signaled termination must not succeed (sig \(sig))")
                }
            } catch {
                Issue.record("Signal probe threw for sig \(sig): \(error)")
            }
        }
    }

    @Test("Sync teardown waits out trapped SIGTERM then kills")
    func testTeardownSyncTimingTrapped() throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.trappedSignals = [15]
        vIO.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
        let backend = vIO.makeBackend()
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/sleeper")),
            backend: backend
        )
        let start = ContinuousClock.now
        child.teardownSync(using: [
            TeardownStep.send(
                signal: .terminate, toProcessGroup: false, allowedDurationToNextStep: .milliseconds(60))
        ])
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(40))
        let status = try child.wait()
        #expect(status == .signaled(9))
    }

    @Test("runSync runs the teardown sequence for lingerers with null streams")
    func testRunSyncTeardownLingeringChild() throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.trappedSignals = [15]
        vIO.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
        let backend = vIO.makeBackend()
        let options = PlatformOptions(teardownSequence: [
            TeardownStep.send(
                signal: .terminate, toProcessGroup: false, allowedDurationToNextStep: .milliseconds(60))
        ])
        // Null streams: no pipes, so the drain completes instantly and the
        // lingering (held) child reaches wait-with-teardown directly.
        let start = ContinuousClock.now
        let result = try Subprocess.runSync(
            executable: .at("/bin/sleeper"),
            platformOptions: options,
            stdin: .null,
            stdout: .null,
            stderr: .null,
            backend: backend
        )
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(40))
        #expect(result.status == .signaled(9))
    }

    @Test("runSync teardown no-ops for children that already exited")
    func testRunSyncTeardownExitedChild() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        let options = PlatformOptions(teardownSequence: [.kill])
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["done"],
            platformOptions: options,
            backend: backend
        )
        // Exited(0) proves the kill step never fired (guard on aliveness).
        #expect(result.status == .exited(0))
        #expect(result.utf8Output == "done\n")
    }

    @Test("Cancellation during body still honors teardown step durations", .timeLimit(.minutes(1)))
    func testCancelHonorsTeardownDurations() async throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.trappedSignals = [15]
        vIO.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
        let backend = vIO.makeBackend()
        let options = PlatformOptions(teardownSequence: [
            TeardownStep.send(
                signal: .terminate, toProcessGroup: false, allowedDurationToNextStep: .milliseconds(60))
        ])
        // The body must be suspended in async work when cancel lands: after
        // it returns, only the uncancellable sync wait() remains and no
        // teardown trigger is left alive.
        let start = ContinuousClock.now
        let task = Task {
            try await Subprocess.run(
                .at("/bin/sleeper"),
                platformOptions: options,
                output: .discarded,
                error: .discarded,
                backend: backend
            ) { _ in
                try await Task.sleep(for: .seconds(60))
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError from the cancelled run")
        } catch is CancellationError {
        } catch {
            Issue.record("Wrong error type: \(error)")
        }
        // 50ms sleep + 60ms TERM wait: instant teardown would land ~50ms.
        #expect(ContinuousClock.now - start >= .milliseconds(90))
        #expect(vIO.processes.isEmpty)
    }

    @Test("Held process transitions: peek, WNOHANG, finish, reap")
    func testHoldStateTransitions() throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        let backend = vIO.makeBackend()
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
            backend: backend
        )
        let pid = child.pid
        #expect(backend.processPeekExited(pid) == false)

        var probe: Int32 = 0
        #expect(backend.processWaitPid(pid, -1, &probe, 1) == 0)

        #expect(vIO.finishProcess(pid: pid, exitStatus: 3) == true)
        #expect(vIO.finishProcess(pid: pid) == false)
        #expect(vIO.finishProcess(pid: 999_999) == false)
        #expect(backend.processPeekExited(pid) == true)

        let status = try child.wait()
        #expect(status == .exited(3))
        #expect(status.exitCode == 3)
    }
}
