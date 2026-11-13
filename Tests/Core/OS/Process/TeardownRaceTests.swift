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
}
