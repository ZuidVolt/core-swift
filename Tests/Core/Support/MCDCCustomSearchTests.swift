import Core
import Testing

@Suite("MCDC custom search guardrails")
struct MCDCCustomSearchTests {
    @Test("Custom finder output is re-audited before use")
    func customFinderAudited() {
        let base = FlagsMCDCTests.decision
        let good = base.maskingPairs().first!
        let bad = IndependencePair(
            conditionIndex: good.conditionIndex, first: good.first, second: good.first)
        let strategy = PairSearch<FlagsMCDCTests.FlagState>.custom { _, _ in
            [good, bad]
        }
        let pairs = base.maskingPairs(strategy: strategy)
        #expect(pairs.count == 1)
        #expect(pairs[0].first == good.first && pairs[0].second == good.second)
    }

    @Test("Custom finder proposing toggles keeps only flipping pairs")
    func customFinderReplacesSearch() {
        let base = FlagsMCDCTests.decision
        let strategy = PairSearch<FlagsMCDCTests.FlagState>.custom { vecs, _ in
            vecs.prefix(4).map { entry in
                IndependencePair(conditionIndex: 0, first: entry.vector, second: entry.vector.toggled(at: 0))
            }
        }
        let pairs = base.maskingPairs(strategy: strategy)
        #expect(pairs.count == 2)
        #expect(pairs.allSatisfy { $0.conditionIndex == 0 })
        for pair in pairs {
            #expect(pair.first[0] != pair.second[0])
        }
    }
}
