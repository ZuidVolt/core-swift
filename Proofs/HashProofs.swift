import SwiftZ3

enum HashVerification: ProofSuite {
    static let suiteName = "SwissTable & SIMD Hash Verification"
    static let cases: [ProofCase] = [
        ("Prove H2 tag is disjoint from Empty, Sentinel, and Deleted control bytes", verifyH2TagDisjointness),
        ("Prove power-of-two bitwise capacity masking equals modulo", verifyBitwiseCapacityMasking),
        (
            "Prove triangular probe sequence generates full permutation for 16-group table",
            verifyTriangularProbingPermutation
        ),
    ]

    static func verifyH2TagDisjointness() {
        let (context, solver) = proofContext()

        let hash = context.bv64("hash")
        let mask7 = context.bv64(0x7F)
        let h2 = hash & mask7

        let ctrlEmpty = context.bv64(0x80)
        let ctrlSentinel = context.bv64(0xFE)
        let ctrlDeleted = context.bv64(0xFF)
        let maxH2 = context.bv64(127)

        // Theorem 1: H2 is always <= 127
        solver.byContra(h2 <= maxH2, "Found counterexample where H2 > 127")

        // Theorem 2: H2 can never equal CTRL_EMPTY (0x80)
        solver.refute(h2 == ctrlEmpty, "Found counterexample where H2 == CTRL_EMPTY")

        // Theorem 3: H2 can never equal CTRL_SENTINEL (0xFE)
        solver.refute(h2 == ctrlSentinel, "Found counterexample where H2 == CTRL_SENTINEL")

        // Theorem 4: H2 can never equal CTRL_DELETED (0xFF)
        solver.refute(h2 == ctrlDeleted, "Found counterexample where H2 == CTRL_DELETED")
    }

    static func verifyBitwiseCapacityMasking() {
        for power: UInt64 in 4...16 {
            verifyMaskingForPower(power)
        }
    }

    private static func verifyMaskingForPower(_ power: UInt64) {
        let (context, solver) = proofContext()

        let val = context.bv64("val")
        let capacity = context.bv64(1 << power)
        let mask = capacity - context.bv64(1)

        let bitwiseResult = val & mask
        let moduloResult = val % capacity

        // Theorem: val & (capacity - 1) == val % capacity for this power-of-two capacity
        solver.refute(
            bitwiseResult != moduloResult,
            "Found counterexample where bitwise mask != modulo (k=\(power))")
    }

    static func verifyTriangularProbingPermutation() {
        let (context, solver) = proofContext()

        let numGroupsVal: UInt64 = 16
        let numGroups = context.bv64(numGroupsVal)
        let startGroup = context.bv64("startGroup")

        solver.have(startGroup < numGroups)

        // Compute triangular positions for steps 0..<16:
        // pos(step) = (startGroup + step * (step + 1) / 2) % 16
        var positions: [Z3BitVectorU64] = []
        for step in 0..<16 {
            let triangular = context.bv64(UInt64((step * (step + 1)) / 2))
            let pos = (startGroup + triangular) % numGroups
            positions.append(pos)
        }

        // Theorem: All 16 positions are pairwise distinct (full permutation, zero premature cycles)
        for i in 0..<16 {
            for j in (i + 1)..<16 {
                solver.refute(
                    positions[i] == positions[j],
                    "Found collision in triangular probing between step \(i) and step \(j)")
            }
        }
    }
}
