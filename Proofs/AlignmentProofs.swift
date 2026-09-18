import SwiftZ3

@testable import Core

enum AlignmentVerification: ProofSuite {
    static let suiteName = "SMT Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove branchless alignment theorems using Z3 64-bit BitVectors", verifyAlignmentMath)
    ]

    // Prove branchless alignment theorems using Z3 64-bit BitVectors
    static func verifyAlignmentMath() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        // 64-bit BitVector domain: symbolic address and power exponent k
        let addr = context.makeBitVector64Const(name: "addr")
        let k = context.makeBitVector64Const(name: "k")

        // Invariant bounds: alignment power k in 0...6 (alignments 1, 2, 4, 8, 16, 32, 64)
        let zero = context.makeBitVector64Val(0)
        let six = context.makeBitVector64Val(6)
        let kRange = k.uge(zero) && k.ule(six)

        let one = context.makeBitVector64Val(1)
        let align = one << k
        let mask = align - one

        // Address calculation: aligned = (addr + mask) & ~mask
        let aligned = (addr + mask) & ~mask

        // Precondition: addr + mask does not overflow the 64-bit address space
        let noOverflow = (addr + mask).uge(addr)

        let solver = context.makeSolver()
        solver.assert(kRange)
        solver.assert(noOverflow)

        // Theorem 1: Is aligned always >= addr (monotonic advance)?
        // To prove P, assert !P and verify UNSAT (no counterexample exists)
        solver.push()
        solver.assert(!aligned.uge(addr))
        verify(solver.check() == .unsatisfiable, "Found counterexample where aligned < addr")
        solver.pop()

        // Theorem 2: Are the lowest k bits of aligned always zero (aligned is multiple of align)?
        solver.push()
        let lowBits = aligned & mask
        solver.assert(!(lowBits == zero))
        verify(solver.check() == .unsatisfiable, "Found counterexample where aligned is not a multiple of align")
        solver.pop()

        // Theorem 3: Is minimal padding strictly less than alignment?
        solver.push()
        let padding = aligned - addr
        solver.assert(!padding.ult(align))
        verify(solver.check() == .unsatisfiable, "Found counterexample where padding >= align")
        solver.pop()

        // Theorem 4: Equivalence to CoreCxx CRArena padding formula:
        // CoreCxx calculates: padding = (align - (addr & mask)) & mask
        let cxxPadding = (align - (addr & mask)) & mask
        let cxxAligned = addr + cxxPadding
        solver.push()
        solver.assert(!(cxxAligned == aligned))
        verify(
            solver.check() == .unsatisfiable,
            "Found counterexample where CoreCxx padding does not match bit-mask alignment")
        solver.pop()
    }
}

enum AlignmentSATVerification: ProofSuite {
    static let suiteName = "SMT SAT Reachability & Boundary Proofs"
    static let cases: [ProofCase] = [
        ("Prove 64-bit overflow boundary condition is satisfiable", testOverflowBoundarySAT),
        ("Prove non-power-of-two alignment failure is satisfiable", testNonPowerOfTwoFailureSAT),
    ]

    // Prove 64-bit overflow boundary condition is satisfiable
    static func testOverflowBoundarySAT() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let addr = context.makeBitVector64Const(name: "addr")
        let k = context.makeBitVector64Const(name: "k")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let six = context.makeBitVector64Val(6)

        let kRange = k.uge(zero) && k.ule(six)
        let align = one << k
        let mask = align - one

        // Condition where addr + mask wraps around the 64-bit boundary
        let overflow = (addr + mask).ult(addr)

        let solver = context.makeSolver()
        solver.assert(kRange)
        solver.assert(overflow)

        let status = solver.check()
        verify(status == .satisfiable, "Address overflow boundary must be satisfiable near 2^64")
        verify(solver.getModel() != nil, "Expected satisfying model for 64-bit overflow boundary")
    }

    // Prove non-power-of-two alignment failure is satisfiable
    static func testNonPowerOfTwoFailureSAT() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let addr = context.makeBitVector64Const(name: "addr")
        let n = context.makeBitVector64Const(name: "n")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let hundred = context.makeBitVector64Val(100)

        // n is not a power of two: (n & (n - 1)) != 0, and bounded in 2...100
        let notPowerOfTwo = !((n & (n - one)) == zero)
        let inRange = n.ugt(one) && n.ule(hundred)

        // If someone naively attempts power-of-two bit masking with non-power-of-two n:
        let mask = n - one
        let naiveAligned = (addr + mask) & ~mask

        // Check if the resulting address fails to be a multiple of n (rem != 0)
        let rem = context.makeBvURem(naiveAligned, n)
        let notAligned = !(rem == zero)

        let solver = context.makeSolver()
        solver.assert(inRange)
        solver.assert(notPowerOfTwo)
        solver.assert(notAligned)

        let status = solver.check()
        verify(status == .satisfiable, "Must be satisfiable: proves naive bitmasking fails for non-power-of-two values")
        verify(solver.getModel() != nil, "Expected counterexample model for non-power-of-two alignment")
    }
}
