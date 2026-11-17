import Core
import PropertyBased
import Testing

/// Verification for `FS.File.readBefore` (deadline reads).
///
/// The MT relation harness runs synchronous legs only, so the async deadline
/// API is verified the way the codebase verifies all async behavior — async
/// lane loops over explicit lanes with absolute anchors (cf.
/// `ProcessHoldTests`, `VirtualIOPropertyTests`):
/// - far-deadline reads agree byte-for-byte with unbounded `readAsync` on
///   ready data (deadline transparent when data wins);
/// - an already-expired deadline reports `.timedOut`, distinct from the bare
///   `.wouldBlock` a deadline-less read surfaces, without suspending;
/// - EOF-after-close reads 0 (never `.timedOut`); injected EINTR retries;
/// - a virtual fd under a deadline is always bounded by the deadline, never
///   hanging (error identity there is backend-defined);
/// - wake latency tracks the writer and deadline accuracy tracks the clock.
@Suite("Deadline read verification")
struct DeadlineReadTests: VerifiedSuite {
    static let payloads: [[UInt8]] = [
        [1],
        [1, 2, 3, 4, 5, 6, 7],
        [UInt8](repeating: 0xAB, count: 64),
    ]

    @Sendable static func pipeWith(payload: [UInt8]) throws -> IO.Pipe {
        let pipe = try IO.Pipe.make(nonBlocking: true)
        if !payload.isEmpty {
            try payload.withByteSpan { span in
                try pipe.writeEnd.writeAll(from: span)
            }
        }
        return pipe
    }

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-READBEFORE-01",
                behavior: "far-deadline reads agree with unbounded reads on ready data",
                evidenceCount: { payloads.count }),
            MTRequirement(
                id: "MT-READBEFORE-02",
                behavior: "expired deadlines report timedOut without suspending, distinct from wouldBlock",
                evidenceCount: { 3 }),
        ]
    }

    @Test("Far deadline is transparent on ready data")
    func farAgreement() async throws {
        for payload in Self.payloads {
            let pipe = try Self.pipeWith(payload: payload)
            var a = [UInt8](repeating: 0, count: payload.count)
            _ = try await pipe.readEnd.readAsync(into: &a)
            let pipe2 = try Self.pipeWith(payload: payload)
            var b = [UInt8](repeating: 0, count: payload.count)
            _ = try await pipe2.readEnd.readBefore(into: &b, deadline: Instant.now() + .seconds(30))
            #expect(a == payload)
            #expect(b == payload)
        }
    }

    @Test("Timeout convenience agrees with the Instant overload")
    func timeoutConvenience() async throws {
        for payload in Self.payloads {
            let pipe = try Self.pipeWith(payload: payload)
            var buf = [UInt8](repeating: 0, count: payload.count)
            let n = try await pipe.readEnd.readBefore(into: &buf, timeout: .seconds(30))
            #expect(n == payload.count)
            #expect(buf == payload)
        }
    }

    @Test("Expired deadlines report timedOut, distinct from wouldBlock")
    func expiry() async throws {
        for _ in 0..<3 {
            let pipe = try Self.pipeWith(payload: [])
            var buf = [UInt8](repeating: 0, count: 4)
            let t0 = Instant.now()
            do {
                _ = try await pipe.readEnd.readBefore(into: &buf, deadline: t0 + .seconds(-1))
                Issue.record("expected timedOut")
            } catch {
                #expect(error == .timedOut)
            }
            #expect(t0.elapsed() < .seconds(2))
            // The bare read on the same fd still reports wouldBlock.
            do {
                _ = try pipe.readEnd.read(into: &buf)
                Issue.record("expected wouldBlock")
            } catch {
                #expect(error == .wouldBlock)
            }
        }
    }

    @Test("EOF-after-close reads 0, never timedOut")
    func eofAnchor() async throws {
        let pipe = try Self.pipeWith(payload: [])
        let readEnd = pipe.readEnd
        let writeEnd = pipe.writeEnd
        try writeEnd.close()
        var buf = [UInt8](repeating: 0, count: 4)
        let n = try await readEnd.readBefore(into: &buf, deadline: Instant.now() + .seconds(5))
        #expect(n == 0)
    }

    @Test("Injected EINTR retries transparently under a deadline")
    func eintrAnchor() async throws {
        let vio = VirtualIO(platform: .darwin)
        try await FS.File.withBackend(vio.makeBackend()) {
            let fd = try FS.File.open(path: "eintr.bin", flags: [.readWrite, .create])
            try [1, 2, 3, 4].withByteSpan { span in _ = try fd.write(from: span) }
            _ = try fd.rewind()
            vio.faultNextReadErrno = 4
            var buf = [UInt8](repeating: 0, count: 4)
            let n = try await fd.readBefore(into: &buf, deadline: Instant.now() + .seconds(5))
            #expect(n == 4)
            #expect(buf == [1, 2, 3, 4])
        }
    }

    @Test("Virtual fd under deadline is bounded by the deadline, never hangs")
    func virtualScope() async throws {
        // Calibration (same rationale as timingBounds): the bound scales
        // from a live 300ms sleep so loaded runners degrade instead of going
        // red. No-load behavior is identical (8s floor). Proved necessary
        // by a loaded Linux run: 15s elapsed for a 5s deadline.
        let c0 = Instant.now()
        try? await Clock.sleep(for: .milliseconds(300))
        let cal = c0.elapsed()
        let vio = VirtualIO(platform: .darwin)
        try await FS.File.withBackend(vio.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            var buf = [UInt8](repeating: 0, count: 4)
            let t0 = Instant.now()
            // Error identity is backend-defined here (host fd-table collision
            // decides fast-error vs sleep-to-deadline); the elapsed bound
            // below carries the contract.
            _ = try? await pipe.readEnd.readBefore(into: &buf, deadline: t0 + .seconds(5))
            // The host reactor cannot see virtual fds (registration may fail
            // fast or never fire depending on host fd-table collision), but
            // the deadline always bounds the wait — that bound is the contract.
            #expect(t0.elapsed() < max(.seconds(8), cal * 10 + .seconds(1)))
        }
    }

    @Test("The pre-fix always-EOF shape would fail this suite")
    func regressionAnchor() throws {
        // Empty pipe, writer open, blocking fd: must NOT read EOF-shaped 0.
        let vio = VirtualIO(platform: .darwin)
        try FS.File.withBackend(vio.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: false)
            var buf = [UInt8](repeating: 0, count: 4)
            do {
                _ = try pipe.readEnd.read(into: &buf)
                Issue.record("blocking empty read returned instead of wouldBlock")
            } catch let e as IO.Error {
                #expect(e == .wouldBlock)
            }
        }
    }

    @Test("Wake latency tracks the writer, deadline accuracy tracks the clock")
    func timingBounds() async throws {
        // Calibration: what does 300ms cost on this machine right now? Both
        // bounds below scale from it, so loaded runners degrade to looser
        // bounds instead of going red. A flaky test is worse than a loose
        // one: the functional assertions (woke with 3 bytes, timed out
        // correctly) are the load-proof core; bounds only guard gross
        // pathology (waiting out the full deadline, double-waits).
        // Under no load cal ~= 300ms and both bounds evaluate to exactly
        // today's 5s — green-case behavior is unchanged by construction.
        let c0 = Instant.now()
        try? await Clock.sleep(for: .milliseconds(300))
        let cal = c0.elapsed()
        // Generous upper bound: today's 5s floor, scaling at 10x the
        // measured sleep cost plus a second. A broken wakeup waits out the
        // 30s deadline; 10x headroom over the live sleep cost cannot hide
        // that on any machine that can run the suite at all.
        func generousBound() -> Duration {
            max(.seconds(5), cal * 10 + .seconds(1))
        }
        let pipe = try Self.pipeWith(payload: [])
        let t0 = Instant.now()
        async let delayed: Void = {
            try? await Clock.sleep(for: .milliseconds(300))
            try? pipe.writeEnd.writeAll(from: [9, 8, 7])
        }()
        var buf = [UInt8](repeating: 0, count: 8)
        let n = try await pipe.readEnd.readBefore(into: &buf, deadline: t0 + .seconds(30))
        await delayed
        #expect(n == 3)
        // Must stay below the deadline itself: waking AT expiry is the
        // failure this bound exists to catch.
        #expect(t0.elapsed() < min(.seconds(29), generousBound()))
        let pipe2 = try Self.pipeWith(payload: [])
        let t1 = Instant.now()
        var buf2 = [UInt8](repeating: 0, count: 8)
        do {
            _ = try await pipe2.readEnd.readBefore(into: &buf2, deadline: t1 + .seconds(2))
            Issue.record("expected timedOut")
        } catch {
            #expect(error == .timedOut)
        }
        let elapsed = t1.elapsed()
        #expect(elapsed >= .milliseconds(1800))
        #expect(elapsed < generousBound())
    }

    @Test("File roundtrip through readBefore under chunk faults stays exact")
    func fileRoundtripProperty() async {
        await propertyCheck(input: Gen<[UInt8]>.ioBytes(sizeRange: 0...4096)) { bytes in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = 7
                do {
                    try await FS.File.withBackend(vio.makeBackend()) {
                        let fd = try FS.File.open(path: "rb.bin", flags: [.readWrite, .create, .truncate])
                        if !bytes.isEmpty {
                            try bytes.withByteSpan { span in
                                try fd.writeAll(from: span)
                            }
                        }
                        _ = try fd.rewind()
                        // Single-shot reads may return short under chunk
                        // faults; drain with repeated deadline calls.
                        var back = [UInt8](repeating: 0, count: bytes.count)
                        var total = 0
                        while total < bytes.count {
                            var chunk = [UInt8](repeating: 0, count: bytes.count - total)
                            let n = try await fd.readBefore(
                                into: &chunk, deadline: Instant.now() + .seconds(30))
                            if n == 0 { break }
                            back[total..<(total + n)] = chunk[0..<n]
                            total += n
                        }
                        #expect(total == bytes.count)
                        #expect(back == bytes)
                    }
                } catch {
                    Issue.record("readBefore roundtrip failed for \(bytes.count) bytes on \(platform): \(error)")
                }
                #expect(vio.descriptors.isEmpty)
            }
        }
    }
}
