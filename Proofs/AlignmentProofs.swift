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
