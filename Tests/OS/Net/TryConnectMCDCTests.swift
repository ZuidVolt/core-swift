import Core
import Testing

@Suite("Socket tryConnect errno mapping MC/DC on real backend paths")
struct TryConnectMCDCTests {
    struct ConnState: Sendable, Hashable {
        var ret: Int32
        var errno: Int32
    }

    static let states = [
        ConnState(ret: 0, errno: 0),
        ConnState(ret: -1, errno: 35),
        ConnState(ret: -1, errno: 36),
        ConnState(ret: -1, errno: 37),
        ConnState(ret: -1, errno: 61),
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
                MCDCCondition("succeeded", group: "result") { $0.ret == 0 },
                MCDCCondition("inProgress", group: "result") { [35, 36, 37].contains($0.errno) },
                MCDCCondition("refused", group: "result") { $0.errno == 61 },
            ],
            decide: decide,
            feasibleStates: states)
    }

    @Test("Errno matrix pairs propagate to the outcome class")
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
