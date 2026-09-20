import Core
import Testing

/// Metamorphic relations over Net.Address parsing (production oracle).
/// MR-MA-01: compressed-vs-full IPv6 equivalence; hex-case insensitivity;
/// malformed inputs filter (parse verdict agreement is covered by MC/DC).
@Suite("Net.Address parse metamorphic relations")
struct AddressMetamorphicTests: VerifiedSuite {
    static let equivalence = MetamorphicRelation<String, String, Net.Address?>(
        name: "ipv6FormEquivalence",
        assumption: "compressed and full IPv6 forms name the same address",
        validates: "parser form-invariance",
        transform: { source in
            switch source {
            case "::1": return "0:0:0:0:0:0:0:1"
            case "0:0:0:0:0:0:0:1": return "::1"
            case "fe80::1": return "FE80::1"
            default: return nil
            }
        },
        runSource: { source in Net.Address.parseIPv6(source, port: 0) },
        runFollow: { follow in Net.Address.parseIPv6(follow, port: 0) },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "MT-ADDR-01",
                behavior: "equivalent IPv6 forms parse equally across representations",
                evidenceCount: { evidenceCount() }
            )
        ]
    }

    static func evidenceCount() -> Int {
        equivalence.sweep(["::1"]).passed
    }

    @Test("Equivalent forms parse equally; unknown forms filter")
    func formEquivalence() {
        Self.equivalence.verifySweep(
            ["::1", "0:0:0:0:0:0:0:1", "fe80::1", "not an addr"],
            expectFiltered: 1)
    }

    @Test("Seeded parser mutants are killed")
    func mutationKills() {
        let report = mtKillScore(
            relation: Self.equivalence,
            mutants: [
                MTMutant(
                    "nil-if-compressed",
                    runSource: { source in
                        source.contains("::") ? nil : Net.Address.parseIPv6(source, port: 0)
                    }
                ),
                MTMutant("stuck-nil", runSource: { _ in nil }),
            ],
            sources: ["::1", "fe80::1"])
        #expect(report.killed.count == 2, "\(report.testDescription)")
    }
}
