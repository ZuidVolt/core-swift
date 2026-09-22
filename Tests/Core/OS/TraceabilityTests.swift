import Core
import Testing

/// Central traceability gate for all verified suites (MC/DC, Metamorphic, Property, Boundary).
///
/// Discovers requirements directly from each conforming `VerifiedSuite`, eliminating
/// manual duplicate registries and error-prone `suiteClaims` arrays.
@Suite("Verification requirements traceability (MC/DC + MT + Property)")
struct TraceabilityTests {
    static let suites: [any VerifiedSuite.Type] = [
        FlagsMCDCTests.self,
        ErrnoMCDCTests.self,
        SocketMaskMCDCTests.self,
        TryConnectMCDCTests.self,
        LifecycleMCDCTests.self,
        FlockMCDCTests.self,
        AddressMCDCTests.self,
        ErrnoMetamorphicTests.self,
        FileMetamorphicTests.self,
        SequenceMetamorphicTests.self,
        AddressMetamorphicTests.self,
        SocketMetamorphicTests.self,
        HistoryMetamorphicTests.self,
        FSDeduplicationTests.self,
        ListMetamorphicTests.self,
        HashMapMCDCTests.self,
        PathSpanVerificationTests.self,
        VirtualIOPropertyTests.self,
        BufferedReaderMetamorphicTests.self,
        PipeBlockingMCDCTests.self,
        PipeEmptyReadMetamorphicTests.self,
        DeadlineReadTests.self,
        ChildWaitAsyncTests.self,
        EnvOverloadAgreementTests.self,
    ]

    static var allRequirements: [VerificationRequirement] {
        suites.flatMap { $0.requirements }
    }

    @Test("Every registered requirement has covering evidence")
    func requirementsCovered() {
        for req in Self.allRequirements {
            let count = req.evidenceCount()
            #expect(count > 0, "Requirement \(req.id) has no covering evidence (count=\(count)): \(req.behavior)")
        }
    }

    @Test("Requirement IDs are globally unique across all suites")
    func uniqueRequirementIDs() {
        var seen = Set<String>()
        for req in Self.allRequirements {
            #expect(!seen.contains(req.id), "Duplicate requirement ID detected across suites: \(req.id)")
            seen.insert(req.id)
        }
        #expect(seen.count == Self.allRequirements.count)
    }

    @Test("All suites contribute requirements and non-empty requirementIDs")
    func suitesNonEmpty() {
        #expect(Self.suites.count == 24)
        for suite in Self.suites {
            #expect(!suite.requirements.isEmpty, "Suite \(suite) declared 0 requirements")
            #expect(!suite.requirementIDs.isEmpty, "Suite \(suite) synthesized empty requirementIDs")
        }
    }
}
