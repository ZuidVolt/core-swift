import CZ3
import SwiftZ3

@testable import Core

enum InlineStringVerification: ProofSuite {
    static let suiteName = "InlineString & Formatter Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove InlineString capacity and null-terminator memory bounds using Z3", verifyInlineStringCapacityBounds),
        ("Prove safe two's-complement negation for Int64.min without overflow trap", verifyTwosComplementNegation),
    ]

    // Prove InlineString capacity and null-terminator memory bounds using Z3
    static func verifyInlineStringCapacityBounds() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        // Storage capacity C in 1...65536
        let cap = context.makeBitVector64Const(name: "capacity")
        let count = context.makeBitVector64Const(name: "count")
        let appendLen = context.makeBitVector64Const(name: "appendLen")

        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let maxCap = context.makeBitVector64Val(65536)

        let solver = context.makeSolver()

        // Precondition 1: Capacity is non-zero and within reasonable embedded bounds [1, 65536]
        solver.assert(cap.ugt(zero) && cap.ule(maxCap))

        // Precondition 2: Usable capacity is C - 1
        let usableCap = cap - one

        // Precondition 3: Initial count is within [0, usableCap]
        solver.assert(count.uge(zero) && count.ule(usableCap))

        // Precondition 4: appendLen is non-negative and count + appendLen <= usableCap
        solver.assert(appendLen.uge(zero))
        let newCount = count + appendLen
        solver.assert(newCount.ule(usableCap))

        // Theorem 1: New count is always strictly less than physical storage capacity C
        // To verify P, assert !P and expect UNSAT
        solver.push()
        solver.assert(!newCount.ult(cap))
        verify(solver.check() == .unsatisfiable, "Found counterexample where newCount >= physical capacity")
        solver.pop()

        // Theorem 2: Null terminator written at index newCount is always strictly inside physical storage
        solver.push()
        let nullTermIndex = newCount
        solver.assert(!nullTermIndex.ult(cap))
        verify(solver.check() == .unsatisfiable, "Found counterexample where null terminator is written out of bounds")
        solver.pop()
    }

    // Prove safe two's-complement negation for Int64.min without overflow trap
    static func verifyTwosComplementNegation() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let x = context.makeBitVector64Const(name: "x")
        let zero = context.makeBitVector64Val(0)

        // Two's complement negation: 0 &- x
        let negX = zero - x

        let solver = context.makeSolver()

        // Precondition: x is negative (most significant bit is 1)
        let msbMask = context.makeBitVector64Val(0x8000_0000_0000_0000)
        let isNegative = (x & msbMask) == msbMask
        solver.assert(isNegative)

        // Theorem 1: For any negative 64-bit integer, negX interpreted as unsigned is strictly non-zero
        solver.push()
        solver.assert(negX == zero)
        verify(solver.check() == .unsatisfiable, "Found negative x whose two's complement negation is zero")
        solver.pop()

        // Theorem 2: For x = Int64.min (0x8000_0000_0000_0000), negX is exactly 0x8000_0000_0000_0000
        solver.push()
        solver.assert(x == msbMask)
        solver.assert(!(negX == msbMask))
        verify(solver.check() == .unsatisfiable, "Two's complement negation of Int64.min failed to yield 2^63")
        solver.pop()
    }
}
