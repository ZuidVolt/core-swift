import CZ3
import SwiftZ3

@testable import Core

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

    // Prove the generation successor has no fixed point (stale keys always die)
    static func verifySuccessorHasNoFixedPoint() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let gen = context.makeBitVector32Const(name: "gen")
        let zero = context.makeBitVector32Val(0)
        let one = context.makeBitVector32Val(1)

        let solver = context.makeSolver()
        let bumped = gen + one

        // Case A: wraparound branch (gen == UInt32.max, so bumped == 0, successor yields 1).
        // A fixed point here would require gen == 1 AND gen + 1 == 0.
        solver.push()
        solver.assert(bumped == zero)
        solver.assert(one == gen)
        verify(solver.check() == .unsatisfiable, "Found generation where wraparound successor equals its input")
        solver.pop()

        // Case B: common path (bumped != 0, successor yields bumped).
        // A fixed point would require gen + 1 == gen (mod 2^32), i.e. 1 == 0.
        solver.push()
        solver.assert(!(bumped == zero))
        solver.assert(bumped == gen)
        verify(solver.check() == .unsatisfiable, "Found generation where successor equals its input")
        solver.pop()
    }

    // Prove the successor never yields generation zero
    static func verifySuccessorNeverZero() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let gen = context.makeBitVector32Const(name: "gen")
        let zero = context.makeBitVector32Val(0)
        let one = context.makeBitVector32Val(1)

        let solver = context.makeSolver()
        let bumped = gen + one

        // Case A: wraparound branch yields the constant 1, which is non-zero.
        solver.push()
        solver.assert(bumped == zero)
        solver.assert(one == zero)
        verify(solver.check() == .unsatisfiable, "Wraparound successor branch yields zero")
        solver.pop()

        // Case B: common path yields bumped under the assumption bumped != 0.
        solver.push()
        solver.assert(!(bumped == zero))
        solver.assert(bumped == zero)
        verify(solver.check() == .unsatisfiable, "Common-path successor yields zero")
        solver.pop()
    }

    // Prove stale keys are rejected after remove + slot reuse
    static func verifyStaleKeyRejection() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        // Live slot state at removal time; stale key holds (slotIndex, gen).
        let slotIndex = context.makeBitVector32Const(name: "slotIndex")
        let slotGen = context.makeBitVector32Const(name: "slotGen")
        let keyIndex = context.makeBitVector32Const(name: "keyIndex")
        let keyGen = context.makeBitVector32Const(name: "keyGen")

        let zero = context.makeBitVector32Val(0)
        let one = context.makeBitVector32Val(1)

        let solver = context.makeSolver()

        // Precondition: the stale key matched before removal (same slot, same generation).
        solver.assert(keyIndex == slotIndex)
        solver.assert(keyGen == slotGen)

        // Physical slot index is unchanged by remove + reinsert.
        let newSlotIndex = slotIndex
        let bumped = slotGen + one

        // Case A: wraparound (new generation is 1). The old key still carries
        // gen, and 1 == gen would require gen == 1 == UInt32.max... assert the
        // stale match and expect UNSAT.
        solver.push()
        solver.assert(bumped == zero)
        let newGenA = one
        solver.assert(keyIndex == newSlotIndex && keyGen == newGenA)
        verify(
            solver.check() == .unsatisfiable, "Found stale key matching a recycled slot after generational wraparound")
        solver.pop()

        // Case B: common path (new generation is bumped != 0). Stale match would
        // require keyGen == bumped == keyGen + 1, contradicting successor-has-no-fixed-point.
        solver.push()
        solver.assert(!(bumped == zero))
        solver.assert(keyIndex == newSlotIndex && keyGen == bumped)
        verify(solver.check() == .unsatisfiable, "Found stale key matching a recycled slot")
        solver.pop()
    }
}
