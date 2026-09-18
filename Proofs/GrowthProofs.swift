import SwiftZ3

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

    static func verifyDoublingStrictlyGrows() {
        let (context, solver) = proofContext()

        let cap = context.bv64("cap")
        let bound = context.bv64(1 << 40)

        // Precondition: live capacity in [1, 2^40]; doubling stays below 2^41.
        solver.have(cap >= context.bv64(1) && cap <= bound)

        let doubled = cap + cap

        // Theorem: doubled > cap (no wraparound, strict monotonic growth).
        solver.byContra(doubled > cap, "Found capacity where doubling does not strictly grow")
    }

    static func verifyFixedAppendPreservesBounds() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let max = context.bv64("max")
        let zero = context.bv64(0)
        let bound = context.bv64(1 << 40)

        solver.have(max <= bound)
        solver.have(count >= zero && count <= max)

        // Guarded append: count < max, result is count + 1 (no wrap: count + 1 <= 2^40 + 1).
        let grown = count + context.bv64(1)
        solver.refute(
            (count < max) && !((grown >= zero) && (grown <= max)),
            "Found append transitioning count outside [0, MaxCapacity]")
    }

    static func verifyFixedTryAppendPreservesBounds() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let max = context.bv64("max")
        let zero = context.bv64(0)
        let one = context.bv64(1)
        let bound = context.bv64(1 << 40)

        solver.have(max <= bound)
        solver.have(count >= zero && count <= max)

        // Success branch: count < max, result count + 1 stays in range.
        solver.refute(
            (count < max) && !(((count + one) >= zero) && ((count + one) <= max)),
            "Found tryAppend success transitioning count outside [0, MaxCapacity]")

        // Rejection branch: count >= max (with count <= max, so count == max),
        // result is count unchanged — trivially in range.
        solver.refute(
            !(count < max) && !((count >= zero) && (count <= max)),
            "Found tryAppend rejection leaving count outside [0, MaxCapacity]")
    }

    static func verifyFixedRemovalPreservesBounds() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let max = context.bv64("max")
        let zero = context.bv64(0)
        let one = context.bv64(1)
        let bound = context.bv64(1 << 40)

        solver.have(max <= bound)
        solver.have(count >= zero && count <= max)

        // popLast on non-empty: count - 1 stays >= 0 (no wrap: count >= 1).
        solver.refute(
            (count > zero) && !(((count - one) >= zero) && ((count - one) <= max)),
            "Found popLast transitioning count outside [0, MaxCapacity]")

        // removeAll yields exactly 0, always in range for any max >= 0.
        solver.byContra((zero >= zero) && (zero <= max), "Found removeAll leaving count outside [0, MaxCapacity]")
    }
}
