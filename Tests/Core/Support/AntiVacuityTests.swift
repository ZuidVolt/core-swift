import Testing

/// Meta-tests proving that anti-vacuity gates fail loudly on degenerate or vacuous test inputs.
@Suite("Harness Anti-Vacuity Gates")
struct AntiVacuityTests {
    // A dummy relation for meta-testing
    static let dummyRelation = MetamorphicRelation<Int, Int, Int>(
        name: "dummyIdentity",
        assumption: "identity",
        validates: "anti-vacuity checks",
        transform: { x in x == 0 ? nil : x },
        runSource: { $0 },
        runFollow: { $0 },
        check: MTCheck.equal()
    )

    @Test("Sweeping empty sources array triggers loud anti-vacuity failure")
    func emptySourcesSweep() {
        withKnownIssue("Empty sweep must fail loudly as vacuous") {
            Self.dummyRelation.verifySweep([])
        }
    }

    @Test("Sweeping completely filtered sources (passed == 0) triggers loud anti-vacuity failure")
    func allFilteredSweep() {
        let report = Self.dummyRelation.sweep([0, 0])
        #expect(report.passed == 0)
        #expect(report.filtered.count == 2)
        withKnownIssue("All-filtered sweep must fail loudly as vacuous") {
            report.verifyNonVacuous()
        }
    }

    @Test("Degenerate constant decision (outcomes < 2) triggers loud MC/DC anti-vacuity failure")
    func constantDecisionVacuous() {
        let decision = PredicateDecision<Int>(
            conditions: [MCDCCondition("isEven") { $0 % 2 == 0 }],
            decide: { _ in true }, // constant: never varies
            feasibleStates: [2, 4, 6]
        )
        withKnownIssue("Constant decision must fail loudly as vacuous") {
            decision.verifyNonVacuous()
        }
    }

    @Test("Decision with zero masking pairs triggers loud MC/DC anti-vacuity failure")
    func zeroMaskingPairsVacuous() {
        let decision = PredicateDecision<Int>(
            conditions: [
                MCDCCondition("c1") { $0 > 0 },
                MCDCCondition("c2") { $0 < 10 },
            ],
            // Decide only depends on c1, so c2 has no masking pairs
            decide: { $0 > 0 },
            // Only provide states that don't satisfy MC/DC masking
            feasibleStates: [5]
        )
        #expect(decision.maskingPairs().isEmpty)
        withKnownIssue("Zero masking pairs decision must fail loudly as vacuous") {
            decision.verifyNonVacuous()
        }
    }
}
