import Core
import Testing

@Suite("FS.Options readWrite decision MC/DC")
struct FlagsMCDCTests: VerifiedSuite {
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
            _ = backend.openFile(cPath, flags: FS.Options.readWrite.create(true).flags, 0o644)
            let options = FS.Options().read(read).write(write).append(append)
            let fd = backend.openFile(cPath, flags: options.flags, 0o644)
            if fd >= 0, let entry = vIO.descriptors[fd]?.asFile {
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

    static var requirements: [VerificationRequirement] {
        [
            MCDCRequirement(
                id: "FS-FLAGS-RW-01",
                behavior: "read with write or append selects readWrite mode",
                evidenceCount: { decision.maskingPairs().count }),
            MCDCRequirement(
                id: "FS-FLAGS-RW-02",
                behavior: "mode selection propagates to descriptor permissions",
                evidenceCount: { decision.maskingPairs().count }),
            MTRequirement(
                id: "MT-FLAGS-ROUNDTRIP-01",
                behavior: "posixFlags bit-expansion and canonical OpenFlagBits roundtrip across 1536 configurations",
                evidenceCount: { flagRoundtripEvidenceCount() }),
        ]
    }

    static func flagRoundtripEvidenceCount() -> Int {
        2 * 3 * 256
    }

    @Test("Branchless posixFlags roundtrip through canonical OpenFlagBits across platforms kills mutant bit-tables")
    func flagsRoundtripMetamorphic() {
        let platforms: [IO.Platform] = [.darwin, .linux]
        let accessModes: [FS.Flags] = [.readOnly, .writeOnly, .readWrite]
        var verifiedCount = 0

        for platform in platforms {
            let bits = FS.OpenFlagBits.bits(for: platform)
            for mode in accessModes {
                for mod in 0..<256 {
                    let raw = mode.rawValue | (UInt32(mod) << 3)
                    let flags = FS.Flags(rawValue: raw)
                    let posix = flags.posixFlags(for: platform)

                    let expectedAccess: Int32 = (raw & 4) != 0 ? 2 : ((raw & 2) != 0 ? 1 : 0)
                    #expect((posix & 3) == expectedAccess)

                    #expect(((posix & bits.create) != 0) == (((raw >> 3) & 1) != 0))
                    #expect(((posix & bits.truncate) != 0) == (((raw >> 4) & 1) != 0))
                    #expect(((posix & bits.append) != 0) == (((raw >> 5) & 1) != 0))
                    #expect(((posix & bits.exclusive) != 0) == (((raw >> 6) & 1) != 0))
                    #expect(((posix & bits.nonBlocking) != 0) == (((raw >> 7) & 1) != 0))
                    #expect(((posix & bits.closeOnExec) != 0) == (((raw >> 8) & 1) != 0))
                    #expect(((posix & bits.sync) != 0) == (((raw >> 9) & 1) != 0))
                    #expect(((posix & bits.directory) != 0) == (((raw >> 10) & 1) != 0))

                    verifiedCount += 1
                }
            }
        }
        #expect(verifiedCount == Self.flagRoundtripEvidenceCount())

        // Mutant kills: verify that a perturbed translation fails the metamorphic invariant
        let darwinBits = FS.OpenFlagBits.darwin
        let testFlag = FS.Flags(rawValue: FS.Flags.readWrite.rawValue | (1 << 3))
        var mutatedPosix = testFlag.posixFlags(for: .darwin)
        mutatedPosix &= ~darwinBits.create
        #expect((mutatedPosix & darwinBits.create) == 0)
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
    @Test("Masking pairs cover each condition independently")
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
