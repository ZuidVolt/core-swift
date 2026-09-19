import Core
import Testing

@Suite("MCDC requirements traceability")
struct MCDCTraceabilityTests {
    static var requirements: [MCDCRequirement] {
        [
            MCDCRequirement(
                id: "FS-FLAGS-RW-01",
                behavior: "read with write or append selects readWrite mode",
                evidenceCount: { FlagsMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "FS-FLAGS-RW-02",
                behavior: "mode selection propagates to descriptor permissions",
                evidenceCount: { FlagsMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "IO-ERRNO-WB-01",
                behavior: "platform busy codes map to wouldBlock without cross-aliasing",
                evidenceCount: { ErrnoMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "NET-SOCK-MASK-01",
                behavior: "async progress codes recognized per platform",
                evidenceCount: { SocketMaskMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "NET-SOCK-CONN-01",
                behavior: "errno matrix drives ready, wouldBlock, and throw outcomes",
                evidenceCount: { TryConnectMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "NET-SOCK-CONN-02",
                behavior: "darwin and linux refusals both throw",
                evidenceCount: { TryConnectMCDCTests.parityShielding().keepTrue.count }),
            MCDCRequirement(
                id: "FS-LIFE-EOF-01",
                behavior: "EOF distinguishes drained reads with the rest shielded",
                evidenceCount: { LifecycleMCDCTests.pairCount() }),
            MCDCRequirement(
                id: "FS-FLOCK-01",
                behavior: "contended nonblocking acquire fails while blocking succeeds",
                evidenceCount: { FlockMCDCTests.decision.maskingPairs().count }),
            MCDCRequirement(
                id: "NET-ADDR-01",
                behavior: "parser accepts boundary forms and rejects malformed input",
                evidenceCount: { AddressMCDCTests.decision.maskingPairs().count }),
        ]
    }

    static var suiteClaims: [String] {
        FlagsMCDCTests.requirementIDs
            + ErrnoMCDCTests.requirementIDs
            + SocketMaskMCDCTests.requirementIDs
            + TryConnectMCDCTests.requirementIDs
            + LifecycleMCDCTests.requirementIDs
            + FlockMCDCTests.requirementIDs
            + AddressMCDCTests.requirementIDs
    }

    @Test("Every registered requirement has covering evidence")
    func requirementsCovered() {
        for req in Self.requirements {
            #expect(req.evidenceCount() > 0, "Requirement \(req.id) has no covering evidence: \(req.behavior)")
        }
    }

    @Test("Registry and suite claims agree in both directions")
    func registryAgrees() {
        let registered = Set(Self.requirements.map { $0.id })
        #expect(registered.count == Self.requirements.count)
        let claimed = Set(Self.suiteClaims)
        for id in claimed.sorted() {
            #expect(registered.contains(id), "Suite claims unregistered requirement \(id)")
        }
        for req in Self.requirements {
            #expect(claimed.contains(req.id), "Registered requirement \(req.id) claimed by no suite")
        }
    }
}
