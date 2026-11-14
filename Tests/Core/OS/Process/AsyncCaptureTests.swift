import Core
import Testing

/// Async capture follows the backend: host fds wait on the shared reactor,
/// VirtualIO fds poll-sleep instead of touching it. Mid-stream errors throw
/// instead of truncating silently.
@Suite("Async capture backend behavior")
struct AsyncCaptureTests {
    @Test("Mid-stream error throws instead of truncating", .timeLimit(.minutes(1)))
    func midStreamErrorThrows() async throws {
        let vio = VirtualIO(platform: .linux)
        let backend = vio.makeBackend()
        let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
        let readFd = pipe.readEnd.rawFd
        vio.faultNextReadErrno = 5
        do {
            _ = try await BytesOutput().captureOutput(fromFd: readFd, backend: backend, allocator: .system)
            Issue.record("capture must throw on a mid-stream read failure, not truncate")
        } catch let err as SubprocessError {
            #expect(err.code == .failedToReadFromSubprocess)
        }
    }

    @Test("Cancellation unblocks capture on grandchild-held pipes", .timeLimit(.minutes(1)))
    func cancelUnblocksHeldCapture() async throws {
        // The main child exits in ~0.1s; a grandchild holds the pipes open
        // for 60s. Pre-fix this wedged: blocking reads ignore cancellation
        // and nothing EOFs the pipes. Post-fix the reactor wait (host) is
        // cancellable, so teardown unwinds promptly.
        let start = Instant.now()
        let t = Task {
            try await Subprocess.run(
                executable: .at("/bin/sh"),
                arguments: ["-c", "(sleep 60 &) ; exec sleep 0.1"],
                output: .string,
                error: .string
            ) { _ in
                try await Task.sleep(for: .seconds(60))
            }
        }
        try? await Task.sleep(for: .milliseconds(500))
        t.cancel()
        do {
            _ = try await t.value
            Issue.record("expected cancellation to propagate")
        } catch {
            // Any throw means the run unwound instead of hanging.
        }
        #expect(Instant.now().durationSince(start) < .seconds(15))
    }
}
