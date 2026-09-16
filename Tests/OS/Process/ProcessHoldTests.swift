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
        await execution.teardown(using: [
            TeardownStep.send(
                signal: .terminate, toProcessGroup: false, allowedDurationToNextStep: .milliseconds(60))
        ])
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(40))
        let status = try child.wait()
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
