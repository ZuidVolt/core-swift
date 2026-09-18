import CZ3
import SwiftZ3

@testable import Core

enum PoolVerification: ProofSuite {
    static let suiteName = "Pool Allocator Formal Verification"
    static let cases: [ProofCase] = [
        (
            "Prove that distinct pool blocks are strictly pairwise disjoint (no memory overlap)",
            verifyPoolDisjointness
        ),
        ("Prove that all pool blocks preserve hardware alignment invariants", verifyPoolAlignmentPreservation),
    ]

    // Prove that distinct pool blocks are strictly pairwise disjoint (no memory overlap)
    static func verifyPoolDisjointness() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let base = context.makeBitVector64Const(name: "base")
        let blockSize = context.makeBitVector64Const(name: "blockSize")

        let solver = context.makeSolver()

        // Precondition 1: blockSize >= 8
        let minBlockSize = context.makeBitVector64Val(8)
        solver.assert(blockSize.uge(minBlockSize))

        // Inductive Step: Block i and Block i + 1
        let startI = base
        let endI = startI + blockSize
        let startNext = startI + blockSize
        let endNext = startNext + blockSize

        // Precondition 2: No address overflow
        solver.assert(endNext.uge(startI))

        // Theorem 1: Consecutive blocks abut with exact equality (end_i == start_{i+1})
        solver.push()
        solver.assert(!(endI == startNext))
        verify(solver.check() == .unsatisfiable, "Found counterexample where adjacent blocks do not abut exactly")
        solver.pop()

        // Theorem 2: For any non-adjacent block j at stride offset >= blockSize, end_i <= start_j
        let stride = context.makeBitVector64Const(name: "stride")
        let startJ = startI + stride
        solver.assert(stride.uge(blockSize))
        solver.assert(startJ.uge(startI))  // No address space wraparound

        // Assert !P: startJ < endI, expect UNSAT
        solver.push()
        solver.assert(startJ.ult(endI))
        verify(
            solver.check() == .unsatisfiable, "Found counterexample where pool blocks overlap with stride >= blockSize")
        solver.pop()
    }

    // Prove that all pool blocks preserve hardware alignment invariants
    static func verifyPoolAlignmentPreservation() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let base = context.makeBitVector64Const(name: "base")
        let i = context.makeBitVector64Const(name: "i")
        let k = context.makeBitVector64Const(name: "k")
        let m = context.makeBitVector64Const(name: "m")

        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let six = context.makeBitVector64Val(6)  // Alignments 1, 2, 4, 8, 16, 32, 64

        let solver = context.makeSolver()

        // Precondition 1: Alignment power k in 0...6
        solver.assert(k.uge(zero) && k.ule(six))
        let align = one << k
        let mask = align - one

        // Precondition 2: Base address is aligned to align (lowest k bits are zero)
        solver.assert((base & mask) == zero)

        // Precondition 3: Block size is a non-zero multiple of align: blockSize = m * align (m >= 1)
        solver.assert(m.ugt(zero))
        let blockSize = m * align

        // Precondition 4: No address overflow
        let offset = i * blockSize
        solver.assert((base + offset).uge(base))

        // Address of block i: addr_i = base + i * blockSize
        let blockAddr = base + offset

        // Theorem: blockAddr is guaranteed to be aligned to align: (blockAddr & mask) == 0
        // To verify P, assert !P and expect UNSAT
        solver.push()
        solver.assert(!((blockAddr & mask) == zero))
        verify(solver.check() == .unsatisfiable, "Found counterexample where block address is not aligned")
        solver.pop()
    }
}
