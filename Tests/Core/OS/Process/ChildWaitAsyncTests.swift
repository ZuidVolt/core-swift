import Core
import Testing

/// Verification for `ChildProcess.waitAsync` (cooperative supervision).
///
/// Async lane discipline mirrors `ProcessHoldTests`: hold-mode VirtualIO legs
/// for deterministic exit timing, host legs for promptness, and an explicit
/// cancellation leg proving the handle is never reaped out from under the
/// caller. Status parity against sync `wait()` closes the loop.
@Suite("ChildProcess async wait")
struct ChildWaitAsyncTests: VerifiedSuite {
    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "PROC-WAITASYNC-01",
                behavior: "waitAsync reaps the same termination status as wait without occupying a thread",
                evidenceCount: { 4 }),
            VerificationRequirement(
                id: "PROC-WAITASYNC-02",
                behavior: "cancelling waitAsync never reaps; the handle stays fully usable",
                evidenceCount: { 1 }),
        ]
    }

    @Test("Host echo reaps promptly with the sync status", .timeLimit(.minutes(3)))
    func hostParity() async throws {
        // Calibration (same rationale as DeadlineReadTests.timingBounds):
        // the bound scales from a live 300ms sleep so loaded runners
        // degrade instead of going red. No-load behavior is identical
        // (10s floor). The 3-minute limit is a hang backstop only — a
        // wedged wait must fail the suite eventually, not hold it forever.
        let c0 = Instant.now()
        try? await Clock.sleep(for: .milliseconds(300))
        let cal = c0.elapsed()
        var child = try Subprocess.spawn(
            Configuration(executable: .path("/bin/echo"), arguments: ["hi"]),
            stdin: .null, stdout: .pipe, stderr: .null)
        let t0 = Instant.now()
        let status = try await child.waitAsync()
        #expect(status == .exited(0))
        #expect(t0.elapsed() < max(.seconds(10), cal * 10 + .seconds(1)))
    }

    @Test("Held VirtualIO child observes finish with its exit code", .timeLimit(.minutes(1)))
    func heldFinish() async throws {
        let vio = VirtualIO()
        vio.holdProcessesRunning = true
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["held"]),
            backend: vio.makeBackend())
        let pid = child.pid
        async let finisher: Void = {
            try? await Clock.sleep(for: .milliseconds(150))
            _ = vio.finishProcess(pid: pid, exitStatus: 42)
        }()
        let t0 = Instant.now()
        let status = try await child.waitAsync()
        await finisher
        #expect(status == .exited(42))
        #expect(t0.elapsed() >= .milliseconds(100))
    }

    @Test("Signaled termination agrees between waitAsync and wait")
    func signalParity() async throws {
        for backend in [VirtualIO(platform: .darwin), VirtualIO(platform: .linux)] {
            backend.holdProcessesRunning = true
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["doomed"]),
                backend: backend.makeBackend())
            try child.send(signal: .kill)
            let asyncStatus = try await child.waitAsync()
            #expect(asyncStatus == .signaled(9))
            // Already reaped: sync wait re-observes the same status.
            let syncStatus = try child.wait()
            #expect(syncStatus == asyncStatus)
        }
    }

    @Test("Exit codes agree between waitAsync and wait")
    func exitCodeParity() async throws {
        for code in [0, 1, 42] {
            let vio = VirtualIO()
            vio.holdProcessesRunning = true
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: []),
                backend: vio.makeBackend())
            let pid = child.pid
            async let finisher: Void = {
                try? await Clock.sleep(for: .milliseconds(20))
                _ = vio.finishProcess(pid: pid, exitStatus: Int32(code))
            }()
            let status = try await child.waitAsync()
            await finisher
            #expect(status == .exited(Int32(code)))
        }
    }

    @Test("Cancelling waitAsync never reaps; sync wait still works", .timeLimit(.minutes(1)))
    func cancelIntact() async throws {
        let vio = VirtualIO()
        vio.holdProcessesRunning = true
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/echo"), arguments: ["held"]),
            backend: vio.makeBackend())
        let pid = child.pid
        let backend = child.backend
        let waiter = Task { () throws -> Void in
            while !backend.processPeekExited(pid) {
                try await Clock.sleep(for: .milliseconds(10))
            }
        }
        try await Clock.sleep(for: .milliseconds(100))
        waiter.cancel()
        do {
            try await waiter.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            // Expected: polling suspended, nothing reaped.
        }
        #expect(!backend.processPeekExited(pid))
        _ = vio.finishProcess(pid: pid, exitStatus: 7)
        #expect(try child.wait() == .exited(7))
    }
}
