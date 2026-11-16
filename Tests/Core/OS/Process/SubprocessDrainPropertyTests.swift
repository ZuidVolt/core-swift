import Core
import PropertyBased
import Synchronization
import Testing

/// Generative enforcement for the sync interleave drain and the async capture
/// fault contract, all on VirtualIO (hermetic, both platforms):
/// - arbitrary stdout+stderr payloads both arrive intact under chunkings
/// - `maxOutputBytes` truncation is exactly `prefix(cap)` per stream
/// - async capture fault boundary: EINTR retries transparently, every other
///   errno throws `.failedToReadFromSubprocess`
/// - `AsyncLineSequence` roundtrips arbitrary lines under chunkings
///
/// Deadlock shapes themselves stay in `SyncDrainTests` (host): VirtualIO pipe
/// writes are unbounded (the pipe branch never reports wouldBlock), so only
/// real pipe buffers can wedge a sequential drain.
@Suite("Subprocess drain properties")
struct SubprocessDrainPropertyTests {
    struct TwoStreamCase: Sendable, Equatable {
        let out: [UInt8]
        let err: [UInt8]
        let chunk: Int?
    }

    struct CapCase: Sendable, Equatable {
        let out: [UInt8]
        let err: [UInt8]
        let cap: Int
    }

    struct FaultCase: Sendable, Equatable {
        let payload: [UInt8]
        let errno: Int32
    }

    struct LinesCase: Sendable, Equatable {
        let lines: [String]
        let chunk: Int?
    }

    struct SplitterCase: Sendable, Equatable {
        let bytes: [UInt8]
        let chunk: Int?
    }

    struct StreamCase: Sendable, Equatable {
        let out: [String]
        let err: [String]
        let chunk: Int?
        let trailingNewline: Bool
    }

