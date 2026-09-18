import Core
import Testing

@Suite("FS.Options readWrite decision MC/DC")
struct FlagsMCDCTests {
    struct FlagState: Sendable, Hashable {
        var read: Bool
        var write: Bool
        var append: Bool

        static var all: [FlagState] {
            [false, true].flatMap { r in
                [false, true].flatMap { w in
                    [false, true].map { a in FlagState(read: r, write: w, append: a) }
                }
            }
        }
    }

    struct ModeOutcome: Sendable, Equatable, CustomStringConvertible {
        var readAllowed: Bool
        var writeAllowed: Bool

        var description: String {
            "readAllowed=\(readAllowed) writeAllowed=\(writeAllowed)"
        }
    }

    static let conditionNames = ["read", "write", "append"]

    static func project(_ s: FlagState) -> [Bool] {
        [s.read, s.write, s.append]
    }

    static func decide(_ s: FlagState) -> Bool {
        FS.Options().read(s.read).write(s.write).append(s.append).flags.contains(.readWrite)
    }

    static func modeOutcome(read: Bool, write: Bool, append: Bool) -> ModeOutcome {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var outcome = ModeOutcome(readAllowed: false, writeAllowed: false)
        "mcdc.txt".withCString { cPath in
            _ = backend.open(cPath, FS.Options.readWrite.create(true).flags.posixFlags, 0o644)
            let options = FS.Options().read(read).write(write).append(append)
            let fd = backend.open(cPath, options.flags.posixFlags, 0o644)
            if fd >= 0, let entry = vIO.descriptors[fd] {
                outcome = ModeOutcome(readAllowed: entry.isReadAllowed, writeAllowed: entry.isWriteAllowed)
            }
        }
        return outcome
    }

    @Test("Robin construction yields minimal unique-cause suite through real Options")
    func robinMinimalSuite() {
        let tree = BoolExpr.and([.condition(0), .or([.condition(1), .condition(2)])])
        #expect(tree.isSBE)
        guard let built = RobinConstruction.generate(tree) else {
            Issue.record("Robin construction refused SBE Flags shape")
            return
        }
        #expect(built.rows.count == 4)
        var colOf: [Int: Int] = [:]
        for (c, o) in built.order.enumerated() { colOf[o] = c }
        let eval: (ConditionVector) -> Bool = { tree.evaluate($0) }
        for row in built.rows {
            let state = FlagState(
                read: row[colOf[0]!], write: row[colOf[1]!], append: row[colOf[2]!])
            let vector = ConditionVector([state.read, state.write, state.append])
            #expect(Self.decide(state) == eval(vector))
        }
        var covered = Set<Int>()
        let vectors = built.rows.map { row in
            ConditionVector([row[colOf[0]!], row[colOf[1]!], row[colOf[2]!]])
        }
        var candidates: [IndependencePair] = []
        for v in vectors {
            for i in 0..<3 {
                let pair = IndependencePair(conditionIndex: i, first: v.with(i, false), second: v.with(i, true))
                if vectors.contains(pair.first) && vectors.contains(pair.second) {
                    candidates.append(pair)
                }
            }
        }
        let audit = MCDCAudit.verifyAll(candidates, against: eval)
        #expect(audit.rejected.isEmpty)
        #expect(Set(audit.verified.map { $0.pair.conditionIndex }) == [0, 1, 2])
        for verified in audit.verified {
            for vector in [verified.pair.first, verified.pair.second] {
                let state = FlagState(read: vector[0], write: vector[1], append: vector[2])
                #expect(Self.decide(state) == eval(vector))
            }
        }
    }

    @Test("Masking pairs execute through real Options with nothing uncovered")
    func maskingPairs() {
        let decision = PredicateDecision<FlagState>(
            conditionNames: Self.conditionNames,
            project: Self.project,
            decide: Self.decide,
            feasibleStates: FlagState.all)
        let pairs = decision.maskingPairs()
        #expect(pairs.count == 3)
        #expect(decision.uncoveredConditions().isEmpty)
        let byVector = Dictionary(
            uniqueKeysWithValues: FlagState.all.map {
                (ConditionVector([$0.read, $0.write, $0.append]), $0)
            })
        decision.verifyPairs(pairs, states: byVector)
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        #expect(GenerationReport(conditionCount: 3, vectorCount: vectors.count).meetsMaskingMinimum)
    }

    @Test("Descriptor mode oracle propagates every independence pair")
    func modeOraclePropagates() {
        let decision = PredicateDecision<FlagState>(
            conditionNames: Self.conditionNames,
            project: Self.project,
            decide: Self.decide,
            feasibleStates: FlagState.all)
        let pairs = decision.maskingPairs()
        let observable = ObservableDecision<FlagState, ModeOutcome>(
            decide: Self.decide,
            observe: { Self.modeOutcome(read: $0.read, write: $0.write, append: $0.append) })
        let byVector = Dictionary(
            uniqueKeysWithValues: FlagState.all.map {
                (ConditionVector([$0.read, $0.write, $0.append]), $0)
            })
        observable.verifyPropagation(pairs, states: byVector)
    }
}
