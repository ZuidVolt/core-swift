import Core
import Testing

@Suite("Socket async-connect mask MC/DC (generation mirror)")
struct SocketMaskMCDCTests {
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
            conditionNames: ["isDarwin", "c35", "c36", "c37", "c11", "c114", "c115"],
            groups: [[0], [1, 2, 3, 4, 5, 6]],
            project: project,
            decide: mask,
            feasibleStates: states)
    }

    @Test("Group search covers all seven conditions with shared vectors")
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == 7)
        #expect(Self.decision.uncoveredConditions().isEmpty)
        for pair in pairs {
            guard
                let sa = Self.states.first(where: { Self.project($0) == pair.first.values }),
                let sb = Self.states.first(where: { Self.project($0) == pair.second.values })
            else {
                Issue.record("Unmappable vector in emitted pair: \(pair)")
                continue
            }
            #expect(Self.mask(sa) != Self.mask(sb))
            let pa = Self.project(sa)
            let pb = Self.project(sb)
            #expect(pa[pair.conditionIndex] != pb[pair.conditionIndex])
            let groups = [[0], [1, 2, 3, 4, 5, 6]]
            let own = groups.first(where: { $0.contains(pair.conditionIndex) }) ?? [pair.conditionIndex]
            for j in 0..<7 where !own.contains(j) {
                #expect(pa[j] == pb[j])
            }
        }
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        #expect(GenerationReport(conditionCount: 7, vectorCount: vectors.count).meetsMaskingMinimum)
    }
}
