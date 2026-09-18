import SwiftZ3

enum AlignmentVerification: ProofSuite {
    static let suiteName = "SMT Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove branchless alignment theorems using Z3 64-bit BitVectors", verifyAlignmentMath)
    ]

    static func verifyAlignmentMath() {
        let (context, solver) = proofContext()

        // 64-bit BitVector domain: symbolic address and power exponent k
        let addr = context.bv64("addr")
        let k = context.bv64("k")

        // Invariant bounds: alignment power k in 0...6 (alignments 1, 2, 4, 8, 16, 32, 64)
        let zero = context.bv64(0)
        let six = context.bv64(6)
        let kRange = k >= zero && k <= six

        let one = context.bv64(1)
        let align = one << k
        let mask = align - one

        // Address calculation: aligned = (addr + mask) & ~mask
        let aligned = (addr + mask) & ~mask

        // Precondition: addr + mask does not overflow the 64-bit address space
        let noOverflow = (addr + mask) >= addr

        solver.have(kRange)
        solver.have(noOverflow)

        // Theorem 1: Is aligned always >= addr (monotonic advance)?
        solver.byContra(aligned >= addr, "Found counterexample where aligned < addr")

        // Theorem 2: Are the lowest k bits of aligned always zero (aligned is multiple of align)?
        let lowBits = aligned & mask
        solver.byContra(lowBits == zero, "Found counterexample where aligned is not a multiple of align")

        // Theorem 3: Is minimal padding strictly less than alignment?
        let padding = aligned - addr
        solver.byContra(padding < align, "Found counterexample where padding >= align")

        // Theorem 4: Equivalence to CoreCxx CRArena padding formula:
        // CoreCxx calculates: padding = (align - (addr & mask)) & mask
        let cxxPadding = (align - (addr & mask)) & mask
        let cxxAligned = addr + cxxPadding
        solver.byContra(
            cxxAligned == aligned,
            "Found counterexample where CoreCxx padding does not match bit-mask alignment")
    }
}

enum AlignmentSATVerification: ProofSuite {
    static let suiteName = "SMT SAT Reachability & Boundary Proofs"
    static let cases: [ProofCase] = [
        ("Prove 64-bit overflow boundary condition is satisfiable", testOverflowBoundarySAT),
        ("Prove non-power-of-two alignment failure is satisfiable", testNonPowerOfTwoFailureSAT),
    ]

    static func testOverflowBoundarySAT() {
        let (context, solver) = proofContext()

        let addr = context.bv64("addr")
        let k = context.bv64("k")
        let zero = context.bv64(0)
        let one = context.bv64(1)
        let six = context.bv64(6)

        let kRange = k >= zero && k <= six
        let align = one << k
        let mask = align - one

        // Condition where addr + mask wraps around the 64-bit boundary
        let overflow = (addr + mask) < addr

        solver.have(kRange)
        solver.have(overflow)

        solver.proveSat(
            "Address overflow boundary must be satisfiable near 2^64",
            "Expected satisfying model for 64-bit overflow boundary")
    }

    static func testNonPowerOfTwoFailureSAT() {
        let (context, solver) = proofContext()

        let addr = context.bv64("addr")
        let n = context.bv64("n")
        let zero = context.bv64(0)
        let one = context.bv64(1)
        let hundred = context.bv64(100)

        // n is not a power of two: (n & (n - 1)) != 0, and bounded in 2...100
        let notPowerOfTwo = !((n & (n - one)) == zero)
        let inRange = n > one && n <= hundred

        // If someone naively attempts power-of-two bit masking with non-power-of-two n:
        let mask = n - one
        let naiveAligned = (addr + mask) & ~mask

        // Check if the resulting address fails to be a multiple of n (rem != 0)
        let rem = naiveAligned % n
        let notAligned = !(rem == zero)

        solver.have(inRange)
        solver.have(notPowerOfTwo)
        solver.have(notAligned)

        solver.proveSat(
            "Must be satisfiable: proves naive bitmasking fails for non-power-of-two values",
            "Expected counterexample model for non-power-of-two alignment")
    }
}
