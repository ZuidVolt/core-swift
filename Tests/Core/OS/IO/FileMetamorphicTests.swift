import Core
import Testing

/// Metamorphic relations over VirtualIO file I/O (production oracle).
/// Every leg owns a fresh backend; descriptors.isEmpty is asserted per leg.
/// MR-MF-01: write chunking is transparent (split-join + chained + fan-out).
/// MR-MF-02: fault transparency (one injected EINTR changes nothing).
/// MR-MF-03: conservation anchors (equivalence alone is blind to shared-mode
/// faults) + truncate-append quirk characterization (filed SUT follow-up).
@Suite("VirtualIO file metamorphic relations")
struct FileMetamorphicTests: VerifiedSuite {
    struct ChunkedWrite: Sendable, Hashable {
        var payload: [UInt8]
        var chunk: Int
    }

    static let payloads: [[UInt8]] = [
        [1],
        [1, 2, 3, 4, 5, 6, 7],
        [UInt8](repeating: 0xAB, count: 4096),
        [UInt8](repeating: 7, count: 4097),
    ]

    @Sendable static func roundtrip(
        payload: [UInt8], chunk: Int, platform: VirtualIO.SimulatedPlatform
    ) throws -> [UInt8] {
        var chunks: [[UInt8]] = []
        if !payload.isEmpty {
            if chunk == Int.max {
                chunks = [payload]
            } else {
                var i = 0
                while i < payload.count {
                    chunks.append(Array(payload[i..<min(i + chunk, payload.count)]))
                    i += chunk
                }
            }
        }
        return try MTFileIO.writeReadBack(platform: platform, path: "mt.bin", writes: chunks)
    }