    struct CapLineCase: Sendable, Equatable {
        let length: Int
        let max: Int
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.TwoStreamCase {
    static func twoStream(
        sizeRange: ClosedRange<Int> = 0...8192
    ) -> Generator<SubprocessDrainPropertyTests.TwoStreamCase, Shrink.None<SubprocessDrainPropertyTests.TwoStreamCase>>
    {
        Generator { rng in
            let out = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let err = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let chunks: [Int?] = [nil, 1, 3, 7]
            let chunk = chunks[Int.random(in: 0..<chunks.count, using: &rng)]
            return SubprocessDrainPropertyTests.TwoStreamCase(out: out, err: err, chunk: chunk)
        }
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.CapCase {
    static func capped(
        sizeRange: ClosedRange<Int> = 0...8192
    ) -> Generator<SubprocessDrainPropertyTests.CapCase, Shrink.None<SubprocessDrainPropertyTests.CapCase>> {
        Generator { rng in
            let out = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let err = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let len = max(out.count, err.count)
            var choices = [0, 1, 7, 63, 64, 65, 1023, 1024, 4095, 4096, 8192, 1_000_000]
            choices.append(contentsOf: [max(0, len - 1), len, len + 1, Int.random(in: 0...9000, using: &rng)])
            let cap = choices[Int.random(in: 0..<choices.count, using: &rng)]
            return SubprocessDrainPropertyTests.CapCase(out: out, err: err, cap: cap)
        }
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.FaultCase {
    /// Fault errnos excluding the retry set: EINTR(4) is generated too, as
    /// the transparent-retry branch of the same boundary.
    static func faulted(
        sizeRange: ClosedRange<Int> = 0...4096
    ) -> Generator<SubprocessDrainPropertyTests.FaultCase, Shrink.None<SubprocessDrainPropertyTests.FaultCase>> {
        Generator { rng in
            let payload = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let errnos: [Int32] = [1, 2, 4, 5, 13, 22, 28, 32]
            let errno = errnos[Int.random(in: 0..<errnos.count, using: &rng)]
            return SubprocessDrainPropertyTests.FaultCase(payload: payload, errno: errno)
        }
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.SplitterCase {
    static func splitter(
        sizeRange: ClosedRange<Int> = 0...8192
    ) -> Generator<SubprocessDrainPropertyTests.SplitterCase, Shrink.None<SubprocessDrainPropertyTests.SplitterCase>>
    {
        Generator { rng in
            let bytes = Gen<[UInt8]>.ioBytes(sizeRange: sizeRange).run(using: &rng)
            let chunks: [Int?] = [nil, 1, 2, 3, 7, 64, 4096]
            let chunk = chunks[Int.random(in: 0..<chunks.count, using: &rng)]
            return SubprocessDrainPropertyTests.SplitterCase(bytes: bytes, chunk: chunk)
        }
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.CapLineCase {
    static func capLine() -> Generator<SubprocessDrainPropertyTests.CapLineCase, Shrink.None<SubprocessDrainPropertyTests.CapLineCase>>
    {
        Generator { rng in
            let length = Int.random(in: 0...3000, using: &rng)
            let maxes = [0, 1, 63, 64, 65, 1023, 1024, 4095, Int.random(in: 0...3000, using: &rng)]
            let max = maxes[Int.random(in: 0..<maxes.count, using: &rng)]
            return SubprocessDrainPropertyTests.CapLineCase(length: length, max: max)
        }
    }
}

extension Gen where Value == SubprocessDrainPropertyTests.StreamCase {
    static func stream(
        count: ClosedRange<Int> = 0...30
    ) -> Generator<SubprocessDrainPropertyTests.StreamCase, Shrink.None<SubprocessDrainPropertyTests.StreamCase>> {
        Generator { rng in
            let tokenGen = Gen<String>.argToken(length: 1...32)
            var out: [String] = []
            var err: [String] = []
            for _ in 0..<Int.random(in: count, using: &rng) {
                out.append(tokenGen.run(using: &rng))
            }
            for _ in 0..<Int.random(in: count, using: &rng) {
                err.append(tokenGen.run(using: &rng))
            }
            let chunks: [Int?] = [nil, 1, 3, 7]
            let chunk = chunks[Int.random(in: 0..<chunks.count, using: &rng)]
            return SubprocessDrainPropertyTests.StreamCase(
                out: out, err: err, chunk: chunk, trailingNewline: Bool.random(using: &rng))
        }
    }
}
extension Gen where Value == SubprocessDrainPropertyTests.LinesCase {
    static func lines(
        count: ClosedRange<Int> = 0...50
    ) -> Generator<SubprocessDrainPropertyTests.LinesCase, Shrink.None<SubprocessDrainPropertyTests.LinesCase>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let tokenGen = Gen<String>.argToken(length: 1...32)
            var lines: [String] = []
            for _ in 0..<n {
                lines.append(tokenGen.run(using: &rng))
            }
            let chunks: [Int?] = [nil, 1, 7]
            let chunk = chunks[Int.random(in: 0..<chunks.count, using: &rng)]
            return SubprocessDrainPropertyTests.LinesCase(lines: lines, chunk: chunk)
        }
    }
}

/// Handler-side short-write loop: under `maxChunkSize` a single write
/// returns short, so emit the whole payload like the builtins do.
/// Returns the bytes accepted; pipe writes are unbounded so a short count
/// means a fault was injected.
@discardableResult
private func writeAllBytes(_ bytes: [UInt8], to fd: Int32, on io: VirtualIO) -> Int {
    guard fd >= 0, !bytes.isEmpty else { return 0 }
    var offset = 0
    bytes.withUnsafeBytes { raw in
        let base = raw.baseAddress!
        while offset < bytes.count {
            let n = io.write(fd: fd, buf: base + offset, count: bytes.count - offset)
            guard n > 0 else { break }
            offset += n
        }
    }
    return offset
}

extension SubprocessDrainPropertyTests {
    @Test("Arbitrary stdout+stderr payloads both arrive intact under chunking")
    func interleaveCompleteness() async {
        await propertyCheck(input: Gen<TwoStreamCase>.twoStream()) { c in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = c.chunk
                vio.registerProcessHandler(path: "/bin/blob_probe") { io, _, _, _, stdoutFd, stderrFd in
                    writeAllBytes(c.out, to: stdoutFd, on: io)
                    writeAllBytes(c.err, to: stderrFd, on: io)
                    return 0
                }
                do {
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/blob_probe"),
                        backend: vio.makeBackend()
                    )
                    if result.standardOutput != c.out {
                        Issue.record(
                            "stdout mismatch on \(platform) (chunk \(String(describing: c.chunk))): got \(result.standardOutput.count) bytes, want \(c.out.count)")
                    }
                    if result.standardError != c.err {
                        Issue.record(
                            "stderr mismatch on \(platform) (chunk \(String(describing: c.chunk))): got \(result.standardError.count) bytes, want \(c.err.count)")
                    }
                    if result.status != .exited(0) {
                        Issue.record("expected exited(0) on \(platform), got \(result.status)")
                    }
                } catch {
                    Issue.record("interleave run threw on \(platform): \(error)")
                }
            }
        }
    }

    @Test("maxOutputBytes truncation is exactly prefix(cap) per stream")
    func capExactness() async {
        await propertyCheck(input: Gen<CapCase>.capped()) { c in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = 7
                vio.registerProcessHandler(path: "/bin/blob_probe") { io, _, _, _, stdoutFd, stderrFd in
                    writeAllBytes(c.out, to: stdoutFd, on: io)
                    writeAllBytes(c.err, to: stderrFd, on: io)
                    return 0
                }
                do {
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/blob_probe"),
                        maxOutputBytes: c.cap,
                        backend: vio.makeBackend()
                    )
                    if result.standardOutput != Array(c.out.prefix(c.cap)) {
                        Issue.record(
                            "stdout cap mismatch on \(platform) (cap \(c.cap)): got \(result.standardOutput.count) bytes")
                    }
                    if result.standardError != Array(c.err.prefix(c.cap)) {
                        Issue.record(
                            "stderr cap mismatch on \(platform) (cap \(c.cap)): got \(result.standardError.count) bytes")
                    }
                    if result.status != .exited(0) {
                        Issue.record("expected exited(0) on \(platform), got \(result.status)")
                    }
                } catch {
                    Issue.record("capped run threw on \(platform) (cap \(c.cap)): \(error)")
                }
            }
        }
    }

    @Test("Async capture retries EINTR and throws failedToRead on other errnos")
    func asyncFaultBoundary() async {
        await propertyCheck(input: Gen<FaultCase>.faulted()) { c in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                let backend = vio.makeBackend()
                do {
                    let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
                    if writeAllBytes(c.payload, to: pipe.writeEnd.rawFd, on: vio) != c.payload.count {
                        Issue.record("short pipe write on \(platform)")
                        continue
                    }
                    _ = backend.close(pipe.writeEnd.rawFd)
                    let readFd = pipe.readEnd.rawFd
                    vio.faultNextReadErrno = c.errno
                    do {
                        let got = try await BytesOutput().captureOutput(
                            fromFd: readFd, backend: backend, allocator: .system)
                        _ = backend.close(readFd)
                        if c.errno == 4 {
                            if got != c.payload {
                                Issue.record(
                                    "EINTR retry lost bytes on \(platform): got \(got.count), want \(c.payload.count)")
                            }
                        } else {
                            Issue.record(
                                "expected throw for errno \(c.errno) on \(platform), got \(got.count) bytes")
                        }
                    } catch let err as SubprocessError {
                        _ = backend.close(readFd)
                        if c.errno == 4 {
                            Issue.record("EINTR must retry on \(platform), threw \(err)")
                        } else if err.code != .failedToReadFromSubprocess {
                            Issue.record(
                                "wrong code for errno \(c.errno) on \(platform): \(err.code)")
                        }
                    } catch {
                        _ = backend.close(readFd)
                        Issue.record("wrong error type for errno \(c.errno) on \(platform): \(error)")
                    }
                } catch {
                    Issue.record("pipe setup threw on \(platform): \(error)")
                }
            }
        }
    }

    @Test("AsyncLineSequence roundtrips arbitrary lines under chunking")
    func linesRoundtrip() async {        await propertyCheck(input: Gen<LinesCase>.lines()) { c in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = c.chunk
                let backend = vio.makeBackend()
                do {
                    let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
                    let text = c.lines.joined(separator: "\n") + (c.lines.isEmpty ? "" : "\n")
                    let bytes = Array(text.utf8)
                    if writeAllBytes(bytes, to: pipe.writeEnd.rawFd, on: vio) != bytes.count {
                        Issue.record("short pipe write on \(platform)")
                        continue
                    }
                    _ = backend.close(pipe.writeEnd.rawFd)
                    let seq = AsyncLineSequence(owningFd: pipe.readEnd.rawFd, backend: backend)
                    var got: [String] = []
                    do {
                        for try await line in seq {
                            got.append(line)
                        }
                    } catch {
                        Issue.record("lines iteration threw on \(platform): \(error)")
                        continue
                    }
                    if got != c.lines {
                        Issue.record(
                            "lines mismatch on \(platform) (chunk \(String(describing: c.chunk))): got \(got.count) lines, want \(c.lines.count)")
                    }
                } catch {
                    Issue.record("pipe setup threw on \(platform): \(error)")
                }
            }
        }
    }

    @Test("AsyncLineSequence surfaces mid-stream faults instead of truncating")
    func linesFaultThrows() async throws {
        // Deterministic twin of asyncFaultBoundary for the lines path:
        // a faulted read must throw, never read as clean EOF (F23's
        // silent-truncate shape lives one branch over in
        // SubprocessOutputSequence, which documents it).
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            let backend = vio.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
            vio.faultNextReadErrno = 5
            let seq = AsyncLineSequence(owningFd: pipe.readEnd.rawFd, backend: backend)
            do {
                for try await _ in seq {}
                Issue.record("lines iteration must throw on a faulted read on \(platform)")
            } catch {
                // Expected: the faulted read surfaces instead of clean EOF.
            }
        }
    }

