import Core
import Testing

@Suite("FS.Lock contended acquire MC/DC")
struct FlockMCDCTests: VerifiedSuite {
    struct LockState: Sendable, Hashable {
        var contended: Bool
        var shared: Bool
        var nonBlocking: Bool

        static var all: [LockState] {
            MCDCStates.cube(3).map { LockState(contended: $0[0], shared: $0[1], nonBlocking: $0[2]) }
        }
    }

    static func attempt(_ s: LockState) -> Bool {
        let vIO = VirtualIO()
        var ok = false
        do {
            try FS.File.withBackend(vIO.makeBackend()) {
                let first = try FS.File.open(path: "flock.txt", options: FS.Options.readWrite.create(true))
                let second = try FS.File.open(path: "flock.txt", options: FS.Options.readWrite)
                var options: FS.LockOperation = s.shared ? [.shared] : [.exclusive]
                if s.nonBlocking {
                    options.formUnion(.nonBlocking)
                }
                if s.contended {
                    try first.withLock(operation: [.exclusive]) {
                        do {
                            let guardLock = try second.lock(operation: options)
                            ok = guardLock.isLocked
                        } catch {
                            ok = false
                        }
                    }
                } else {
                    do {
                        let guardLock = try second.lock(operation: options)
                        ok = guardLock.isLocked
                    } catch {
                        ok = false
                    }
                }
            }
        } catch {
            ok = false
        }
        return ok
    }

    static var decision: PredicateDecision<LockState> {
        PredicateDecision<LockState>(
            conditions: [
                MCDCCondition("contended", group: "held") { $0.contended },
                MCDCCondition("shared", group: "op") { $0.shared },
                MCDCCondition("nonBlocking", group: "op") { $0.nonBlocking },
            ],
            decide: attempt,
            feasibleStates: LockState.all)
    }

    static var requirements: [VerificationRequirement] {
        [
            MCDCRequirement(
                id: "FS-FLOCK-01",
                behavior: "contended nonblocking acquire fails while blocking succeeds",
                evidenceCount: { decision.maskingPairs().count }),
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.attempt(LockState(contended: false, shared: false, nonBlocking: false)) == true)
        #expect(Self.attempt(LockState(contended: true, shared: false, nonBlocking: true)) == false)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("raw-contended") { $0.contended },
                MCDCMutant("raw-shared") { $0.shared },
                MCDCMutant("raw-nonblock") { $0.nonBlocking },
                MCDCMutant("contended-and-shared") { $0.contended && $0.shared },
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }
    @Test("Contended acquire holds with shielding")
    func contendedAcquire() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == 2)
        Self.decision.verifyCoverage(
            pairs: pairs, states: Self.decision.statePairs(), expectUncovered: [1])
        Self.decision.verifyShielding(expectHoldingFalse: true, expectHoldingTrue: true)
    }
}
