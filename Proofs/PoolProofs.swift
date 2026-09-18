import SwiftZ3

enum PoolVerification: ProofSuite {
    static let suiteName = "Pool Allocator Formal Verification"
    static let cases: [ProofCase] = [
        (
            "Prove that distinct pool blocks are strictly pairwise disjoint (no memory overlap)",
            verifyPoolDisjointness
        ),
        ("Prove that all pool blocks preserve hardware alignment invariants", verifyPoolAlignmentPreservation),
    ]

    static func verifyPoolDisjointness() {
        let (context, solver) = proofContext()

        let base = context.bv64("base")
        let blockSize = context.bv64("blockSize")

        // Precondition 1: blockSize >= 8
        let minBlockSize = context.bv64(8)
        solver.have(blockSize >= minBlockSize)

        // Inductive Step: Block i and Block i + 1
        let startI = base
        let endI = startI + blockSize
        let startNext = startI + blockSize
        let endNext = startNext + blockSize

        // Precondition 2: No address overflow
        solver.have(endNext >= startI)

        // Theorem 1: Consecutive blocks abut with exact equality (end_i == start_{i+1})
        solver.byContra(endI == startNext, "Found counterexample where adjacent blocks do not abut exactly")

        // Theorem 2: For any non-adjacent block j at stride offset >= blockSize, end_i <= start_j
        let stride = context.bv64("stride")
        let startJ = startI + stride
        solver.have(stride >= blockSize)
        solver.have(startJ >= startI)  // No address space wraparound

        solver.refute(startJ < endI, "Found counterexample where pool blocks overlap with stride >= blockSize")
    }

    static func verifyPoolAlignmentPreservation() {
        let (context, solver) = proofContext()

        let base = context.bv64("base")
        let i = context.bv64("i")
        let k = context.bv64("k")
        let m = context.bv64("m")

        let zero = context.bv64(0)
        let one = context.bv64(1)
        let six = context.bv64(6)  // Alignments 1, 2, 4, 8, 16, 32, 64

        // Precondition 1: Alignment power k in 0...6
        solver.have(k >= zero && k <= six)
        let align = one << k
        let mask = align - one

        // Precondition 2: Base address is aligned to align (lowest k bits are zero)
        solver.have((base & mask) == zero)

        // Precondition 3: Block size is a non-zero multiple of align: blockSize = m * align (m >= 1)
        solver.have(m > zero)
        let blockSize = m * align

        // Precondition 4: No address overflow
        let offset = i * blockSize
        solver.have((base + offset) >= base)

        // Address of block i: addr_i = base + i * blockSize
        let blockAddr = base + offset

        // Theorem: blockAddr is guaranteed to be aligned to align: (blockAddr & mask) == 0
        solver.byContra((blockAddr & mask) == zero, "Found counterexample where block address is not aligned")
    }
}
