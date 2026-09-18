import Core
import Testing

@Suite("IO.Error.fromErrno decision MC/DC")
struct ErrnoMCDCTests {
    struct ErrnoState: Sendable, Hashable {
        var code: Int32
        var platform: IO.Platform
    }

    static let states: [ErrnoState] = [11, 35, 99].flatMap { c in
        [IO.Platform.darwin, IO.Platform.linux].map { p in ErrnoState(code: Int32(c), platform: p) }
    }

    static func project(_ s: ErrnoState) -> [Bool] {
        [s.code == 35, s.platform == .darwin, s.code == 11, s.platform == .linux]
    }

    static func decide(_ s: ErrnoState) -> Bool {
        IO.Error.fromErrno(s.code, platform: s.platform) == .wouldBlock
    }

    static var decision: PredicateDecision<ErrnoState> {
        PredicateDecision<ErrnoState>(
            conditionNames: ["c==35", "isDarwin", "c==11", "isLinux"],
            groups: [[0, 2], [1, 3]],
            project: project,
            decide: decide,
            feasibleStates: states)
    }

    @Test("Coupled code and platform groups cover every condition")
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == 4)
        #expect(Self.decision.uncoveredConditions().isEmpty)
        let byVector = Dictionary(
            uniqueKeysWithValues: Self.states.map { (ConditionVector(Self.project($0)), $0) })
        Self.decision.verifyPairs(pairs, states: byVector)
    }

    @Test("Shielding holds wouldBlock off and records the unkeepable true side")
    func shielding() {
        let (keepFalse, keepTrue) = Self.decision.shieldingWitnesses()
        #expect(!keepFalse.isEmpty)
        #expect(keepTrue.isEmpty)
        for witness in keepFalse {
            let a = Self.states.first(where: { Self.project($0) == witness.first.values })!
            let b = Self.states.first(where: { Self.project($0) == witness.second.values })!
            #expect(Self.decide(a) == Self.decide(b))
            #expect(!Self.decide(a))
        }
    }
}
