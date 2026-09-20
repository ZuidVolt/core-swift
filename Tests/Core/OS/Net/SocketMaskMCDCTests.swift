import Core
import Testing

@Suite("Socket async-connect mask MC/DC (generation mirror)")
struct SocketMaskMCDCTests: VerifiedSuite {
    struct SockState: Sendable, Hashable {
        var platform: IO.Platform
        var code: Int32
    }

    static let codes: [Int32] = [35, 36, 37, 11, 114, 115, 0]
    static var states: [SockState] {
        [.darwin, .linux].flatMap { p in codes.map { SockState(platform: p, code: $0) } }
    }

    static func project(_ s: SockState) -> [Bool] {
        [
            s.platform == .darwin, s.code == 35, s.code == 36, s.code == 37, s.code == 11, s.code == 114,
            s.code == 115,
        ]
    }

    static func mask(_ s: SockState) -> Bool {
        switch s.platform {
        case .darwin: return s.code == 35 || s.code == 36 || s.code == 37
        case .linux: return s.code == 11 || s.code == 114 || s.code == 115
        case .freestanding: return false
        }
    }

    static var decision: PredicateDecision<SockState> {
        PredicateDecision<SockState>(
            conditions: [
                MCDCCondition("isDarwin", group: "platform") { $0.platform == .darwin },
                MCDCCondition("c35", group: "code") { $0.code == 35 },
                MCDCCondition("c36", group: "code") { $0.code == 36 },
                MCDCCondition("c37", group: "code") { $0.code == 37 },
                MCDCCondition("c11", group: "code") { $0.code == 11 },
                MCDCCondition("c114", group: "code") { $0.code == 114 },
                MCDCCondition("c115", group: "code") { $0.code == 115 },
            ],
            decide: mask,
            feasibleStates: states)
    }

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "NET-SOCK-MASK-01",
                behavior: "async progress codes recognized per platform",
                evidenceCount: { decision.maskingPairs().count }
            )
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.mask(SockState(platform: .linux, code: 0)) == false)
        #expect(Self.mask(SockState(platform: .darwin, code: 35)) == true)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("single-code") { $0.code == 35 },
                MCDCMutant("platform-only") { $0.platform == .darwin },
                MCDCMutant("cross-merge") { $0.code == 35 || $0.code == 11 },
                MCDCMutant("dropped-c37") { $0.code == 35 || $0.code == 36 },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }

    @Test("Group search covers all seven conditions with shared vectors")
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        Self.decision.verifyCoverage(pairs: pairs, states: Self.decision.statePairs())
        for pair in pairs {
            guard
                let sa = Self.states.first(where: { Self.project($0) == pair.first.values }),
                let sb = Self.states.first(where: { Self.project($0) == pair.second.values })
            else {
                Issue.record("Unmappable vector in emitted pair: \(pair)")
                continue
            }
            let pa = Self.project(sa)
            let pb = Self.project(sb)
            #expect(pa[pair.conditionIndex] != pb[pair.conditionIndex])
            let own = Self.decision.groupOf(pair.conditionIndex)
            for j in 0..<7 where !own.contains(j) {
                #expect(pa[j] == pb[j])
            }
        }
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        #expect(GenerationReport(conditionCount: 7, vectorCount: vectors.count).meetsMaskingMinimum)
    }
}
