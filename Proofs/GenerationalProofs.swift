import SwiftZ3

// Models Sources/Core/Memory/GenerationalPool.swift `remove(_:)`:
//
//     slots[idx].generation &+= 1
//     if slots[idx].generation == 0 {
//         slots[idx].generation = 1
//     }
//
// i.e. successor(gen) = (gen &+ 1 == 0) ? 1 : gen &+ 1, in 32-bit wrapping
// arithmetic with 0 skipped (0 is never a live generation). The entire ABA
// safety argument rests on this successor: after remove + reinsert on the same
// physical slot, the new key's generation must differ from every prior key's.
// A fixed point (successor(g) == g) or a zero output would let a stale handle
// alias live data. Case-splits below avoid ite by analyzing the wraparound
// branch (bumped == 0, i.e. gen == 0xFFFF_FFFF) separately from the common path.

enum GenerationalVerification: ProofSuite {
    static let suiteName = "Generational ABA Formal Verification"
    static let cases: [ProofCase] = [
        (
            "Prove the generation successor has no fixed point (stale keys always die)",
            verifySuccessorHasNoFixedPoint
        ),
        ("Prove the successor never yields generation zero", verifySuccessorNeverZero),
        ("Prove stale keys are rejected after remove + slot reuse", verifyStaleKeyRejection),
    ]

    static func verifySuccessorHasNoFixedPoint() {
        let (context, solver) = proofContext()

        let gen = context.bv32("gen")
        let zero = context.bv32(0)
        let one = context.bv32(1)

        let bumped = gen + one

        // Case A: wraparound branch (gen == UInt32.max, so bumped == 0, successor yields 1).
        // A fixed point here would require gen == 1 AND gen + 1 == 0.
        solver.refute(
            (bumped == zero) && (one == gen),
            "Found generation where wraparound successor equals its input")

        // Case B: common path (bumped != 0, successor yields bumped).
        // A fixed point would require gen + 1 == gen (mod 2^32), i.e. 1 == 0.
        solver.refute(
            !(bumped == zero) && (bumped == gen), "Found generation where successor equals its input")
    }

    static func verifySuccessorNeverZero() {
        let (context, solver) = proofContext()

        let gen = context.bv32("gen")
        let zero = context.bv32(0)
        let one = context.bv32(1)

        let bumped = gen + one

        // Case A: wraparound branch yields the constant 1, which is non-zero.
        solver.refute((bumped == zero) && (one == zero), "Wraparound successor branch yields zero")

        // Case B: common path yields bumped under the assumption bumped != 0.
        solver.refute(!(bumped == zero) && (bumped == zero), "Common-path successor yields zero")
    }

    static func verifyStaleKeyRejection() {
        let (context, solver) = proofContext()

        // Live slot state at removal time; stale key holds (slotIndex, gen).
        let slotIndex = context.bv32("slotIndex")
        let slotGen = context.bv32("slotGen")
        let keyIndex = context.bv32("keyIndex")
        let keyGen = context.bv32("keyGen")

        let zero = context.bv32(0)
        let one = context.bv32(1)

        // Precondition: the stale key matched before removal (same slot, same generation).
        solver.have(keyIndex == slotIndex)
        solver.have(keyGen == slotGen)

        // Physical slot index is unchanged by remove + reinsert.
        let newSlotIndex = slotIndex
        let bumped = slotGen + one

        // Case A: wraparound (new generation is 1). The old key still carries
        // gen, and 1 == gen would require gen == 1 == UInt32.max... assert the
        // stale match and expect UNSAT.
        let newGenA = one
        solver.refute(
            (bumped == zero) && (keyIndex == newSlotIndex && keyGen == newGenA),
            "Found stale key matching a recycled slot after generational wraparound")

        // Case B: common path (new generation is bumped != 0). Stale match would
        // require keyGen == bumped == keyGen + 1, contradicting successor-has-no-fixed-point.
        solver.refute(
            !(bumped == zero) && (keyIndex == newSlotIndex && keyGen == bumped),
            "Found stale key matching a recycled slot")
    }
}
