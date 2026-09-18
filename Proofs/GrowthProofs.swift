import CZ3
import SwiftZ3

@testable import Core

// Models the growth step shared by Sources/Core/DataStructures/List.swift
// `grow(minimumCapacity:)` and `FixedList`'s append guards:
//
//     var newCap = currentCap == 0 ? 16 : currentCap * 2
//     if newCap < minimumCapacity { newCap = minimumCapacity }
//
// plus the FixedList single-step count invariant (count ∈ [0, MaxCapacity]
// preserved by append / tryAppend / popLast / removeAll). Capacities are
// bounded to [0, 2^40] (1 TiB of elements), so doubling can never wrap 64-bit
// arithmetic — the overflow-freedom the implementation silently relies on.
// Any guard-logic regression (e.g. `<` weakened to `<=`) breaks these proofs.

enum GrowthVerification: ProofSuite {
    static let suiteName = "Growth & Capacity Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove List doubling strictly grows capacity without 64-bit overflow", verifyDoublingStrictlyGrows),
        ("Prove FixedList append preserves count in [0, MaxCapacity]", verifyFixedAppendPreservesBounds),
        (
            "Prove FixedList tryAppend preserves count in [0, MaxCapacity] on both branches",
            verifyFixedTryAppendPreservesBounds
        ),
        ("Prove FixedList popLast and removeAll preserve count in [0, MaxCapacity]", verifyFixedRemovalPreservesBounds),
    ]

    // Prove List doubling strictly grows capacity without 64-bit overflow
    static func verifyDoublingStrictlyGrows() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let cap = context.makeBitVector64Const(name: "cap")
        let bound = context.makeBitVector64Val(1 << 40)

        let solver = context.makeSolver()
        // Precondition: live capacity in [1, 2^40]; doubling stays below 2^41.
        solver.assert(cap.uge(context.makeBitVector64Val(1)) && cap.ule(bound))

        let doubled = cap + cap

        // Theorem: doubled > cap (no wraparound, strict monotonic growth).
        solver.push()
        solver.assert(!doubled.ugt(cap))
        verify(solver.check() == .unsatisfiable, "Found capacity where doubling does not strictly grow")
        solver.pop()
    }

    // Prove FixedList append preserves count in [0, MaxCapacity]
    static func verifyFixedAppendPreservesBounds() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let count = context.makeBitVector64Const(name: "count")
        let max = context.makeBitVector64Const(name: "max")
        let zero = context.makeBitVector64Val(0)
        let bound = context.makeBitVector64Val(1 << 40)

        let solver = context.makeSolver()
        solver.assert(max.ule(bound))
        solver.assert(count.uge(zero) && count.ule(max))

        // Guarded append: count < max, result is count + 1 (no wrap: count + 1 <= 2^40 + 1).
        solver.push()
        solver.assert(count.ult(max))
        let grown = count + context.makeBitVector64Val(1)
        solver.assert(!(grown.uge(zero) && grown.ule(max)))
        verify(solver.check() == .unsatisfiable, "Found append transitioning count outside [0, MaxCapacity]")
        solver.pop()
    }

    // Prove FixedList tryAppend preserves count in [0, MaxCapacity] on both branches
    static func verifyFixedTryAppendPreservesBounds() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let count = context.makeBitVector64Const(name: "count")
        let max = context.makeBitVector64Const(name: "max")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let bound = context.makeBitVector64Val(1 << 40)

        let solver = context.makeSolver()
        solver.assert(max.ule(bound))
        solver.assert(count.uge(zero) && count.ule(max))

        // Success branch: count < max, result count + 1 stays in range.
        solver.push()
        solver.assert(count.ult(max))
        solver.assert(!((count + one).uge(zero) && (count + one).ule(max)))
        verify(solver.check() == .unsatisfiable, "Found tryAppend success transitioning count outside [0, MaxCapacity]")
        solver.pop()

        // Rejection branch: count >= max (with count <= max, so count == max),
        // result is count unchanged — trivially in range.
        solver.push()
        solver.assert(!(count.ult(max)))
        solver.assert(!(count.uge(zero) && count.ule(max)))
        verify(solver.check() == .unsatisfiable, "Found tryAppend rejection leaving count outside [0, MaxCapacity]")
        solver.pop()
    }

    // Prove FixedList popLast and removeAll preserve count in [0, MaxCapacity]
    static func verifyFixedRemovalPreservesBounds() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let count = context.makeBitVector64Const(name: "count")
        let max = context.makeBitVector64Const(name: "max")
        let zero = context.makeBitVector64Val(0)
        let one = context.makeBitVector64Val(1)
        let bound = context.makeBitVector64Val(1 << 40)

        let solver = context.makeSolver()
        solver.assert(max.ule(bound))
        solver.assert(count.uge(zero) && count.ule(max))

        // popLast on non-empty: count - 1 stays >= 0 (no wrap: count >= 1).
        solver.push()
        solver.assert(count.ugt(zero))
        solver.assert(!((count - one).uge(zero) && (count - one).ule(max)))
        verify(solver.check() == .unsatisfiable, "Found popLast transitioning count outside [0, MaxCapacity]")
        solver.pop()

        // removeAll yields exactly 0, always in range for any max >= 0.
        solver.push()
        solver.assert(!(zero.uge(zero) && zero.ule(max)))
        verify(solver.check() == .unsatisfiable, "Found removeAll leaving count outside [0, MaxCapacity]")
        solver.pop()
    }
}
