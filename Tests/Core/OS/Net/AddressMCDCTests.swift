import Core
import Testing

@Suite("IPv6 parser boundary MC/DC")
struct AddressMCDCTests: VerifiedSuite {
    static let states = [
        "::1",
        "0:0:0:0:0:0:0:1",
        "1:2:3:4:5:6:7:8:9",
        "12345::1",
        "",
        "1::2::3",
        "fe80::1",
        "zzzz:0:0:0:0:0:0:1",
        "12345:0:0:0:0:0:0:0",
    ]

    static func emptyRuns(_ s: String) -> Int {
        var runs = 0
        var inRun = false
        for part in s.split(separator: ":", omittingEmptySubsequences: false) {
            if part.isEmpty {
                if !inRun {
                    runs += 1
                    inRun = true
                }
            } else {
                inRun = false
            }
        }
        return runs
    }

    static func segments(_ s: String) -> [String] {
        s.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
    }

    static func isHexSegment(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { "0123456789abcdefABCDEF".contains($0) }
    }

    static func decide(_ s: String) -> Bool {
        Net.Address.parseIPv6(s, port: 0) != nil
    }

    static var decision: PredicateDecision<String> {
        PredicateDecision<String>(
            conditions: [
                MCDCCondition("compressed", group: "dc") { s in s.contains("::") },
                MCDCCondition("singleDC", group: "dc") { single($0) },
                MCDCCondition("countOK") { segments($0).count <= 8 },
                MCDCCondition("segLenOK", group: "seg") { s in segments(s).allSatisfy { $0.count <= 4 } },
                MCDCCondition("segHexOK", group: "seg") { s in segments(s).allSatisfy(isHexSegment) },
                MCDCCondition("nonEmpty") { !$0.isEmpty },
            ],
            decide: decide,
            feasibleStates: states)
    }

    static func single(_ s: String) -> Bool {
        s.contains("::") && emptyRuns(s) == 1
    }

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "NET-ADDR-01",
                behavior: "parser accepts boundary forms and rejects malformed input",
                evidenceCount: { decision.maskingPairs().count }
            )
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.decide("") == false)
        #expect(Self.decide("::1") == true)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("presence-only") { $0.contains("::") },
                MCDCMutant("nonempty-only") { !$0.isEmpty },
                MCDCMutant("length-heuristic") { $0.count > 10 },
                MCDCMutant("stuck-true") { _ in true },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }
    @Test("Parser boundary pairs cover each condition")
    func parserBoundary() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        Self.decision.verifyCoverage(pairs: pairs, states: Self.decision.statePairs())
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        #expect(GenerationReport(conditionCount: 6, vectorCount: vectors.count).meetsMaskingMinimum)
    }
}
