import Core
import PropertyBased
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
}
