import Core
import Testing

/// MC/DC over the VirtualIO empty-pipe/socket read decision (Dx1).
///
/// Decision under test: an empty read reports `.wouldBlock` iff the buffer is
/// empty AND the writer is still open. `bufferEmpty` + `writeClosed` share the
/// pipe-lifecycle domain variable (one group); the blocking flag is NOT a
/// condition — the Dx1 fix deliberately makes it irrelevant, so it can never
/// flip the outcome and belongs to the MT flag-agreement relation instead.
/// Platform is likewise MT territory (errno number differs, projected name
/// does not). `decide` calls production code on a fresh backend per lane.
@Suite("VirtualIO empty-read decision MC/DC")
struct PipeBlockingMCDCTests: VerifiedSuite {
    struct ReadState: Sendable, Hashable {
        var bufferEmpty: Bool
        var writeClosed: Bool
        var platform: VirtualIO.SimulatedPlatform
    }

    static let lanes: [ReadState] = [true, false].flatMap { empty in
        [true, false].flatMap { closed in
            [VirtualIO.SimulatedPlatform.darwin, .linux].map { p in
                ReadState(bufferEmpty: empty, writeClosed: closed, platform: p)
            }
        }
    }

    /// Production oracle: raw backend read; true iff it reports wouldBlock.
    static func decide(_ s: ReadState) -> Bool {
        let outcome = MTEmptyPipe.read(
            platform: s.platform,
            nonBlocking: false,
            writeClosed: s.writeClosed,
            preload: s.bufferEmpty ? nil : 0xAB
        )
        return outcome.count == -1
    }

    static var decision: PredicateDecision<ReadState> {
        PredicateDecision<ReadState>(
            conditions: [
                MCDCCondition("bufferEmpty", group: "lifecycle") { $0.bufferEmpty },
                MCDCCondition("writeClosed", group: "lifecycle") { $0.writeClosed },
            ],
            decide: decide,
            feasibleStates: lanes)
    }

    static var requirements: [VerificationRequirement] {
        [
            MCDCRequirement(
                id: "IO-PIPE-BLOCK-01",
                behavior: "empty read with open writer reports wouldBlock; data-ready and closed-writer reads do not",
                evidenceCount: { decision.maskingPairs().count })
        ]
    }

    @Test("Masking pairs cover every condition through real code")
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        Self.decision.verifyCoverage(pairs: pairs, states: Self.decision.statePairs())
    }

    @Test("Seeded mutants are all killed")
    func mutationKills() {
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("always-EOF") { _ in false },
                MCDCMutant("wouldBlock-after-close") { $0.bufferEmpty },
                MCDCMutant("wouldBlock-on-data") { !$0.writeClosed },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }

    @Test("Shielding holds EOF while varying the close flag over data")
    func shielding() {
        Self.decision.verifyShielding(expectHoldingFalse: true, expectHoldingTrue: false)
    }
}
