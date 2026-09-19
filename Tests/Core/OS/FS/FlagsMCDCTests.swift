import Core
import Testing

@Suite("FS.Options readWrite decision MC/DC")
struct FlagsMCDCTests {
    struct FlagState: Sendable, Hashable {
        var read: Bool
        var write: Bool
        var append: Bool

        static var all: [FlagState] {
            MCDCStates.cube(3).map { FlagState(read: $0[0], write: $0[1], append: $0[2]) }
        }
    }

    struct ModeOutcome: Sendable, Equatable, CustomStringConvertible {
        var readAllowed: Bool
        var writeAllowed: Bool

        var description: String {
            "readAllowed=\(readAllowed) writeAllowed=\(writeAllowed)"
        }
    }

    static func decide(_ s: FlagState) -> Bool {
        FS.Options().read(s.read).write(s.write).append(s.append).flags.contains(.readWrite)
    }

    static var decision: PredicateDecision<FlagState> {
        PredicateDecision<FlagState>(
            conditions: [
                MCDCCondition("read") { $0.read },
                MCDCCondition("write") { $0.write },
                MCDCCondition("append") { $0.append },
            ],
            decide: decide,
            feasibleStates: FlagState.all)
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
        guard let rows = RobinConstruction.generate(tree) else {
            Issue.record("Robin construction refused SBE Flags shape")
            return
        }
        #expect(rows.count == 4)
        let eval: (ConditionVector) -> Bool = { tree.evaluate($0) }
        let vectors = rows.map { ConditionVector($0) }
        for vector in vectors {
            let state = FlagState(read: vector[0], write: vector[1], append: vector[2])
            #expect(Self.decide(state) == eval(vector))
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

    static var requirementIDs: [String] {
        ["FS-FLAGS-RW-01", "FS-FLAGS-RW-02"]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.decide(FlagState(read: false, write: false, append: false)) == false)
        #expect(Self.decide(FlagState(read: true, write: true, append: true)) == true)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("raw-field") { $0.write },
                MCDCMutant("dropped-append-or") { $0.read || $0.write },
                MCDCMutant("and-confusion") { $0.read && $0.write && $0.append },
                MCDCMutant("negated-append") { $0.read && ($0.write || !$0.append) },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }
    func maskingPairs() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        Self.decision.verifyCoverage(pairs: pairs, states: Self.decision.statePairs())
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        #expect(GenerationReport(conditionCount: 3, vectorCount: vectors.count).meetsMaskingMinimum)
    }

    @Test("Descriptor mode oracle propagates every independence pair")
    func modeOraclePropagates() {
        let pairs = Self.decision.maskingPairs()
        let observable = ObservableDecision<FlagState, ModeOutcome>(
            decide: Self.decide,
            observe: { Self.modeOutcome(read: $0.read, write: $0.write, append: $0.append) })
        Self.decision.verifyCoverage(
            pairs: pairs, states: Self.decision.statePairs(), observable: observable)
    }
}
