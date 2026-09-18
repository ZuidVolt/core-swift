import Core
import Testing

@Suite("FD lifecycle trace-replay MC/DC")
struct LifecycleMCDCTests {
    struct TraceState: Sendable, Hashable {
        var exists: Bool
        var isOpen: Bool
        var isEOF: Bool
        var readHadData: Bool
    }

    static let conditionNames = ["exists", "isOpen", "isEOF"]

    static func project(_ s: TraceState) -> [Bool] {
        [s.exists, s.isOpen, s.isEOF]
    }

    static func trace() -> [TraceState] {
        let vIO = VirtualIO()
        var states = [TraceState(exists: false, isOpen: false, isEOF: false, readHadData: false)]
        do {
            try FS.File.withBackend(vIO.makeBackend()) {
                let seed = try FS.File.open(path: "lc.txt", options: FS.Options.readWrite.create(true))
                try seed.writeAll(from: "data")
                states.append(TraceState(exists: true, isOpen: false, isEOF: false, readHadData: false))
                let file = try FS.File.open(path: "lc.txt", options: FS.Options.readOnly)
                states.append(TraceState(exists: true, isOpen: true, isEOF: false, readHadData: false))
                var first = List<UInt8>()
                let n1 = try file.read(into: &first, maxBytes: 1024)
                states.append(TraceState(exists: true, isOpen: true, isEOF: true, readHadData: n1 > 0))
                var second = List<UInt8>()
                let n2 = try file.read(into: &second, maxBytes: 1024)
                states.append(TraceState(exists: true, isOpen: true, isEOF: true, readHadData: n2 > 0))
                try file.close()
                states.append(TraceState(exists: true, isOpen: false, isEOF: false, readHadData: false))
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
        let decision = PredicateDecision<TraceState>(
            conditionNames: Self.conditionNames,
            project: Self.project,
            decide: { $0.readHadData },
            feasibleStates: states)
        let pairs = decision.maskingPairs()
        #expect(pairs.count == 1)
        #expect(decision.uncoveredConditions() == [0, 1])
        let pair = pairs[0]
        #expect(pair.conditionIndex == 2)
        let (keepFalse, keepTrue) = decision.shieldingWitnesses()
        #expect(keepFalse.count == 3)
        #expect(keepTrue.isEmpty)
        let openShield = keepFalse.first(where: { $0.conditionIndex == 1 })!
        #expect(openShield.othersFixed)
        #expect(openShield.first == ConditionVector([true, false, false]))
        #expect(openShield.second == ConditionVector([true, true, false]))
    }
}