    @Test("SyncLineSplitter matches the byte model under chunkings")
    func splitterModel() async {
        await propertyCheck(input: Gen<SplitterCase>.splitter()) { c in
            var splitter = SyncLineSplitter()
            var got: [String] = []
            do {
                var off = 0
                let size = c.chunk ?? c.bytes.count
                while off < c.bytes.count {
                    let end = min(off + size, c.bytes.count)
                    let fresh: [String] = try c.bytes[off..<end].withUnsafeBytes { raw in
                        try splitter.append(raw, maxLineLength: 1_000_000)
                    }
                    got.append(contentsOf: fresh)
                    off = end
                }
                let tail = splitter.finish()
                let (wantLines, wantTail) = modelSplitLines(c.bytes)
                if got != wantLines {
                    Issue.record("lines mismatch (chunk \(String(describing: c.chunk))): got \(got.count), want \(wantLines.count)")
                }
                if tail != wantTail {
                    Issue.record("tail mismatch (chunk \(String(describing: c.chunk))): got \(String(describing: tail)), want \(String(describing: wantTail))")
                }
                // Splitter is single-use per stream: second finish is nil.
                if splitter.finish() != nil {
                    Issue.record("second finish must be nil")
                }
            } catch {
                Issue.record("splitter threw on plain bytes: \(error)")
            }
        }
    }

