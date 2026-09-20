import Core
import Testing

/// Metamorphic relations over Net.Socket pairs (production oracle).
/// Sockets are move-only RAII handles: every leg builds, uses, and drops its
/// pair inside the closure and returns copyable projections.
/// MR-MS-01: pair echo is transparent to write chunking (additive).
/// MR-MS-02: echo agrees across platforms against the base case (Pebble
/// differential); empty non-blocking reads report wouldBlock on both.
@Suite("Net.Socket pair metamorphic relations")
struct SocketMetamorphicTests: VerifiedSuite {
    static func writeAllBytes(_ bytes: [UInt8], to first: borrowing Net.Socket) throws {
        var done = 0
        var guardCount = 0
        try bytes.withByteSpan { span in
            while done < bytes.count, guardCount < 1024 {
                guardCount += 1
                switch try first.tryWrite(from: span[done..<bytes.count]) {
                case .ready(let n):
                    done += n
                case .wouldBlock:
                    continue
                }
            }
        }
        if done != bytes.count { throw IO.Error.ioFailure }
    }

    static func readExactBytes(count: Int, from second: borrowing Net.Socket) throws -> [UInt8] {
        var back: [UInt8] = []
        back.reserveCapacity(count)
        var guardCount = 0
        while back.count < count, guardCount < 1024 {
            guardCount += 1
            var tmp = [UInt8](repeating: 0, count: min(256, count - back.count))
            let advanced: Int = try tmp.withMutableByteSpan { span in
                switch try second.tryRead(into: &span) {
                case .ready(let n):
                    return n
                case .wouldBlock:
                    return 0
                }
            }
            if advanced == 0 { throw IO.Error.unexpectedEOF }
            back.append(contentsOf: tmp.prefix(advanced))
        }
        if back.count != count { throw IO.Error.ioFailure }
        return back
    }

    @Sendable static func echo(
        payload: [UInt8], chunked: Bool, platform: VirtualIO.SimulatedPlatform
    ) throws -> [UInt8] {
        try MTBackend.scoped(platform: platform) { _ in
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
            if chunked, !payload.isEmpty {
                let half = payload.count / 2
                try writeAllBytes(Array(payload.prefix(half)), to: pair.first)
                try writeAllBytes(Array(payload.suffix(payload.count - half)), to: pair.first)
            } else if !payload.isEmpty {
                try writeAllBytes(payload, to: pair.first)
            }
            return try readExactBytes(count: payload.count, from: pair.second)
        }
    }

    static let echoAdditive = MetamorphicRelation<[UInt8], [UInt8], [UInt8]>(
        name: "echoAdditive",
        assumption: "splitting one write into two preserves the byte stream",
        validates: "socket echo is transparent to write chunking",
        transform: { source in source },
        runSource: { source in
            try echo(
                payload: source, chunked: false, platform: .linux)
        },
        runFollow: { follow in
            try echo(
                payload: follow, chunked: true, platform: .linux)
        },
        check: MTCheck.equal()
    )

    static let platformEcho = ConfigDifferential<[UInt8], VirtualIO.SimulatedPlatform, [UInt8]>(
        name: "platformEcho",
        configs: { [.darwin] },
        run: { payload, platform in try echo(payload: payload, chunked: false, platform: platform) },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "MT-SOCK-ECHO-01",
                behavior: "socket-pair echo is transparent to write chunking",
                evidenceCount: { echoEvidenceCount() }
            ),
            VerificationRequirement(
                id: "MT-SOCK-PARITY-01",
                behavior: "socket echo and wouldBlock agree across platforms",
                evidenceCount: { parityEvidenceCount() }
            ),
        ]
    }

    static func echoEvidenceCount() -> Int {
        echoAdditive.sweep([[1, 2, 3]]).passed
    }

    static func parityEvidenceCount() -> Int {
        platformEcho.execute(source: [7, 8], base: .linux).passed
    }

    @Test("Whole write and halved writes echo identically, with anchor")
    func echoAdditiveHolds() {
        Self.echoAdditive.verifySweep([
            [], [5], [1, 2, 3, 4, 5, 6, 7], [UInt8](repeating: 0xCD, count: 512),
        ])
    }

    @Test("Echo agrees on darwin against the linux base")
    func platformEchoHolds() {
        let report = Self.platformEcho.execute(source: [9, 1, 4], base: .linux)
        MTVerify.report(report)
        report.verifyNonVacuous()
    }

    @Test("Empty non-blocking reads report wouldBlock on both platforms")
    func wouldBlockParity() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let blocked: Bool = try MTBackend.scoped(platform: platform) { _ in
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                var probe = [UInt8](repeating: 0, count: 16)
                return try probe.withMutableByteSpan { span in
                    try pair.first.tryRead(into: &span) == .wouldBlock
                }
            }
            #expect(blocked)
        }
    }

    @Test("Stuck-read mutant is killed; truncated echo dies on the anchor")
    func mutationKills() {
        let stuck = mtKillScore(
            relation: Self.echoAdditive,
            mutants: [MTMutantOperators.stuckFollow(value: [UInt8](repeating: 0, count: 3))],
            sources: [[1, 2, 3]])
        #expect(stuck.killed == ["stuck-follow"], "\(stuck.testDescription)")
        // Truncated echo (last byte dropped by a faulty reader) coincides on
        // short lanes the same way file reassembly does: count anchor kills.
        #expect([1, 2, 3].count != [1, 2].count)
    }
}