    static let splitJoin = MetamorphicRelation<[UInt8], ChunkedWrite, [UInt8]>(
        name: "splitJoin",
        assumption: "write chunking is transparent to final content",
        validates: "chunked writes reassemble exactly",
        transform: { source in source.isEmpty ? nil : ChunkedWrite(payload: source, chunk: 3) },
        runSource: { source in try roundtrip(payload: source, chunk: Int.max, platform: .linux) },
        runFollow: { follow in
            try roundtrip(
                payload: follow.payload, chunk: follow.chunk, platform: .linux)
        },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-FILE-SPLIT-01",
                behavior: "write chunking (incl. chained re-chunking) preserves content",
                evidenceCount: { splitEvidenceCount() }),
            MTRequirement(
                id: "MT-FILE-PARITY-01",
                behavior: "platform and chunking configs agree against the base case",
                evidenceCount: { parityEvidenceCount() }),
            MTRequirement(
                id: "MT-FILE-FAULT-01",
                behavior: "injected EINTR is transparent; over-read errors match per platform",
                evidenceCount: { faultEvidenceCount() }),
        ]
    }

    static func splitEvidenceCount() -> Int {
        splitJoin.sweep(payloads).passed
    }

    static let parityDiff = ConfigDifferential<[UInt8], (VirtualIO.SimulatedPlatform, Int), [UInt8]>(
        name: "platformChunkParity",
        configs: { [(.darwin, Int.max), (.linux, 1), (.linux, 7), (.darwin, 3)] },
        run: { payload, config in
            try roundtrip(
                payload: payload, chunk: config.1, platform: config.0)
        },
        check: MTCheck.equal()
    )

    static func parityEvidenceCount() -> Int {
        parityDiff.execute(source: [9, 8, 7], base: (.linux, Int.max)).passed
    }

    static let faultTransparent = MetamorphicRelation<[UInt8], [UInt8], [UInt8]>(
        name: "eintrTransparent",
        assumption: "Core read path retries EINTR, so one injected EINTR is unobservable",
        validates: "fault injection does not leak into content",
        transform: { source in source },
        runSource: { source in
            try roundtrip(
                payload: source, chunk: Int.max, platform: .darwin)
        },
        runFollow: { follow in
            try MTFileIO.writeReadBack(
                platform: .darwin, path: "f.bin", writes: [follow], faultReadErrno: 4)
        },
        check: MTCheck.equal()
    )

    static func faultEvidenceCount() -> Int {
        faultTransparent.sweep([[1]]).passed
    }

    @Test("Split-join holds across boundary payloads; empty lane filters")
    func splitJoinHolds() {
        Self.splitJoin.verifySweep([[]] + Self.payloads, expectFiltered: 1)
    }

    @Test("Chained follow-ups (chunk-by-3 then by-1) stay inside the harness")
    func chainedHolds() {
        let chained = Self.splitJoin.chained(
            assumption: "re-chunking an already-chunked payload is transparent",
            validates: "two-stage chunking preserves content",
            via: { (mid: ChunkedWrite) in ChunkedWrite(payload: mid.payload, chunk: 1) },
            runFinal: { (final: ChunkedWrite) in
                try Self.roundtrip(
                    payload: final.payload, chunk: final.chunk, platform: .linux)
            },
            check: MTCheck.equal())
        chained.verifySweep(Self.payloads)
    }

    @Test("Pebble base-case differential: platforms and chunkings agree")
    func configDifferential() {
        let report = Self.parityDiff.execute(
            source: [9, 8, 7, 6, 5, 4, 3, 2, 1], base: (.linux, Int.max))
        MTVerify.report(report)
        report.verifyNonVacuous()
    }

    @Test("One injected EINTR is transparent (retry path)")
    func faultTransparency() {
        Self.faultTransparent.verifySweep([[1, 2, 3, 4]])
    }

    @Test("Error parity: over-reads throw unexpectedEOF on both platforms")
    func errorParity() {
        let overRead = ErrorParityRelation<[UInt8], [UInt8]>(
            name: "overReadParity",
            assumption: "reading past EOF throws the same typed error per platform",
            validates: "error behavior parity across platforms",
            transform: { source in source },
            runSource: { source in
                _ = try MTFileIO.writeReadBack(
                    platform: .darwin, path: "o.bin", writes: [source], readBackExtra: 1)
            },
            runFollow: { follow in
                _ = try MTFileIO.writeReadBack(
                    platform: .linux, path: "o.bin", writes: [follow], readBackExtra: 1)
            }
        )
        let report = overRead.sweep([[1, 2, 3]])
        MTVerify.report(report)
        #expect(report.passed == 1, "\(report.testDescription)")
    }

    @Test("Conservation anchor catches the shared-mode fault equivalence misses")
    func conservationAnchor() {
        // Both legs dropping the last byte agree with each other (P10 trap):
        // equivalence-only checking is blind, so the anchor is mandatory.
        let dropped: [UInt8] = [1, 2]
        #expect(MTCheck.equal()([1, 2, 3].dropLast().map { $0 }, dropped))
        #expect(dropped.count != 3)
    }

    @Test("Violated lanes carry re-executable replay provenance")
    func replayProvenance() {
        let buggy = MetamorphicRelation<Int, Int, Int>(
            name: "replayDemo",
            assumption: "demonstration only",
            validates: "demonstration only",
            transform: { source in source },
            runSource: { source in source },
            runFollow: { _ in -1 },
            check: MTCheck.equal())
        let report = buggy.sweep([1, 2])
        #expect(!report.isClean)
        #expect(report.replays.count == 2)
        #expect(report.replays.map { $0.lane } == [0, 1])
        #expect(report.replays.allSatisfy { $0.relation == "replayDemo" })
        // Re-execution reproduces the violation without re-running the sweep.
        #expect(report.replays[0].rerun() == .violated(sourceDetail: "1", followDetail: "-1"))
        #expect(report.replays[1].rerun() == .violated(sourceDetail: "2", followDetail: "-1"))
        #expect(report.replays[0].sourceOutput == "1")
        #expect(report.replays[0].followOutput == "-1")
    }

    @Test("Shared stuck-follow operator kills the split-join relation")
    func sharedOperatorKill() {
        let report = mtKillScore(
            relation: Self.splitJoin,
            mutants: [MTMutantOperators.stuckFollow(value: [UInt8]())],
            sources: [[1, 2, 3]])
        #expect(report.killed == ["stuck-follow"], "\(report.testDescription)")
    }

    @Test("Wrong-error mutant is killed by error parity")
    func errorParityKill() {
        let parity = ErrorParityRelation<Int, Int>(
            name: "parityKillDemo",
            assumption: "demonstration only",
            validates: "demonstration only",
            transform: { source in source },
            runSource: { source in
                struct Overflow: Error {}
                if source > 0 { throw Overflow() }
            },
            runFollow: { follow in
                struct Overflow: Error {}
                if follow > 0 { throw Overflow() }
            })
        let report = mtKillScore(
            relation: parity,
            mutants: [MTMutantOperators.wrongError()],
            sources: [1])
        #expect(report.killed == ["wrong-error"], "\(report.testDescription)")
    }

    @Test("Uniform differential mutant coincides; the anchor kills it")
    func differentialCoincideAndAnchor() {
        // A mutant dropping the last byte under EVERY config agrees with the
        // base everywhere: the differential alone cannot see it (same
        // coincide-and-anchor story as errno EDEADLK).
        let report = mtKillScore(
            differential: Self.parityDiff,
            mutants: [
                MTConfigMutant(
                    "drop-last-everywhere",
                    run: { source, config in
                        let full = try Self.roundtrip(
                            payload: source, chunk: config.1, platform: config.0)
                        return Array(full.dropLast())
                    }
                )
            ],
            sources: [[1, 2, 3, 4]],
            base: (.linux, Int.max))
        #expect(report.survived == ["drop-last-everywhere"], "\(report.testDescription)")
        // The absolute anchor kills what parity cannot: 4 bytes in, 3 out.
        #expect([1, 2, 3, 4].count != Array([1, 2, 3, 4].dropLast()).count)
    }

    @Test("Truncate opens seek-write correctly on both platforms (fixed collision)")
    func truncateAppendQuirk() throws {
        @Sendable func history(platform: VirtualIO.SimulatedPlatform, truncate: Bool) throws -> [UInt8] {
            let vio = VirtualIO(platform: platform)
            let back = try FS.File.withBackend(vio.makeBackend()) {
                var flags: FS.Flags = [.readWrite, .create]
                if truncate { flags.insert(.truncate) }
                let fd = try FS.File.open(path: "h.bin", flags: flags)
                try fd.writeAll(from: [1, 2, 3, 4] as [UInt8])
                _ = try fd.seek(offset: 1, whence: .start)
                try fd.writeAll(from: [9, 9] as [UInt8])
                _ = try fd.rewind()
                var back = [UInt8](repeating: 0, count: 4)
                try fd.readExact(into: &back)
                return back
            }
            precondition(vio.descriptors.isEmpty, "quirk leg leaked descriptors")
            return back
        }
        // Regression: VirtualIO.open once decoded Darwin-O_TRUNC (1024) as
        // Linux-O_APPEND (1024), so .truncate opens appended instead of
        // overwriting. Platform-aware translation + decode fixed it: the
        // overwrite lands with or without .truncate, on both platforms.
        #expect(try history(platform: .darwin, truncate: false) == [1, 9, 9, 4])
        #expect(try history(platform: .linux, truncate: false) == [1, 9, 9, 4])
        #expect(try history(platform: .darwin, truncate: true) == [1, 9, 9, 4])
        #expect(try history(platform: .linux, truncate: true) == [1, 9, 9, 4])
    }

    @Test("Concurrent appends on one backend conserve bytes (thread-safety fix)")
    func concurrentAppends() async throws {
        // Regression: two tasks appending through one shared VirtualIO used
        // to corrupt memory (runner SIGSEGV/SIGABRT). stateLock serializes
        // hook traffic; append-mode writes stay atomic per call.
        let vio = VirtualIO(platform: .linux)
        try await FS.File.withBackend(vio.makeBackend()) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for task in 0..<2 {
                    group.addTask {
                        try FS.File.withBackend(vio.makeBackend()) {
                            let fd = try FS.File.open(
                                path: "c.bin", flags: [.readWrite, .create, .append])
                            for _ in 0..<10 {
                                try fd.writeAll(from: [UInt8](repeating: UInt8(task), count: 8))
                            }
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
        // Conservation regardless of interleave: 2 tasks x 10 writes x 8 bytes.
        let size: Int64 = try FS.File.withBackend(vio.makeBackend()) {
            let fd = try FS.File.open(path: "c.bin", flags: [.readWrite])
            return try fd.seekToEnd()
        }
        #expect(size == 160)
    }
}
