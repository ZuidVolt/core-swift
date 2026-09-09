import SwiftZ3
import Testing

@testable import Core
@testable import CoreCxx

@Suite("SMT Formal Verification")
struct AlignmentVerification {

    @Test("Prove branchless alignment theorems using Z3 64-bit BitVectors")
    func verifyAlignmentMath() {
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
        #expect(solver.check() == .unsatisfiable, "Found counterexample where aligned < addr")
        solver.pop()

        // Theorem 2: Are the lowest k bits of aligned always zero (aligned is multiple of align)?
        solver.push()
        let lowBits = aligned & mask
        solver.assert(!(lowBits == zero))
        #expect(solver.check() == .unsatisfiable, "Found counterexample where aligned is not a multiple of align")
        solver.pop()

        // Theorem 3: Is minimal padding strictly less than alignment?
        solver.push()
        let padding = aligned - addr
        solver.assert(!padding.ult(align))
        #expect(solver.check() == .unsatisfiable, "Found counterexample where padding >= align")
        solver.pop()

        // Theorem 4: Equivalence to CoreCxx CRArena padding formula:
        // CoreCxx calculates: padding = (align - (addr & mask)) & mask
        let cxxPadding = (align - (addr & mask)) & mask
        let cxxAligned = addr + cxxPadding
        solver.push()
        solver.assert(!(cxxAligned == aligned))
        #expect(
            solver.check() == .unsatisfiable,
            "Found counterexample where CoreCxx padding does not match bit-mask alignment"
        )
        solver.pop()
    }
}

@Suite("SMT SAT Reachability & Boundary Proofs")
struct AlignmentSATVerification {

    @Test("Prove zero-padding condition is satisfiable (already aligned addresses)")
    func testZeroPaddingSAT() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let addr = context.makeBitVector64Const(name: "addr")
        let k = context.makeBitVector64Const(name: "k")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let six = context.makeBitVector64Val(6)

        let kRange = k.ugt(zero) && k.ule(six)  // Alignments 2, 4, 8, 16, 32, 64
        let align = one << k
        let mask = align - one
        let padding = (align - (addr & mask)) & mask

        let solver = context.makeSolver()
        solver.assert(kRange)
        solver.assert(padding == zero)

        let status = solver.check()
        #expect(status == .satisfiable, "Zero-padding condition must be satisfiable")
        #expect(solver.getModel() != nil, "Expected a valid satisfying model for zero padding")
    }

    @Test("Prove maximum alignment padding (align - 1) is satisfiable")
    func testMaxPaddingSAT() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let addr = context.makeBitVector64Const(name: "addr")
        let k = context.makeBitVector64Const(name: "k")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let six = context.makeBitVector64Val(6)

        let kRange = k.ugt(zero) && k.ule(six)
        let align = one << k
        let mask = align - one
        let padding = (align - (addr & mask)) & mask
        let maxPadding = align - one

        let solver = context.makeSolver()
        solver.assert(kRange)
        solver.assert(padding == maxPadding)

        let status = solver.check()
        #expect(status == .satisfiable, "Max-padding condition (align - 1) must be satisfiable")
        #expect(solver.getModel() != nil, "Expected a valid satisfying model for maximum padding")
    }

    @Test("Prove 64-bit overflow boundary condition is satisfiable")
    func testOverflowBoundarySAT() {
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
        #expect(status == .satisfiable, "Address overflow boundary must be satisfiable near 2^64")
        #expect(solver.getModel() != nil, "Expected satisfying model for 64-bit overflow boundary")
    }

    @Test("Prove non-power-of-two alignment failure is satisfiable")
    func testNonPowerOfTwoFailureSAT() {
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
        #expect(
            status == .satisfiable,
            "Must be satisfiable: proves naive bitmasking fails for non-power-of-two values"
        )
        #expect(solver.getModel() != nil, "Expected counterexample model for non-power-of-two alignment")
    }
}
