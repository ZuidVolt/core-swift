import Core
import Testing

/// Metamorphic relations over empty-pipe reads (Dx1 companion to
/// `PipeBlockingMCDCTests`). Every leg owns a fresh backend and projects to
/// copyable values (byte count + projected error); fd numbers never cross
/// leg boundaries. Descriptors are asserted empty per leg.
/// MR-PE-01: blocking/non-blocking flag agreement on empty+open (the fix).
/// MR-PE-02: platform parity of the projected error name (35 vs 11).
/// The closed-writer lane is a conservation anchor: equivalence alone is
/// blind to shared-mode faults, so EOF-after-close is asserted absolutely.
@Suite("Empty-pipe read metamorphic relations")
struct PipeEmptyReadMetamorphicTests: VerifiedSuite {
    struct EmptyRead: Sendable, Hashable {
        var nonBlocking: Bool
        var writeClosed: Bool
    }

    struct ReadProj: Sendable, Equatable {
        var n: Int
        var err: IO.Error?
    }

    @Sendable static func probe(_ s: EmptyRead, platform: VirtualIO.SimulatedPlatform) -> ReadProj {
        let outcome = MTEmptyPipe.read(
            platform: platform, nonBlocking: s.nonBlocking, writeClosed: s.writeClosed)
        return ReadProj(n: outcome.count, err: outcome.err)
    }

    static let flagAgreement = MetamorphicRelation<EmptyRead, EmptyRead, ReadProj>(
        name: "flagAgreement",
        assumption: "blocking flag must not change the empty-with-open-writer outcome after the Dx1 fix",
        validates: "blocking empty read equals non-blocking empty read (wouldBlock, never EOF)",
        transform: { s in s.writeClosed ? nil : EmptyRead(nonBlocking: !s.nonBlocking, writeClosed: false) },
        runSource: { probe($0, platform: .darwin) },
        runFollow: { probe($0, platform: .darwin) },
        check: MTCheck.equal()
    )

    static let platformParity = ConfigDifferential<EmptyRead, VirtualIO.SimulatedPlatform, ReadProj>(
        name: "platformParity",
        configs: { [.darwin, .linux] },
        run: { probe($0, platform: $1) },
        check: MTCheck.equal()
    )

    static let lanes: [EmptyRead] = [
        EmptyRead(nonBlocking: false, writeClosed: false),
        EmptyRead(nonBlocking: true, writeClosed: false),
        EmptyRead(nonBlocking: false, writeClosed: true),
        EmptyRead(nonBlocking: true, writeClosed: true),
    ]

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-PIPE-EMPTY-01",
                behavior:
                    "blocking/non-blocking empty reads agree (wouldBlock); closed-writer stays EOF on both flags and platforms",
                evidenceCount: {
                    flagAgreement.sweep(lanes).passed
                        + platformParity.execute(source: lanes[0], base: .darwin).passed
                })
        ]
    }

    @Test("Flag agreement holds; close lanes filter to the anchor")
    func agreement() {
        Self.flagAgreement.verifySweep(Self.lanes, expectFiltered: 2)
        for lane in Self.lanes where lane.writeClosed {
            #expect(Self.probe(lane, platform: .darwin) == ReadProj(n: 0, err: nil))
            #expect(Self.probe(lane, platform: .linux) == ReadProj(n: 0, err: nil))
        }
    }

    @Test("Platform parity holds with wouldBlock projection on open lanes")
    func parity() {
        Self.platformParity.verifySweep(Self.lanes, base: .darwin)
        #expect(Self.probe(Self.lanes[0], platform: .darwin).err == .wouldBlock)
        #expect(Self.probe(Self.lanes[0], platform: .linux).err == .wouldBlock)
    }

    @Test("The old always-EOF behavior dies on the agreement relation")
    func mutationKills() {
        let report = mtKillScore(
            relation: Self.flagAgreement,
            mutants: [MTMutant("always-EOF", runSource: { _ in ReadProj(n: 0, err: nil) })],
            sources: Self.lanes)
        #expect(report.killed.count == 1, "\(report.testDescription)")
    }
}
