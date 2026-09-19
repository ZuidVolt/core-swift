import Testing

@Suite("MCDC failure formatting")
struct MCDCFormattingTests {
    @Test("Clean verdict renders one line")
    func cleanVerdict() {
        let verdict = CoverageVerdict(uncovered: [], unpropagated: [])
        #expect(verdict.isClean)
        #expect(verdict.testDescription == "MCDC clean")
    }

    @Test("Dirty verdict compacts to failing items only")
    func dirtyVerdict() {
        let verdict = CoverageVerdict(
            uncovered: [
                UncoveredCondition(index: 3, name: "shared", reason: "no feasible pair varies c3"),
                UncoveredCondition(index: 5, name: "c115", reason: "no feasible pair varies c5"),
            ],
            unpropagated: [
                UnpropagatedPair(
                    pair: IndependencePair(
                        conditionIndex: 0, first: ConditionVector([false, false, true]),
                        second: ConditionVector([true, false, true])),
                    firstDetail: "readAllowed=true writeAllowed=false",
                    secondDetail: "readAllowed=true writeAllowed=true")
            ])
        #expect(!verdict.isClean)
        #expect(
            verdict.testDescription == """
                MCDC failures:
                  uncovered c3 (shared): no feasible pair varies c3
                  uncovered c5 (c115): no feasible pair varies c5
                  unpropagated c0: FFT vs TFT first=[readAllowed=true writeAllowed=false] second=[readAllowed=true writeAllowed=true]
                """)
    }

    @Test("Vocabulary renders compact single lines")
    func vocabulary() {
        #expect(ConditionVector([true, false, true]).testDescription == "TFT")
        #expect(
            IndependencePair(conditionIndex: 1, first: ConditionVector([false]), second: ConditionVector([true]))
                .testDescription == "c1: F vs T")
        #expect(
            ShieldingWitness(
                conditionIndex: 0, first: ConditionVector([false]), second: ConditionVector([true]),
                heldOutcome: false, othersFixed: true
            ).testDescription == "c0 holds false (othersFixed=true): F vs T")
        #expect(
            GenerationReport(conditionCount: 3, vectorCount: 4).testDescription
                == "n=3 vectors=4 (UC-min=4 mask-min=4)")
    }
}
