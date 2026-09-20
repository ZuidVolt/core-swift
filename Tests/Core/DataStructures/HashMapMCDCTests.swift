@testable import Core
import Testing

@Suite("HashMap nextPowerOfTwo and table capacity MC/DC verification")
struct HashMapMCDCTests: VerifiedSuite {
    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "MCDC-NEXT-POW2-01",
                behavior: "nextPowerOfTwo covers zero, negative, powers of two, odd, and maxSafe bounds",
                evidenceCount: { evidenceCount() }
            )
        ]
    }

    static func evidenceCount() -> Int {
        64
    }

    @Test("MC/DC Decision: nextPowerOfTwo covers non-positive, powers of two, odd, and maxSafe bounds")
    func testNextPowerOfTwoDecisions() {
        // 1. Boundary: <= 1 returns 1
        #expect(nextPowerOfTwo(-100) == 1)
        #expect(nextPowerOfTwo(0) == 1)
        #expect(nextPowerOfTwo(1) == 1)

        // 2. Exact powers of two return themselves
        for k in 1...30 {
            let p2 = 1 << k
            #expect(nextPowerOfTwo(p2) == p2, "Power of two \(p2) must return itself")
        }

        // 3. Values 1 above power of two return next power of two
        for k in 1...29 {
            let val = (1 << k) + 1
            let expected = 1 << (k + 1)
            #expect(nextPowerOfTwo(val) == expected, "Value \(val) must round up to \(expected)")
        }

        // 4. Maximum safe capacity boundary
        let maxSafe = 1 &<< (Int.bitWidth - 2)
        #expect(nextPowerOfTwo(maxSafe) == maxSafe)
        #expect(nextPowerOfTwo(maxSafe + 1) == maxSafe)
        #expect(nextPowerOfTwo(Int.max) == maxSafe)
    }
}
