import Core
import Testing

@Suite("FD lifecycle trace-replay MC/DC")
struct LifecycleMCDCTests: VerifiedSuite {
    struct TraceState: Sendable, Hashable {
        var exists: Bool
        var isOpen: Bool
        var isEOF: Bool
        var readsExhausted: Bool
        var readHadData: Bool
    }

    static var conditions: [MCDCCondition<TraceState>] {
        [
            MCDCCondition("exists") { $0.exists },
            MCDCCondition("isOpen") { $0.isOpen },
            MCDCCondition("isEOF") { $0.isEOF },
            MCDCCondition("readsExhausted") { $0.readsExhausted },
        ]
    }

    static var requirements: [VerificationRequirement] {
        [
            MCDCRequirement(
                id: "FS-LIFE-EOF-01",
                behavior: "EOF distinguishes drained reads with the rest shielded",
                evidenceCount: { pairCount() }),
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        let states = Self.trace()
        #expect(Self.decide(states[0]) == false)
        #expect(states.contains(where: { Self.decide($0) }))
        Self.decision(states).verifyNonVacuous()
        let decision = Self.decision(states)
        let pairs = decision.maskingPairs()
        let score = decision.killScore(
            mutants: [
                MCDCMutant("forgot-eof") { $0.isOpen },
                MCDCMutant("forgot-open") { !$0.isEOF },
                MCDCMutant("exists-only") { $0.exists },
            ],
            pairs: pairs,
            states: decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }

    static func decide(_ s: TraceState) -> Bool {
        s.readHadData
    }

    static func decision(_ states: [TraceState]) -> PredicateDecision<TraceState> {
        PredicateDecision<TraceState>(
            conditions: Self.conditions,
            decide: decide,
            feasibleStates: states)
    }

    static func pairCount() -> Int {
        let states = trace()
        return PredicateDecision<TraceState>(
            conditions: conditions,
            decide: { $0.readHadData },
            feasibleStates: states
        ).maskingPairs().count
    }

    static func trace() -> [TraceState] {
        let vIO = VirtualIO()
        var states = [TraceState(exists: false, isOpen: false, isEOF: false, readsExhausted: false, readHadData: false)]
        do {
            try FS.File.withBackend(vIO.makeBackend()) {
                let seed = try FS.File.open(path: "lc.txt", options: FS.Options.readWrite.create(true))
                try seed.writeAll(from: "data")
                states.append(
                    TraceState(exists: true, isOpen: false, isEOF: false, readsExhausted: false, readHadData: false))
                let file = try FS.File.open(path: "lc.txt", options: FS.Options.readOnly)
                states.append(
                    TraceState(exists: true, isOpen: true, isEOF: false, readsExhausted: false, readHadData: false))
                var first = List<UInt8>()
                let n1 = try file.read(into: &first, maxBytes: 1024)
                states.append(
                    TraceState(exists: true, isOpen: true, isEOF: true, readsExhausted: false, readHadData: n1 > 0))
                var second = List<UInt8>()
                let n2 = try file.read(into: &second, maxBytes: 1024)
                states.append(
                    TraceState(exists: true, isOpen: true, isEOF: true, readsExhausted: true, readHadData: n2 > 0))
                try file.close()
                states.append(
                    TraceState(exists: true, isOpen: false, isEOF: false, readsExhausted: false, readHadData: false))
            }
        } catch {
            states = []
        }
        var unique: [TraceState] = []
        for s in states where !unique.contains(s) {
            unique.append(s)
        }
        return unique
    }

    @Test("Real open read close trace covers EOF and shields the rest")
    func lifecycleTrace() {
        let states = Self.trace()
        #expect(states.count == 5)
        let decision = Self.decision(states)
        let pairs = decision.maskingPairs()
        #expect(pairs.count == 2)
        decision.verifyCoverage(pairs: pairs, states: decision.statePairs(), expectUncovered: [0, 1])
        #expect(Set(pairs.map { $0.conditionIndex }) == [2, 3])
        decision.verifyShielding(expectHoldingFalse: true, expectHoldingTrue: false)
        let (keepFalse, _) = decision.shieldingWitnesses()
        let openShield = keepFalse.first(where: { $0.conditionIndex == 1 })!
        #expect(openShield.othersFixed)
        #expect(openShield.first == ConditionVector([true, false, false, false]))
        #expect(openShield.second == ConditionVector([true, true, false, false]))
    }
}
