import Core
import Testing

/// Regression tests for the teardown race: the body closure, the capture
/// tasks, and the teardown sequence must race each other, never serialize
/// behind a lingering child. Mirrors swift-subprocess's
/// `withAsyncTaskCleanupHandler` + `.processTerminated` watcher contract.
@Suite("Subprocess teardown race")
struct TeardownRaceTests {
    struct BodyBoom: Error {}

    @Test(
        "Body throw while child lingers returns promptly (child is torn down)",
        .timeLimit(.minutes(1))
    )
    func bodyThrowWhileChildLingers() async throws {
        let start = Instant.now()
        do {
            _ = try await Subprocess.run(
                executable: .at("/bin/sleep"),
                arguments: ["30"],
                output: .string,
                error: .string
            ) { _ in
                throw BodyBoom()
            }
            Issue.record("run should rethrow the body error")
        } catch is BodyBoom {
            // Expected: the body error propagates after teardown.
        }
        let elapsed = Instant.now() - start
        #expect(elapsed < .seconds(20), "run wedged behind lingering child (took \(elapsed))")
    }

    @Test("Body error wins and run returns promptly with piped input", .timeLimit(.minutes(1)))
    func bodyErrorWinsWithPipedInput() async throws {
        // Hermetic wedge: VirtualIO holds the child running (no real
        // processes, no signals, no pipe buffers to fill), the body throws
        // immediately, and kill-first must surface BodyBoom promptly.
        // The 1 MiB feeder-overfill variant of this scenario kills the
        // test runner with SIGPIPE on the host backend — a pre-existing
        // hazard shared with upstream (neither suppresses SIGPIPE on
        // feeder writes); see the report. VirtualIO has no signals, so
        // the error-path ordering is testable here without that hazard.
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.registerProcessHandler(path: "/bin/sleep") { _, _, _, _, _, _ in 0 }
        let backend = vIO.makeBackend()
        let start = Instant.now()
        do {
            _ = try await Subprocess.run(
                executable: .at("/bin/sleep"),
                arguments: ["30"],
                input: .string("hello\n"),
                output: .string,
                error: .string,
                backend: backend
            ) { _ in
                throw BodyBoom()
            }
            Issue.record("run should rethrow the body error")
        } catch is BodyBoom {
            // Expected.
        }
        let elapsed = Instant.now() - start
        #expect(elapsed < .seconds(20), "run wedged (took \(elapsed))")
    }

    @Test("Direct teardown reaps exactly once; wait honors the token", .timeLimit(.minutes(1)))
    func teardownReapToken() async throws {
        // F7 proper, per the shared reaped-state design: teardown returns
        // the status it reaped, wait(reapedElsewhere:) honors it without a
        // second waitpid, and a repeat teardown replays the same token
        // instead of ECHILD-blowing-up.
        let vio = VirtualIO()
        let backend = vio.makeBackend()
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
            backend: backend
        )
        let pid = child.pid
        #expect(vio.processes[pid] != nil)
        let execution = Execution<NoInput, DiscardedOutput, DiscardedOutput>(
            processIdentifier: pid,
            backend: backend,
            inputWriter: nil,
            outputStream: nil,
            errorStream: nil
        )
        let token = await execution.teardown(using: [TeardownStep.kill])
        #expect(token == .exited(0))
        #expect(vio.processes[pid] == nil)
        let status = try child.wait(reapedElsewhere: token)
        #expect(status == token)
        let again = await execution.teardown(using: [TeardownStep.kill])
        #expect(again == token)

        // Already-reaped children report nil instead of throwing: nothing
        // left to reap, and the caller must not waitpid again.
        var child2 = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["y"]),
            backend: backend
        )
        let pid2 = child2.pid
        _ = try child2.wait()
        let execution2 = Execution<NoInput, DiscardedOutput, DiscardedOutput>(
            processIdentifier: pid2,
            backend: backend,
            inputWriter: nil,
            outputStream: nil,
            errorStream: nil
        )
        let nothing = await execution2.teardown(using: [TeardownStep.kill])
        #expect(nothing == nil)
    }

    @Test("terminate() reaps an exited child and replays on second wait", .timeLimit(.minutes(1)))
    func terminateReapsExited() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            let backend = vio.makeBackend()
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            let status = try child.terminate()
            #expect(status == .exited(0))
            #expect(vio.processes[child.pid] == nil)
            // A second wait replays the recorded status instead of ECHILD.
            #expect(try child.wait() == .exited(0))
        }
    }

    @Test("terminate() kills a live held child despite trapped TERM", .timeLimit(.minutes(1)))
    func terminateKillsLiveHeld() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/sleeper")),
                backend: vio.makeBackend()
            )
            let pid = child.pid
            // Backstop, not the mechanism: exits the child at 3s — after the
            // default ladder's 1s grace — so a broken kill rung fails
            // deterministically with .exited(42) instead of hanging.
            Task { try? await Task.sleep(for: .milliseconds(3000)); _ = vio.finishProcess(pid: pid, exitStatus: 42) }
            let start = Instant.now()
            let status = try child.terminate()
            #expect(Instant.now().durationSince(start) < .seconds(5))
            #expect(status == .signaled(9), "expected SIGKILL on \(platform), got \(status)")
            #expect(vio.processes[pid] == nil)
        }
    }

    @Test("terminate(using: []) kills immediately with no grace wait", .timeLimit(.minutes(1)))
    func terminateEmptySequenceKills() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/sleeper")),
                backend: vio.makeBackend()
            )
            let pid = child.pid
            // Backstop well after the immediate kill: distinguishes a real
            // SIGKILL (.signaled(9)) from a mere wait (.exited(42)).
            Task { try? await Task.sleep(for: .milliseconds(1000)); _ = vio.finishProcess(pid: pid, exitStatus: 42) }
            let status = try child.terminate(using: [])
            #expect(status == .signaled(9), "expected SIGKILL on \(platform), got \(status)")
            #expect(vio.processes[pid] == nil)
        }
    }

    @Test("async teardown kills a live held child", .timeLimit(.minutes(1)))
    func asyncTeardownKillsLiveHeld() async throws {
        // Async parity with terminateEmptySequenceKills: the async sequence
        // also always ends in SIGKILL, even for an empty input.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            let child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/sleeper")),
                backend: vio.makeBackend()
            )
            let pid = child.pid
            Task { try? await Task.sleep(for: .milliseconds(1000)); _ = vio.finishProcess(pid: pid, exitStatus: 42) }
            let execution = Execution<NoInput, DiscardedOutput, DiscardedOutput>(
                processIdentifier: pid,
                backend: vio.makeBackend(),
                inputWriter: nil,
                outputStream: nil,
                errorStream: nil
            )
            let token = await execution.teardown(using: [] as [TeardownStep])
            #expect(token == .signaled(9), "expected SIGKILL on \(platform), got \(String(describing: token))")
            #expect(vio.processes[pid] == nil)
            _ = child
        }
    }
}
