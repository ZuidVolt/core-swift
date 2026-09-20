import Core
import Testing

/// Metamorphic relations over IO.Error.fromErrno (production oracle).
/// MR-ME-01: busy-code platform swap preserves classification; anything else
/// is filtered, never asserted (the EDEADLK lane is covered by anchor).
@Suite("IO.Error.fromErrno metamorphic relations")
struct ErrnoMetamorphicTests: VerifiedSuite {
    struct ErrnoProbe: Sendable, Hashable {
        var code: Int32
        var platform: IO.Platform
    }

    static let lanes: [ErrnoProbe] = [
        ErrnoProbe(code: 35, platform: .darwin),
        ErrnoProbe(code: 11, platform: .linux),
        ErrnoProbe(code: 99, platform: .darwin),
        ErrnoProbe(code: 35, platform: .linux),
    ]

    static let busySwap = MetamorphicRelation<ErrnoProbe, ErrnoProbe, IO.Error>(
        name: "busySwap",
        assumption: "35/darwin and 11/linux name the same busy condition per platform table",
        validates: "wouldBlock classification is platform-parity preserving",
        transform: { source in
            switch (source.code, source.platform) {
            case (35, .darwin): return ErrnoProbe(code: 11, platform: .linux)
            case (11, .linux): return ErrnoProbe(code: 35, platform: .darwin)
            default: return nil
            }
        },
        runSource: { source in IO.Error.fromErrno(source.code, platform: source.platform) },
        runFollow: { follow in IO.Error.fromErrno(follow.code, platform: follow.platform) },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-ERRNO-01",
                behavior: "busy-code platform swap preserves wouldBlock classification",
                evidenceCount: { evidenceCount() }),
        ]
    }

    static func evidenceCount() -> Int {
        busySwap.sweep(lanes).passed
    }

    @Test("Busy codes agree across platforms; other lanes filter")
    func busySwapHolds() {
        Self.busySwap.verifySweep(Self.lanes, expectFiltered: 2)
    }

    @Test("Seeded platform-forgetting mutant coincides on lanes, dies on anchor")
    func mutationKills() throws {
        let report = mtKillScore(
            relation: Self.busySwap,
            mutants: [
                MTMutant(
                    "forgets-platform",
                    runSource: { source in
                        source.code == 35
                            ? .wouldBlock
                            : IO.Error.fromErrno(
                                source.code, platform: source.platform)
                    }
                ),
                MTMutant(
                    "merged-codes",
                    runSource: { source in
                        (source.code == 35 || source.code == 11)
                            ? .wouldBlock : IO.Error.fromErrno(source.code, platform: source.platform)
                    }
                ),
            ],
            sources: Self.lanes)
        // Coincidental correctness is EXPECTED here: both mutants agree with
        // the MR on its filtered lanes, so the helper reports them survived.
        #expect(report.survived.count == 2, "\(report.testDescription)")
        // The kills come from the absolute anchor on the filtered-out lane:
        // (35,linux) is EDEADLK, never wouldBlock.
        #expect(IO.Error.fromErrno(35, platform: .linux) != .wouldBlock)
        #expect(IO.Error.fromErrno(35, platform: .darwin) == .wouldBlock)
        #expect(IO.Error.fromErrno(11, platform: .linux) == .wouldBlock)
    }
}