    @Test("SyncLineSplitter throws noSpace past the cap, accepts at it")
    func splitterCap() async {
        await propertyCheck(input: Gen<CapLineCase>.capLine()) { c in
            // Newline-free payloads: the whole payload is one unterminated line.
            let bytes = [UInt8](repeating: 65, count: c.length)
            var splitter = SyncLineSplitter()
            do {
                let lines: [String] = try bytes.withUnsafeBytes { raw in
                    try splitter.append(raw, maxLineLength: c.max)
                }
                if c.length > c.max {
                    Issue.record("length \(c.length) past cap \(c.max) must throw")
                }
                if !lines.isEmpty {
                    Issue.record("newline-free payload must emit no lines")
                }
                let tail = splitter.finish()
                let want = c.length == 0 ? nil : String(repeating: "A", count: c.length)
                if tail != want {
                    Issue.record("tail mismatch at length \(c.length)")
                }
            } catch let err as IO.Error {
                if c.length <= c.max {
                    Issue.record("length \(c.length) within cap \(c.max) must not throw, got \(err)")
                } else if err != .noSpace {
                    Issue.record("over-cap must throw noSpace, got \(err)")
                }
            } catch {
                Issue.record("wrong error type: \(error)")
            }
        }
    }

    @Test("SyncLineSplitter delimiter edge cases")
    func splitterEdges() throws {
        func run(_ bytes: [UInt8]) throws -> ([String], String?) {
            var splitter = SyncLineSplitter()
            let lines: [String] = try bytes.withUnsafeBytes { raw in
                try splitter.append(raw, maxLineLength: 1_000_000)
            }
            return (lines, splitter.finish())
        }
        // CRLF pair, lone newline (empty line), no trailing newline,
        // CR-only line, mid-line CR preserved.
        #expect(try run(Array("a\r\nb\r\n".utf8)) == (["a", "b"], nil))
        #expect(try run(Array("\n".utf8)) == ([""], nil))
        #expect(try run(Array("abc".utf8)) == ([], "abc"))
        #expect(try run(Array("\r\n".utf8)) == ([""], nil))
        #expect(try run(Array("a\rb\n".utf8)) == (["a\rb"], nil))
        #expect(try run([]) == ([], nil))
        // Over-cap line throws even when its newline has arrived.
        var splitter = SyncLineSplitter()
        do {
            _ = try Array("aaa\n".utf8).withUnsafeBytes { raw in
                try splitter.append(raw, maxLineLength: 2)
            }
            Issue.record("3-char line past cap 2 must throw")
        } catch let err as IO.Error {
            #expect(err == .noSpace)
        }
    }

