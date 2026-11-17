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

    @Test("Cancellation unblocks capture on grandchild-held pipes", .timeLimit(.minutes(3)))
    func cancelUnblocksHeldCapture() async throws {
        // The main child exits in ~0.1s; a grandchild holds the pipes open
        // for 60s. Pre-fix this wedged: blocking reads ignore cancellation
        // and nothing EOFs the pipes. Post-fix the reactor wait (host) is
        // cancellable, so teardown unwinds promptly.
        //
        // Calibration (same rationale as DeadlineReadTests.timingBounds):
        // the bound scales from live measurements so loaded runners
        // degrade instead of going red. The calibration mirrors the
        // measured window's shape (spawn + reap + the same 500ms sleep)
        // so spawn cost under load is priced in, not just sleep cost.
        // No-load behavior is identical (15s floor).
        let c0 = Instant.now()
        _ = try? await Subprocess.run(executable: .at("/bin/true"), output: .discarded, error: .discarded) { _ in }
        try? await Task.sleep(for: .milliseconds(500))
        let cal = c0.elapsed()
        func generousBound() -> Duration {
            max(.seconds(15), cal * 3 + .seconds(5))
        }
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
        #expect(Instant.now().durationSince(start) < generousBound())
    }

    @Test("Async capture survives sustained wouldBlock and EINTR retries", .timeLimit(.minutes(1)))
    func sustainedRetrySurvives() async throws {
        // Closes the one-shot gap: faultNextReadErrno fires once, so it
        // cannot prove the retry LOOP. faultRepeatedRead faults the next
        // N reads then auto-expires — N sleeps, then data, then EOF, with
        // no hang risk and no task juggling. readCount proves the loop
        // ran: 5 faults + data + EOF reads.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            for errno in [VirtualIO(platform: platform).wouldBlockErrno, 4] {
                let vio = VirtualIO(platform: platform)
                let backend = vio.makeBackend()
                let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
                let payload: [UInt8] = Array("hello\nworld\n".utf8)
                let n = payload.withUnsafeBytes { raw in
                    backend.write(pipe.writeEnd.rawFd, raw.baseAddress, payload.count)
                }
                #expect(n == payload.count)
                _ = backend.close(pipe.writeEnd.rawFd)
                vio.faultRepeatedRead = (errno: errno, remaining: 5)
                let before = vio.readCount
                let got = try await BytesOutput().captureOutput(
                    fromFd: pipe.readEnd.rawFd, backend: backend, allocator: .system)
                _ = backend.close(pipe.readEnd.rawFd)
                #expect(got == payload)
                #expect(vio.readCount - before >= 6)
            }
        }
    }

    @Test("Cancelled capture throws interrupted instead of returning partial", .timeLimit(.minutes(1)))
    func cancelledCaptureThrows() async throws {
        // Pins the throw-semantic against a future partial-return change:
        // bytes already staged are dropped when the wait is cancelled.
        // (Upstream returns partial here; revisit only if Perch/Vigil ask.)
        let vio = VirtualIO(platform: .linux)
        let backend = vio.makeBackend()
        let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
        let payload: [UInt8] = Array("partial-data".utf8)
        let n = payload.withUnsafeBytes { raw in
            backend.write(pipe.writeEnd.rawFd, raw.baseAddress, payload.count)
        }
        #expect(n == payload.count)
        // Write end stays open: the reader consumes the payload, then parks
        // in waitForRead with no EOF coming — cancel lands mid-wait.
        let t = Task {
            try await BytesOutput().captureOutput(
                fromFd: pipe.readEnd.rawFd, backend: backend, allocator: .system)
        }
        try? await Task.sleep(for: .milliseconds(200))
        t.cancel()
        do {
            _ = try await t.value
            Issue.record("cancelled capture must throw, not return partial")
        } catch let error as IO.Error {
            #expect(error == .interrupted, "expected interrupted, got \(error)")
        }
        _ = backend.close(pipe.readEnd.rawFd)
        _ = backend.close(pipe.writeEnd.rawFd)
    }
}
