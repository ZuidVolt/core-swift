import SwiftZ3

enum InlineStringVerification: ProofSuite {
    static let suiteName = "InlineString & Formatter Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove InlineString capacity and null-terminator memory bounds using Z3", verifyInlineStringCapacityBounds),
        ("Prove safe two's-complement negation for Int64.min without overflow trap", verifyTwosComplementNegation),
    ]

    static func verifyInlineStringCapacityBounds() {
        let (context, solver) = proofContext()

        // Storage capacity C in 1...65536
        let cap = context.bv64("capacity")
        let count = context.bv64("count")
        let appendLen = context.bv64("appendLen")

        let zero = context.bv64(0)
        let one = context.bv64(1)
        let maxCap = context.bv64(65536)

        // Precondition 1: Capacity is non-zero and within reasonable embedded bounds [1, 65536]
        solver.have(cap > zero && cap <= maxCap)

        // Precondition 2: Usable capacity is C - 1
        let usableCap = cap - one

        // Precondition 3: Initial count is within [0, usableCap]
        solver.have(count >= zero && count <= usableCap)

        // Precondition 4: appendLen is non-negative and count + appendLen <= usableCap
        solver.have(appendLen >= zero)
        let newCount = count + appendLen
        solver.have(newCount <= usableCap)

        // Theorem 1: New count is always strictly less than physical storage capacity C
        solver.byContra(newCount < cap, "Found counterexample where newCount >= physical capacity")

        // Theorem 2: Null terminator written at index newCount is always strictly inside physical storage
        let nullTermIndex = newCount
        solver.byContra(nullTermIndex < cap, "Found counterexample where null terminator is written out of bounds")
    }

    static func verifyTwosComplementNegation() {
        let (context, solver) = proofContext()

        let x = context.bv64("x")
        let zero = context.bv64(0)

        // Two's complement negation: 0 &- x
        let negX = zero - x

        // Precondition: x is negative (most significant bit is 1)
        let msbMask = context.bv64(0x8000_0000_0000_0000)
        let isNegative = (x & msbMask) == msbMask
        solver.have(isNegative)

        // Theorem 1: For any negative 64-bit integer, negX interpreted as unsigned is strictly non-zero
        solver.refute(negX == zero, "Found negative x whose two's complement negation is zero")

        // Theorem 2: For x = Int64.min (0x8000_0000_0000_0000), negX is exactly 0x8000_0000_0000_0000
        solver.refute(
            (x == msbMask) && !(negX == msbMask),
            "Two's complement negation of Int64.min failed to yield 2^63")
    }
}