    @Test("Streaming delivers both streams line-exact under chunkings")
    func streamingInterleave() async {
        await propertyCheck(input: Gen<StreamCase>.stream()) { c in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = c.chunk
                vio.registerProcessHandler(path: "/bin/lines_probe") { io, _, _, _, stdoutFd, stderrFd in
                    let outText = c.out.joined(separator: "\n") + (c.out.isEmpty ? "" : (c.trailingNewline ? "\n" : ""))
                    let errText = c.err.joined(separator: "\n") + (c.err.isEmpty ? "" : (c.trailingNewline ? "\n" : ""))
                    writeAllBytes(Array(outText.utf8), to: stdoutFd, on: io)
                    writeAllBytes(Array(errText.utf8), to: stderrFd, on: io)
                    return 0
                }
                var gotOut: [String] = []
                var gotErr: [String] = []
                do {
                    let result = try Subprocess.runSyncStreaming(
                        Configuration(executable: .at("/bin/lines_probe")),
                        backend: vio.makeBackend(),
                        onOutputLine: { gotOut.append($0) },
                        onErrorLine: { gotErr.append($0) }
                    )
                    if result.status != .exited(0) {
                        Issue.record("expected exited(0) on \(platform), got \(result.status)")
                    }
                    if gotOut != c.out {
                        Issue.record("stdout lines mismatch on \(platform) (chunk \(String(describing: c.chunk))): got \(gotOut.count), want \(c.out.count)")
                    }
                    if gotErr != c.err {
                        Issue.record("stderr lines mismatch on \(platform) (chunk \(String(describing: c.chunk))): got \(gotErr.count), want \(c.err.count)")
                    }
                } catch {
                    Issue.record("streaming run threw on \(platform): \(error)")
                }
            }
        }
    }

