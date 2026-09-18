import CZ3
import SwiftZ3

@testable import Core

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

    // Prove H2 tag is disjoint from Empty, Sentinel, and Deleted control bytes
    static func verifyH2TagDisjointness() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let hash = context.makeBitVector64Const(name: "hash")
        let mask7 = context.makeBitVector64Val(0x7F)
        let h2 = hash & mask7

        let ctrlEmpty = context.makeBitVector64Val(0x80)
        let ctrlSentinel = context.makeBitVector64Val(0xFE)
        let ctrlDeleted = context.makeBitVector64Val(0xFF)
        let maxH2 = context.makeBitVector64Val(127)

        let solver = context.makeSolver()

        // Theorem 1: H2 is always <= 127
        solver.push()
        solver.assert(!h2.ule(maxH2))
        verify(solver.check() == .unsatisfiable, "Found counterexample where H2 > 127")
        solver.pop()

        // Theorem 2: H2 can never equal CTRL_EMPTY (0x80)
        solver.push()
        solver.assert(h2 == ctrlEmpty)
        verify(solver.check() == .unsatisfiable, "Found counterexample where H2 == CTRL_EMPTY")
        solver.pop()

        // Theorem 3: H2 can never equal CTRL_SENTINEL (0xFE)
        solver.push()
        solver.assert(h2 == ctrlSentinel)
        verify(solver.check() == .unsatisfiable, "Found counterexample where H2 == CTRL_SENTINEL")
        solver.pop()

        // Theorem 4: H2 can never equal CTRL_DELETED (0xFF)
        solver.push()
        solver.assert(h2 == ctrlDeleted)
        verify(solver.check() == .unsatisfiable, "Found counterexample where H2 == CTRL_DELETED")
        solver.pop()
    }

    // Prove power-of-two bitwise capacity masking equals modulo
    static func verifyBitwiseCapacityMasking() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let val = context.makeBitVector64Const(name: "val")
        let k = context.makeBitVector64Const(name: "k")  // power in 4...16 (capacity 16...65536)

        let four = context.makeBitVector64Val(4)
        let sixteen = context.makeBitVector64Val(16)
        let one = context.makeBitVector64Val(1)

        let solver = context.makeSolver()
        solver.assert(k.uge(four) && k.ule(sixteen))

        let capacity = one << k
        let mask = capacity - one

        let bitwiseResult = val & mask
        let moduloResult = val.urem(capacity)

        // Theorem: val & (capacity - 1) == val % capacity for all power-of-two capacities
        solver.assert(bitwiseResult != moduloResult)
        verify(solver.check() == .unsatisfiable, "Found counterexample where bitwise mask != modulo")
    }

    // Prove triangular probe sequence generates full permutation for 16-group table
    static func verifyTriangularProbingPermutation() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let numGroupsVal: UInt64 = 16
        let numGroups = context.makeBitVector64Val(numGroupsVal)
        let startGroup = context.makeBitVector64Const(name: "startGroup")

        let solver = context.makeSolver()
        solver.assert(startGroup.ult(numGroups))

        // Compute triangular positions for steps 0..<16:
        // pos(step) = (startGroup + step * (step + 1) / 2) % 16
        var positions: [Z3BitVectorU64] = []
        for step in 0..<16 {
            let triangular = context.makeBitVector64Val(UInt64((step * (step + 1)) / 2))
            let pos = (startGroup + triangular).urem(numGroups)
            positions.append(pos)
        }

        // Theorem: All 16 positions are pairwise distinct (full permutation, zero premature cycles)
        for i in 0..<16 {
            for j in (i + 1)..<16 {
                solver.push()
                solver.assert(positions[i] == positions[j])
                verify(
                    solver.check() == .unsatisfiable,
                    "Found collision in triangular probing between step \(i) and step \(j)")
                solver.pop()
            }
        }
    }
}
