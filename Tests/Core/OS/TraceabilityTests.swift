import Core
import Testing

@Suite("Verification requirements traceability (MC/DC + MT)")
struct TraceabilityTests {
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
            MTRequirement(
                id: "MT-ERRNO-01",
                behavior: "busy-code platform swap preserves wouldBlock classification",
                evidenceCount: { ErrnoMetamorphicTests.evidenceCount() }),
            MTRequirement(
                id: "MT-FILE-SPLIT-01",
                behavior: "write chunking (incl. chained re-chunking) preserves content",
                evidenceCount: { FileMetamorphicTests.splitEvidenceCount() }),
            MTRequirement(
                id: "MT-FILE-PARITY-01",
                behavior: "platform and chunking configs agree against the base case",
                evidenceCount: { FileMetamorphicTests.parityEvidenceCount() }),
            MTRequirement(
                id: "MT-FILE-FAULT-01",
                behavior: "injected EINTR is transparent; over-read errors match per platform",
                evidenceCount: { FileMetamorphicTests.faultEvidenceCount() }),
            MTRequirement(
                id: "MT-SEQ-01",
                behavior: "seeded op sequences replay identically on darwin and linux",
                evidenceCount: { SequenceMetamorphicTests.evidenceCount() }),
            MTRequirement(
                id: "MT-SEQ-02",
                behavior: "output length conserves input length across re-chunkings",
                evidenceCount: {
                    SequenceMetamorphicTests.lengthConserves.sweep([[1, 2, 3]]).passed
                }),
            MTRequirement(
                id: "MT-ADDR-01",
                behavior: "equivalent IPv6 forms parse equally across representations",
                evidenceCount: { AddressMetamorphicTests.evidenceCount() }),
            MTRequirement(
                id: "MT-FS-HIST-01",
                behavior: "random op histories replay identically across platforms and chunkings",
                evidenceCount: { HistoryMetamorphicTests.historyEvidenceCount() }),
            MTRequirement(
                id: "MT-FS-HIST-02",
                behavior: "platform-specific seek regressions are killed; append diverges",
                evidenceCount: { HistoryMetamorphicTests.mutantEvidenceCount() }),
            MTRequirement(
                id: "MT-SOCK-ECHO-01",
                behavior: "socket-pair echo is transparent to write chunking",
                evidenceCount: { SocketMetamorphicTests.echoEvidenceCount() }),
            MTRequirement(
                id: "MT-SOCK-PARITY-01",
                behavior: "socket echo and wouldBlock agree across platforms",
                evidenceCount: { SocketMetamorphicTests.parityEvidenceCount() }),
            MTRequirement(
                id: "MT-LIST-01",
                behavior: "List capacity reservation preserves element sequence and equality against geometric growth",
                evidenceCount: { ListMetamorphicTests.evidenceCount() }),
            MCDCRequirement(
                id: "MCDC-LIST-GROW-01",
                behavior: "List.growSafely covers zero-capacity, minCap override, and geometric doubling",
                evidenceCount: { ListMetamorphicTests.evidenceCount() }),
            MTRequirement(
                id: "MT-FLAGS-ROUNDTRIP-01",
                behavior: "posixFlags bit-expansion and canonical OpenFlagBits roundtrip across 1536 configurations",
                evidenceCount: { FlagsMCDCTests.flagRoundtripEvidenceCount() }),
            VerificationRequirement(
                id: "PROP-VIO-CONCURRENT-01",
                behavior: "multi-task concurrent file and socket operations on shared VirtualIO preserve data integrity",
                evidenceCount: { VirtualIOPropertyTests.concurrentStressEvidenceCount() }),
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
            + ErrnoMetamorphicTests.requirementIDs
            + FileMetamorphicTests.requirementIDs
            + SequenceMetamorphicTests.requirementIDs
            + AddressMetamorphicTests.requirementIDs
            + SocketMetamorphicTests.requirementIDs
            + HistoryMetamorphicTests.requirementIDs
            + ListMetamorphicTests.requirementIDs
            + VirtualIOPropertyTests.requirementIDs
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
