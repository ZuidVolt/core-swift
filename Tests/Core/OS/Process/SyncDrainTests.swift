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

    @Test("Streaming delivers both streams live with exact counts", .timeLimit(.minutes(1)))
    func streamingFloodCounts() throws {
        // Streaming twin of stderrFloodDoesNotDeadlock: 30k lines per
        // stream through the callbacks. Same wedge shape, sink swapped
        // from staging arrays to per-line delivery.
        var outCount = 0
        var errCount = 0
        var first: [String] = []
        let start = Instant.now()
        let result = try Subprocess.runSyncStreaming(
            executable: .at("/bin/sh"),
            arguments: ["-c", "for i in $(seq 1 30000); do echo $i; echo $i >&2; done"],
            onOutputLine: { line in
                outCount += 1
                if first.count < 3 { first.append(line) }
            },
            onErrorLine: { _ in errCount += 1 }
        )
        let elapsed = Instant.now().durationSince(start)
        #expect(result.status == .exited(0))
        #expect(outCount == 30000)
        #expect(errCount == 30000)
        #expect(first == ["1", "2", "3"])
        #expect(elapsed < .seconds(30), "streaming drain wedged (took \(elapsed))")
    }

    @Test("Streaming waits for true EOF on grandchild-held pipes", .timeLimit(.minutes(1)))
    func streamingGrandchildHoldWaitsForEOF() throws {
        // Streaming contract lock for wait-for-true-EOF: one line now, the
        // pipe held ~2s by a grandchild. A future cancel-on-child-exit
        // change must update this test deliberately.
        var lines: [String] = []
        let start = Instant.now()
        let result = try Subprocess.runSyncStreaming(
            executable: .at("/bin/sh"),
            arguments: ["-c", "(sleep 2 &) ; echo hi ; exec sleep 0.1"],
            onOutputLine: { lines.append($0) },
            onErrorLine: { _ in }
        )
        let elapsed = Instant.now().durationSince(start)
        #expect(result.status == .exited(0))
        #expect(lines == ["hi"])
        #expect(elapsed >= .seconds(1), "returned before the grandchild released the pipes (\(elapsed))")
        #expect(elapsed < .seconds(20), "streaming wedged (took \(elapsed))")
    }

    @Test("Streaming rejects piped stdin on host instead of wedging", .timeLimit(.minutes(1)))
    func streamingPipedStdinRejected() throws {
        // A piped stdin is never written nor closed during a sync drain, so
        // a child reading stdin would block forever. Fail fast on host
        // backends. VirtualIO pre-staged stdin still works
        // (see streamingStagedStdin).
        do {
            _ = try Subprocess.runSyncStreaming(
                Configuration(executable: .at("/bin/cat")),
                stdin: .pipe,
                onOutputLine: { _ in },
                onErrorLine: { _ in }
            )
            Issue.record("piped stdin must throw invalidArgument")
        } catch {
            #expect(error == .invalidArgument)
        }
    }

    @Test("runSync rejects piped stdin on host instead of wedging", .timeLimit(.minutes(1)))
    func syncPipedStdinRejected() throws {
        // Same rule as streaming: nobody writes a host stdin pipe during a
        // sync drain. VirtualIO staged stdin keeps working (see the
        // staged-stdin tests in ProcessTests).
        do {
            _ = try Subprocess.runSync(
                Configuration(executable: .at("/bin/cat")),
                stdin: .pipe
            )
            Issue.record("piped stdin must throw invalidArgument")
        } catch {
            #expect(error == .invalidArgument)
        }
    }

    @Test("runSync deadline prompts on a live host child", .timeLimit(.minutes(1)))
    func syncDeadlineHostPrompt() throws {
        // Wall-clock twin of the VirtualIO deadline tests: a 1s deadline on
        // a 30s sleep must unwind promptly (kill + reap + throw), not wait
        // out the child.
        let start = Instant.now()
        do {
            _ = try Subprocess.runSync(
                Configuration(executable: .at("/bin/sleep"), arguments: ["30"]),
                deadline: Instant.now() + .seconds(1)
            )
            Issue.record("deadline must throw")
        } catch {
            #expect(error == .timedOut, "got \(error)")
        }
        #expect(Instant.now().durationSince(start) < .seconds(15), "deadline unwind wedged")
    }
}
