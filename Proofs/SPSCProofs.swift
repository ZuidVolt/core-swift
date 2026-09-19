import SwiftZ3

// Models the index arithmetic and capacity bounding in
// Sources/Core/DataStructures/SPSCRingBuffer.swift:
//
//   count = head &- tail
//   isFull = count == Capacity
//   index = head & (Capacity - 1)
//
// Verifies that wrapping 32-bit arithmetic maintains invariants across 32-bit overflow,
// and that power-of-two bitmasking strictly stays within [0, Capacity - 1].

enum SPSCVerification: ProofSuite {
    static let suiteName = "SPSC Ring Buffer Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove SPSC push preserves count bounds under 32-bit wrapping arithmetic", verifyPushPreservesBounds),
        ("Prove SPSC pop preserves count bounds under 32-bit wrapping arithmetic", verifyPopPreservesBounds),
        ("Prove power-of-two bitmask index is strictly less than Capacity for all 32-bit indices", verifyBitmaskBounded),
    ]

    static func verifyPushPreservesBounds() {
        let (context, solver) = proofContext()

        let head = context.bv32("head")
        let tail = context.bv32("tail")
        let cap = context.bv32(256) // Capacity = 256


        let count = head - tail

        // Precondition: count <= Capacity
        solver.have(count <= cap)

        // Push guard: count < cap
        let canPush = count < cap
        let newHead = head + context.bv32(1)
        let newCount = newHead - tail

        // Theorem: If canPush, newCount <= cap and newCount == count + 1
        solver.refute(
            canPush && !(newCount <= cap && newCount == count + context.bv32(1)),
            "Found SPSC push violating count bounds under 32-bit wrapping"
        )
    }

    static func verifyPopPreservesBounds() {
        let (context, solver) = proofContext()

        let head = context.bv32("head")
        let tail = context.bv32("tail")
        let cap = context.bv32(256)


        let count = head - tail

        // Precondition: count <= Capacity
        solver.have(count <= cap)

        // Pop guard: head != tail (count > 0)
        let canPop = head != tail
        let newTail = tail + context.bv32(1)
        let newCount = head - newTail

        // Theorem: If canPop, newCount <= cap and newCount == count - 1
        solver.refute(
            canPop && !(newCount <= cap && newCount == count - context.bv32(1)),
            "Found SPSC pop violating count bounds under 32-bit wrapping"
        )
    }

    static func verifyBitmaskBounded() {
        let (context, solver) = proofContext()

        let index = context.bv32("index")
        let cap = context.bv32(256)
        let mask = context.bv32(255)

        let masked = index & mask

        // Theorem: (index & mask) < cap for all 32-bit index values
        solver.byContra(
            masked < cap,
            "Found index where (index & mask) >= Capacity"
        )
    }
}
