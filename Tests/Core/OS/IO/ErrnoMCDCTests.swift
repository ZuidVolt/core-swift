import Core
import Testing

@Suite("IO.Error.fromErrno decision MC/DC")
struct ErrnoMCDCTests: VerifiedSuite {
    struct ErrnoState: Sendable, Hashable {
        var code: Int32
        var platform: IO.Platform
    }

    static let states: [ErrnoState] = [11, 35, 99].flatMap { c in
        [IO.Platform.darwin, IO.Platform.linux].map { p in ErrnoState(code: Int32(c), platform: p) }
    }

    static func decide(_ s: ErrnoState) -> Bool {
        IO.Error.fromErrno(s.code, platform: s.platform) == .wouldBlock
    }

    static var decision: PredicateDecision<ErrnoState> {
        PredicateDecision<ErrnoState>(
            conditions: [
                MCDCCondition("c==35", group: "code") { $0.code == 35 },
                MCDCCondition("isDarwin", group: "platform") { $0.platform == .darwin },
                MCDCCondition("c==11", group: "code") { $0.code == 11 },
                MCDCCondition("isLinux", group: "platform") { $0.platform == .linux },
            ],
            decide: decide,
            feasibleStates: states)
    }

    static var requirements: [VerificationRequirement] {
        [
            MCDCRequirement(
                id: "IO-ERRNO-WB-01",
                behavior: "platform busy codes map to wouldBlock without cross-aliasing",
                evidenceCount: { decision.maskingPairs().count }),
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.decide(ErrnoState(code: 99, platform: .darwin)) == false)
        #expect(Self.decide(ErrnoState(code: 35, platform: .darwin)) == true)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("forgot-platform") { $0.code == 35 },
                MCDCMutant("forgot-code") { $0.platform == .darwin },
                MCDCMutant("merged-codes") { $0.code == 35 || $0.code == 11 },
                MCDCMutant("wrong-code") { $0.code == 61 },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }

    @Test("Coupled code and platform groups cover every condition")
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        Self.decision.verifyCoverage(pairs: pairs, states: Self.decision.statePairs())
    }

    @Test("Shielding holds wouldBlock off and records the unkeepable true side")
    func shielding() {
        Self.decision.verifyShielding(expectHoldingFalse: true, expectHoldingTrue: false)
        let (keepFalse, _) = Self.decision.shieldingWitnesses()
        for witness in keepFalse {
            let a = Self.states.first(where: { Self.decision.project($0) == witness.first.values })!
            let b = Self.states.first(where: { Self.decision.project($0) == witness.second.values })!
            #expect(Self.decide(a) == Self.decide(b))
            #expect(!Self.decide(a))
        }
    }
}
