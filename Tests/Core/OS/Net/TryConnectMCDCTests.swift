import Core
import Testing

@Suite("Socket tryConnect errno mapping MC/DC on real backend paths")
struct TryConnectMCDCTests: VerifiedSuite {
    struct ConnState: Sendable, Hashable {
        var ret: Int32
        var errno: Int32
    }

    // Hook errnos for the RUNNING platform: the mock injects raw errnos and
    // the product maps them per backend.platform, so the matrix must speak
    // the host's numbers (Darwin EAGAIN/EINPROGRESS/EALREADY/ECONNREFUSED;
    // Linux EAGAIN/EINPROGRESS/EALREADY/ECONNREFUSED).
#if os(Linux)
    static let eAgain: Int32 = 11
    static let eInProgress: Int32 = 115
    static let eAlready: Int32 = 114
    static let eRefused: Int32 = 111
#else
    static let eAgain: Int32 = 35
    static let eInProgress: Int32 = 36
    static let eAlready: Int32 = 37
    static let eRefused: Int32 = 61
#endif

    static let states = [
        ConnState(ret: 0, errno: 0),
        ConnState(ret: -1, errno: eAgain),
        ConnState(ret: -1, errno: eInProgress),
        ConnState(ret: -1, errno: eAlready),
        ConnState(ret: -1, errno: eRefused),
    ]

    enum ConnectOutcome: Sendable, Equatable, CustomStringConvertible {
        case ready
        case wouldBlock
        case threw

        var description: String {
            switch self {
            case .ready: return "ready"
            case .wouldBlock: return "wouldBlock"
            case .threw: return "threw"
            }
        }
    }

    static func outcome(_ s: ConnState) -> ConnectOutcome {
        let mock = MockBackend(base: .host)
        mock.onConnect = { _, _, _ in
            mock.lastErrno = s.errno
            return s.ret
        }
        var result = ConnectOutcome.threw
        do {
            try FS.File.withBackend(mock.makeBackend()) {
                let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
                let addr = Net.Address.loopbackIPv4(port: 8080)
                let res = try sock.tryConnect(to: addr)
                result = res.isWouldBlock ? .wouldBlock : .ready
            }
        } catch {
            result = .threw
        }
        return result
    }

    static func decide(_ s: ConnState) -> Bool {
        outcome(s) == .wouldBlock
    }

    static var decision: PredicateDecision<ConnState> {
        PredicateDecision<ConnState>(
            conditions: [
                MCDCCondition("succeeded", group: "hook") { $0.ret == 0 },
                MCDCCondition("cAgain", group: "hook") { $0.errno == eAgain },
                MCDCCondition("cInProgress", group: "hook") { $0.errno == eInProgress },
                MCDCCondition("cAlready", group: "hook") { $0.errno == eAlready },
                MCDCCondition("refused", group: "hook") { $0.errno == eRefused },
            ],
            decide: decide,
            feasibleStates: states)
    }

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "NET-SOCK-CONN-01",
                behavior: "errno matrix drives ready, wouldBlock, and throw outcomes",
                evidenceCount: { decision.maskingPairs().count }
            ),
            VerificationRequirement(
                id: "NET-SOCK-CONN-02",
                behavior: "darwin and linux refusals both throw",
                evidenceCount: { parityShielding().keepTrue.count }
            ),
        ]
    }

    @Test("Seeded operator faults are all killed")
    func mutationKills() {
        #expect(Self.outcome(ConnState(ret: 0, errno: 0)) == .ready)
        #expect(Self.outcome(ConnState(ret: -1, errno: Self.eRefused)) == .threw)
        Self.decision.verifyNonVacuous()
        let pairs = Self.decision.maskingPairs()
        let score = Self.decision.killScore(
            mutants: [
                MCDCMutant("ret-only") { $0.ret == 0 },
                MCDCMutant("single-errno") { $0.errno == Self.eAgain },
                MCDCMutant(
                    "refused-as-negation",
                    equivalent: "refused coincides with neither-ready-nor-wouldBlock on feasible lanes",
                    decide: { $0.errno == Self.eRefused }
                ),
            ],
            pairs: pairs,
            states: Self.decision.statePairs())
        if score.score != 1.0 {
            Issue.record(Comment(rawValue: score.testDescription))
        }
        #expect(score.score == 1.0)
    }
    @Test("Errno matrix is observably covered")
    func errnoMatrix() {
        let pairs = Self.decision.maskingPairs()
        #expect(pairs.count == Self.decision.conditionCount)
        let observable = ObservableDecision<ConnState, ConnectOutcome>(
            decide: Self.decide,
            observe: Self.outcome)
        Self.decision.verifyCoverage(
            pairs: pairs, states: Self.decision.statePairs(), observable: observable)
    }

    struct PlatformProbe: Sendable, Hashable {
        var isDarwin: Bool
    }

    static func threwOn(_ probe: PlatformProbe) -> Bool {
        let vIO = VirtualIO(platform: probe.isDarwin ? .darwin : .linux)
        do {
            try FS.File.withBackend(vIO.makeBackend()) {
                let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
                let addr = Net.Address.loopbackIPv4(port: 8091)
                _ = try sock.tryConnect(to: addr)
            }
            return false
        } catch {
            return true
        }
    }

    static func parityShielding() -> (keepFalse: [ShieldingWitness], keepTrue: [ShieldingWitness]) {
        PredicateDecision<PlatformProbe>(
            conditions: [MCDCCondition("isDarwin") { $0.isDarwin }],
            decide: { threwOn($0) },
            feasibleStates: [PlatformProbe(isDarwin: true), PlatformProbe(isDarwin: false)]
        ).shieldingWitnesses()
    }

    @Test("Darwin and Linux refusals hold the throw while platform varies")
    func refusedParity() {
        let decision = PredicateDecision<PlatformProbe>(
            conditions: [MCDCCondition("isDarwin") { $0.isDarwin }],
            decide: { Self.threwOn($0) },
            feasibleStates: [PlatformProbe(isDarwin: true), PlatformProbe(isDarwin: false)])
        #expect(decision.maskingPairs().isEmpty)
        #expect(decision.uncoveredConditions() == [0])
        decision.verifyCoverage(
            pairs: [], states: decision.statePairs(), expectUncovered: [0])
        decision.verifyShielding(expectHoldingFalse: false, expectHoldingTrue: true)
    }
}
