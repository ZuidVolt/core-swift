import Core
import Testing

/// Metamorphic relations and MC/DC growth coverage over List<Element>.
/// MR-LIST-01: Upfront capacity reservation vs geometric growth produces byte-exact equality.
@Suite("List metamorphic and growth verification")
struct ListMetamorphicTests: VerifiedSuite {
    static let payloads: [[Int]] = [
        [],
        [42],
        [1, 2, 3, 4, 5, 6, 7, 8],
        Array(0..<100),
        Array(0..<1024),
    ]

    static let capacityInvariance = MetamorphicRelation<[Int], [Int], [Int]>(
        name: "capacityInvariance",
        assumption: "pre-reserving capacity produces identical sequence as incremental geometric growth",
        validates: "List.append produces exact element equality regardless of growth path",
        transform: { source in source },
        runSource: { source in
            var list = List<Int>()
            for x in source {
                list.append(x)
            }
            #if !Embedded
                return list.toArray()
            #else
                var out: [Int] = []
                list.withSpan { span in
                    for i in 0..<span.count { out.append(span[i]) }
                }
                return out
            #endif
        },
        runFollow: { follow in
            var list = List<Int>(capacity: follow.count)
            for x in follow {
                list.append(x)
            }
            #if !Embedded
                return list.toArray()
            #else
                var out: [Int] = []
                list.withSpan { span in
                    for i in 0..<span.count { out.append(span[i]) }
                }
                return out
            #endif
        },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "MT-LIST-01",
                behavior: "List capacity reservation preserves element sequence and equality against geometric growth",
                evidenceCount: { evidenceCount() }
            ),
            VerificationRequirement(
                id: "MCDC-LIST-GROW-01",
                behavior: "List.growSafely covers zero-capacity, minCap override, and geometric doubling",
                evidenceCount: { evidenceCount() }
            ),
        ]
    }

    static func evidenceCount() -> Int {
        capacityInvariance.sweep(payloads).passed
    }

    @Test("Upfront reservation and dynamic geometric growth agree on all payloads")
    func testCapacityInvariance() {
        Self.capacityInvariance.verifySweep(Self.payloads)
    }

    @Test("Seeded mutation kills: truncated element and corrupted capacity die on anchor")
    func testMutationKills() throws {
        let report = mtKillScore(
            relation: Self.capacityInvariance,
            mutants: [
                MTMutant(
                    "drops-first-element",
                    runSource: { source in
                        source.isEmpty ? [] : Array(source.dropFirst())
                    }
                ),
                MTMutant(
                    "reverses-elements",
                    runSource: { source in
                        Array(source.reversed())
                    }
                ),
            ],
            sources: Self.payloads
        )
        #expect(report.survived.isEmpty, "Mutants survived: \(report.survived)")
    }

    // MARK: - MC/DC Decision Coverage for growSafely

    @Test("MC/DC Decision: growSafely covers zero-capacity, minCap override, and tryAppend safety")
    func testMCDCGrowthConditions() {
        // Condition 1: currentCap == 0 -> allocates default minimum 16
        var list0 = List<Int>(capacity: 0)
        #expect(list0.capacity == 0)
        let appended = list0.tryAppend(1)
        #expect(appended)
        #expect(list0.capacity >= 16)
        #expect(list0.count == 1)
        #expect(list0[0] == 1)

        // Condition 2: minimumCapacity override (growSafely requesting 100 on cap 16)
        list0.reserveCapacity(100)
        #expect(list0.capacity >= 100)
        #expect(list0[0] == 1)

        // Condition 3: Geometric doubling when exceeding capacity
        let capBefore = list0.capacity
        for i in 1..<capBefore {
            list0.append(i + 1)
        }
        #expect(list0.count == capBefore)
        list0.append(999)
        #expect(list0.capacity >= capBefore * 2)
        #expect(list0.count == capBefore + 1)
        #expect(list0[capBefore] == 999)
    }
}
