import Core
import Testing

/// Regression tests for the concurrent sync drain: stdout-first sequential
/// draining deadlocks when the child fills stderr past the pipe buffer while
/// stdout stays open-but-silent (the ffmpeg shape). Both streams drain in one
/// loop now; either side stops at its cap or EOF.
@Suite("Sync drain interleaving")
struct SyncDrainTests {
    @Test("Stderr flood with silent stdout completes with intact output", .timeLimit(.minutes(1)))
    func stderrFloodDoesNotDeadlock() throws {
        let start = Instant.now()
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "for i in $(seq 1 30000); do echo $i >&2; done; sleep 2"],
            maxOutputBytes: 1_000_000
        )
        let elapsed = Instant.now().durationSince(start)
        let expected = (1...30000).map { "\($0)\n" }.joined()
        #expect(expected == String(decoding: result.standardError, as: UTF8.self))
        #expect(result.standardOutput.isEmpty)
        #expect(elapsed < .seconds(20), "drain wedged (took \(elapsed))")
    }

    @Test("Grandchild-held pipes wait for true EOF", .timeLimit(.minutes(1)))
    func grandchildHoldWaitsForEOF() throws {
        // Contract lock for wait-for-true-EOF (Step 0a): the child exits
        // immediately but a grandchild holds the pipes ~2s. A future
        // cancel-on-child-exit change must update this test deliberately.
        let start = Instant.now()
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "(sleep 2 &) ; exec sleep 0.1"]
        )
        let elapsed = Instant.now().durationSince(start)
        #expect(result.status == .exited(0))
        #expect(elapsed >= .seconds(1), "returned before the grandchild released the pipes (\(elapsed))")
        #expect(elapsed < .seconds(20), "drain wedged (took \(elapsed))")
    }

    @Test("maxOutputBytes caps each stream exactly", .timeLimit(.minutes(1)))
    func maxOutputBytesCapsExactly() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "for i in $(seq 1 30000); do echo $i >&2; done"],
            maxOutputBytes: 1024
        )
        #expect(result.standardError.count == 1024)
        #expect(result.standardOutput.isEmpty)
    }

    @Test("Bounded buffers under stderr flood complete with exact truncation", .timeLimit(.minutes(1)))
    func boundedFloodDoesNotHang() throws {
        // Bounded twin of stderrFloodDoesNotDeadlock: 64-byte stack buffers
        // against a 5k-line flood. The pre-interleave drain wedged here the
        // same way (full stderr pipe, silent stdout); the shared drainOnceSync
        // primitive keeps both loops identical by construction.
        // Host-only by necessity: VirtualIO pipe writes are unbounded
        // (VirtualIO.swift pipe branch never reports wouldBlock), so only
        // real pipe buffers can wedge a sequential drain.
        var out = InlineByteBuffer<64>()
        var err = InlineByteBuffer<64>()
        let start = Instant.now()
        let (_, status) = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "for i in $(seq 1 5000); do echo $i >&2; done"],
            stdoutBuffer: &out,
            stderrBuffer: &err
        )
        let elapsed = Instant.now().durationSince(start)
        #expect(status == .exited(0))
        #expect(out.count == 0)
        #expect(err.count == 64)
        #expect(elapsed < .seconds(20), "bounded drain wedged (took \(elapsed))")
    }
}