    @Test("Streaming cancel tears down and throws interrupted")
    func streamingCancel() throws {
        // maxChunkSize 1 forces one byte per drain pass, so cancellation
        // after exactly 5 lines is deterministic: each pass completes at
        // most one line, and the next pass-top check throws.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.maxChunkSize = 1
            let lines = (0..<50).map { "line-\($0)-padding-data" }
            vio.registerProcessHandler(path: "/bin/lines_probe") { io, _, _, _, stdoutFd, _ in
                writeAllBytes(Array(lines.joined(separator: "\n").utf8), to: stdoutFd, on: io)
                return 0
            }
            var seen = 0
            do {
                _ = try Subprocess.runSyncStreaming(
                    Configuration(executable: .at("/bin/lines_probe")),
                    backend: vio.makeBackend(),
                    isCancelled: { seen >= 5 },
                    onOutputLine: { _ in seen += 1 },
                    onErrorLine: { _ in }
                )
                Issue.record("cancel must throw on \(platform)")
            } catch {
                #expect(error == .interrupted, "cancel must surface interrupted on \(platform), got \(error)")
            }
            #expect(seen == 5, "expected exactly 5 lines before cancel on \(platform), got \(seen)")
            #expect(vio.processes.isEmpty, "torn-down child must be reaped on \(platform)")
        }
    }

    @Test("Streaming over-long line throws noSpace with no wedged child")
    func streamingLineCap() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.registerProcessHandler(path: "/bin/blob_probe") { io, _, _, _, stdoutFd, _ in
                writeAllBytes([UInt8](repeating: 65, count: 100_000), to: stdoutFd, on: io)
                return 0
            }
            var delivered = 0
            do {
                _ = try Subprocess.runSyncStreaming(
                    Configuration(executable: .at("/bin/blob_probe")),
                    maxLineLength: 1024,
                    backend: vio.makeBackend(),
                    onOutputLine: { _ in delivered += 1 },
                    onErrorLine: { _ in }
                )
                Issue.record("over-long line must throw on \(platform)")
            } catch {
                #expect(error == .noSpace, "expected noSpace on \(platform), got \(error)")
            }
            #expect(delivered == 0, "no partial line may leak on \(platform)")
            #expect(vio.processes.isEmpty, "over-cap child must be torn down on \(platform)")
        }
    }

    @Test("Streaming cancel on a live child kills and reaps")
    func streamingCancelLive() throws {
        // The exited-child cancel test cannot distinguish teardown from the
        // deinit backstop (VirtualIO reaps exited children synchronously
        // either way). A held child trapping SIGTERM can only be cleared by
        // the kill rung: deinit's SIGTERM is ignored, so without the unwind
        // teardown the entry — the zombie — would remain.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            do {
                _ = try Subprocess.runSyncStreaming(
                    Configuration(executable: .at("/bin/sleeper")),
                    backend: vio.makeBackend(),
                    isCancelled: { true },
                    onOutputLine: { _ in },
                    onErrorLine: { _ in }
                )
                Issue.record("cancel must throw on \(platform)")
            } catch {
                #expect(error == .interrupted, "expected interrupted on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "live child must be killed and reaped on \(platform)")
        }
    }

    @Test("runSync drain failure tears down and reaps")
    func syncDrainErrorUnwinds() throws {
        // The pre-fix shape propagated the drain error past teardown and
        // wait, leaving the child to the deinit backstop (SIGTERM + one
        // WNOHANG) — a zombie whenever the child outlives that race, e.g.
        // trapped SIGTERM on a held child. The unwind guarantees kill+reap.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            vio.faultNextReadErrno = 5  // EIO mid-drain
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/sleeper")),
                    backend: vio.makeBackend()
                )
                Issue.record("drain fault must throw on \(platform)")
            } catch {
                #expect(error == .ioFailure, "expected ioFailure on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "failed drain must not leak the child on \(platform)")
        }
    }

    @Test("runSync bounded drain failure tears down and reaps")
    func syncBoundedDrainErrorUnwinds() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            vio.faultNextReadErrno = 5  // EIO mid-drain
            var out = InlineByteBuffer<64>()
            var err = InlineByteBuffer<64>()
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/sleeper")),
                    stdoutBuffer: &out,
                    stderrBuffer: &err,
                    backend: vio.makeBackend()
                )
                Issue.record("bounded drain fault must throw on \(platform)")
            } catch {
                #expect(error == .ioFailure, "expected ioFailure on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "failed bounded drain must not leak on \(platform)")
        }
    }

    @Test("Streaming works with VirtualIO staged stdin")
    func streamingStagedStdin() throws {
        // The host-only stdin precondition exists precisely to preserve
        // this: VirtualIO pre-stages stdin, so no writer is needed and
        // nothing wedges.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.registerStdin(Array("staged input bytes".utf8), forPath: "/bin/cat")
            var lines: [String] = []
            let result = try Subprocess.runSyncStreaming(
                Configuration(executable: .at("/bin/cat")),
                stdin: .pipe,
                backend: vio.makeBackend(),
                onOutputLine: { lines.append($0) },
                onErrorLine: { _ in }
            )
            #expect(result.status == .exited(0))
            #expect(lines == ["staged input bytes"], "got \(lines) on \(platform)")
        }
    }

    @Test("runSync past deadline throws timedOut and reaps")
    func syncDeadlineFires() throws {
        // Past deadline: no sleeps needed, fully deterministic. The unwind
        // kills (held + trapped TERM needs SIGKILL) and reaps.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/sleeper")),
                    backend: vio.makeBackend(),
                    deadline: Instant.now() - .seconds(1)
                )
                Issue.record("past deadline must throw on \(platform)")
            } catch {
                #expect(error == .timedOut, "expected timedOut on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "timed-out child must be reaped on \(platform)")
        }
    }

    @Test("runSync bounded past deadline throws timedOut and reaps")
    func syncBoundedDeadlineFires() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var out = InlineByteBuffer<64>()
            var err = InlineByteBuffer<64>()
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/sleeper")),
                    stdoutBuffer: &out,
                    stderrBuffer: &err,
                    backend: vio.makeBackend(),
                    deadline: Instant.now() - .seconds(1)
                )
                Issue.record("past deadline must throw on \(platform)")
            } catch {
                #expect(error == .timedOut, "expected timedOut on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "timed-out child must be reaped on \(platform)")
        }
    }

    @Test("runSync isCancelled aborts promptly and reaps")
    func syncCancelAborts() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/sleeper")),
                    backend: vio.makeBackend(),
                    isCancelled: { true }
                )
                Issue.record("cancelled run must throw on \(platform)")
            } catch {
                #expect(error == .interrupted, "expected interrupted on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "cancelled child must be reaped on \(platform)")
        }
    }

    @Test("OwnedArgs runSync honors past deadline and reaps")
    func ownedArgsDeadlineFires() throws {
        // The OwnedArgs overloads accept deadline/isCancelled; this pins
        // the passthrough (the config funnel is covered by syncDeadlineFires).
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var arena = Arena(capacity: 64 * 1_024)
            let args = OwnedArgs(in: &arena)
            let env = OwnedEnv(in: &arena)
            do {
                _ = try Subprocess.runSync(
                    executable: .at("/bin/sleeper"),
                    arguments: args,
                    environment: env,
                    backend: vio.makeBackend(),
                    deadline: Instant.now() - .seconds(1)
                )
                Issue.record("past deadline must throw on \(platform)")
            } catch {
                #expect(error == .timedOut, "expected timedOut on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "timed-out child must be reaped on \(platform)")
        }
    }

    @Test("OwnedArgs runSync honors cancel and reaps")
    func ownedArgsCancelAborts() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var arena = Arena(capacity: 64 * 1_024)
            let args = OwnedArgs(in: &arena)
            let env = OwnedEnv(in: &arena)
            do {
                _ = try Subprocess.runSync(
                    executable: .at("/bin/sleeper"),
                    arguments: args,
                    environment: env,
                    backend: vio.makeBackend(),
                    isCancelled: { true }
                )
                Issue.record("cancelled run must throw on \(platform)")
            } catch {
                #expect(error == .interrupted, "expected interrupted on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "cancelled child must be reaped on \(platform)")
        }
    }

    @Test("Streaming delivers lines live before child exit")
    func streamingDeliversLive() throws {
        // Liveness lock: the handler writes one line, then the held child
        // parks with pipes open (no EOF possible). The backstop witnesses at
        // 500ms — child still alive — so a delivered line proves live
        // per-pass delivery. A buffer-until-EOF implementation delivers
        // nothing and fails the witness. Mutex boxes: the witness runs on a
        // Task while the drain owns the test thread.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.registerProcessHandler(path: "/bin/trickle") { io, _, _, _, stdoutFd, _ in
                writeText("live-line\n", to: stdoutFd, on: io)
                return 0
            }
            let seen = Mutex<[String]>([])
            let witness = Mutex<(lines: [String], childAlive: Bool)?>(nil)
            let _ = Task {
                try? await Task.sleep(for: .milliseconds(500))
                witness.withLock {
                    $0 = (seen.withLock { Array($0) }, !vio.processes.isEmpty)
                }
                if let pid = vio.processes.keys.first {
                    _ = vio.finishProcess(pid: pid, exitStatus: 0)
                }
            }
            let result = try Subprocess.runSyncStreaming(
                Configuration(executable: .at("/bin/trickle")),
                backend: vio.makeBackend(),
                onOutputLine: { line in seen.withLock { $0.append(line) } },
                onErrorLine: { _ in }
            )
            #expect(result.status == .exited(0))
            let w = witness.withLock { $0 }
            #expect(w?.lines == ["live-line"], "line must arrive while the child is alive on \(platform), got \(String(describing: w))")
            #expect(w?.childAlive == true, "child must still be held at the witness on \(platform)")
            #expect(seen.withLock { $0 } == ["live-line"])
            #expect(vio.processes.isEmpty, "finished child must be reaped on \(platform)")
        }
    }

    @Test("Streaming flushes a trailing partial line at EOF")
    func streamingTailFlush() throws {
        // No test pinned SyncLineSplitter.finish() through the drain: a
        // newline-less tail must still be delivered exactly once.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.registerProcessHandler(path: "/bin/notrail") { io, _, _, _, stdoutFd, _ in
                writeText("unterminated", to: stdoutFd, on: io)
                return 0
            }
            var seen: [String] = []
            let result = try Subprocess.runSyncStreaming(
                Configuration(executable: .at("/bin/notrail")),
                backend: vio.makeBackend(),
                onOutputLine: { seen.append($0) },
                onErrorLine: { _ in }
            )
            #expect(result.status == .exited(0))
            #expect(seen == ["unterminated"], "tail must flush on \(platform), got \(seen)")
            #expect(vio.processes.isEmpty)
        }
    }

    @Test("runSyncStreaming past deadline throws timedOut and reaps")
    func streamingDeadlineFires() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            do {
                _ = try Subprocess.runSyncStreaming(
                    Configuration(executable: .at("/bin/sleeper")),
                    backend: vio.makeBackend(),
                    deadline: Instant.now() - .seconds(1),
                    onOutputLine: { _ in },
                    onErrorLine: { _ in }
                )
                Issue.record("past deadline must throw on \(platform)")
            } catch {
                #expect(error == .timedOut, "expected timedOut on \(platform), got \(error)")
            }
            #expect(vio.processes.isEmpty, "timed-out stream must be reaped on \(platform)")
        }
    }

    @Test("Future deadline does not disturb a normal run")
    func futureDeadlinePassesThrough() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                Configuration(executable: .at("/bin/echo"), arguments: ["ok"]),
                backend: vio.makeBackend(),
                deadline: Instant.now() + .seconds(60)
            )
            #expect(result.status == .exited(0))
            #expect(result.utf8Output == "ok\n")
        }
    }

    @Test("Expired deadline throws before any drain on an exited child")
    func expiredDeadlineFiresImmediately() throws {
        // Hang-free twin of syncDeadlineFires: the child is already dead,
        // so even without the check nothing could block. Pins the check
        // itself (first pass, before any read), not just the unwind.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                    backend: vio.makeBackend(),
                    deadline: Instant.now() - .seconds(1)
                )
                Issue.record("expired deadline must throw on \(platform)")
            } catch {
                #expect(error == .timedOut, "expected timedOut on \(platform), got \(error)")
            }
        }
    }

    @Test("Cancelled flag throws before any drain on an exited child")
    func cancelledFlagFiresImmediately() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            do {
                _ = try Subprocess.runSync(
                    Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                    backend: vio.makeBackend(),
                    isCancelled: { true }
                )
                Issue.record("cancelled run must throw on \(platform)")
            } catch {
                #expect(error == .interrupted, "expected interrupted on \(platform), got \(error)")
            }
        }
    }
}
/// Byte-exact model for SyncLineSplitter: LF splits, one trailing CR
/// stripped, trailing partial (or nothing) as the tail.
private func modelSplitLines(_ bytes: [UInt8]) -> (lines: [String], tail: String?) {
    func strip(_ b: [UInt8]) -> String {
        var x = b
        if x.last == 13 { x.removeLast() }
        return String(decoding: x, as: UTF8.self)
    }
    var lines: [String] = []
    var current: [UInt8] = []
    for byte in bytes {
        if byte == 10 {
            lines.append(strip(current))
            current.removeAll(keepingCapacity: true)
        } else {
            current.append(byte)
        }
    }
    return (lines, current.isEmpty ? nil : strip(current))
}
