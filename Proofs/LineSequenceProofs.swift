import SwiftZ3

// Models the buffer core of Sources/Core/OS/IO/AsyncLineSequence.swift
// (`AsyncIterator.next`, phases 3-5):
//
//     if cursor > 0 {
//         let remaining = limit - cursor
//         for i in 0..<remaining { buffer[i] = buffer[cursor + i] }
//         cursor = 0; limit = remaining
//     }
//     if limit >= buffer.count {
//         if buffer.count >= maxLineLength { throw .noSpace }
//         buffer.append(contentsOf: repeatElement(0, count: buffer.count))
//     }
//     let start = limit
//     let maxRead = buffer.count - start
//     ... backend.read(rawFd, dest.advanced(by: start), maxRead) ...
//     if n > 0 { limit += n }
//
// Indices are `Int` in the implementation, modeled here as unsigned 64-bit
// with every size bounded by 2^20 (well above the 65_536 default
// `maxLineLength`, far below wraparound), so bitvector wrap coincides with
// the trap-free `Int` domain. Any guard-logic regression (e.g. a weakened
// `noSpace` gate) breaks these proofs.

enum LineSequenceVerification: ProofSuite {
    static let suiteName = "AsyncLineSequence Buffer Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove compaction preserves the invariant and all copied indices", verifyCompactionPreservesInvariant),
        ("Prove doubling growth strictly grows and restores read space", verifyDoublingRestoresReadSpace),
        ("Prove noSpace gate fires only over budget", verifyNoSpaceGateFiresOnlyOverBudget),
        ("Prove noSpace gate admits overshoot below the gate (SAT witness)", verifyNoSpaceGateAdmitsOvershoot),
        ("Prove read accounting preserves the invariant and makes progress", verifyReadAccountingPreservesInvariant),
    ]

    static func verifyCompactionPreservesInvariant() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context, size: "count", bound: 1 << 20)
        let index = context.bv64("index")

        window.haveInvariant(on: solver)
        solver.have(index < window.available())

        let remaining = window.available()

        // Theorem 1: the compacted size fits the buffer.
        solver.byContra(remaining <= window.size, "Found compaction where remaining exceeds buffer capacity")

        // Theorem 2: every copied pair (buffer[i], buffer[cursor + i]) is in bounds.
        solver.byContra(
            ((window.cursor + index) < window.size) && (index < window.size),
            "Found compaction where a copied index escapes the buffer")
    }

    static func verifyDoublingRestoresReadSpace() {
        let (context, solver) = proofContext()

        let limit = context.bv64("limit")
        let count = context.bv64("count")
        let max = context.bv64("max")
        let one = context.bv64(1)
        let zero = context.bv64(0)
        let bound = context.bv64(1 << 20)

        solver.have(limit <= count && count <= bound)
        solver.have(count >= one && count < max && max <= bound)
        solver.have(limit >= count)

        let doubled = count + count
        let readSpace = doubled - limit

        // Theorem 1: doubling strictly grows (no wraparound).
        solver.byContra(doubled > count, "Found growth where doubling does not strictly grow")

        // Theorem 2: the old limit is addressable in the doubled buffer.
        solver.byContra(limit <= doubled, "Found growth where the old limit escapes the doubled buffer")

        // Theorem 3: the next read is guaranteed a non-empty window.
        solver.byContra(readSpace > zero, "Found growth where no read space is restored")
    }

    static func verifyNoSpaceGateFiresOnlyOverBudget() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let max = context.bv64("max")
        let one = context.bv64(1)
        let bound = context.bv64(1 << 20)

        solver.have(count >= one && count <= bound && max <= bound)
        solver.have(count >= max)

        let doubled = count + count

        // Theorem: whenever the gate fires, doubling already exceeds the budget.
        solver.byContra(
            doubled > max,
            "Found gate firing while the doubled buffer still fits maxLineLength")
    }

    static func verifyNoSpaceGateAdmitsOvershoot() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let max = context.bv64("max")
        let one = context.bv64(1)
        let bound = context.bv64(1 << 20)

        solver.have(count >= one && count <= bound && max <= bound)
        solver.have(count < max)
        solver.have((count + count) > max)

        // Theorem (witness): the gate passes yet doubling exceeds the budget
        // (e.g. count 4096 with max 5000 doubles to 8192) — the overshoot hole
        // in the `buffer.count >= maxLineLength` check.
        solver.proveSat(
            "Expected a model where the gate passes yet doubling exceeds maxLineLength",
            "Expected a witness model for the overshoot")
    }

    static func verifyReadAccountingPreservesInvariant() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context, size: "count", bound: 1 << 20)
        let n = context.bv64("n")
        let one = context.bv64(1)

        window.haveInvariant(on: solver)
        solver.have(n >= one && n <= (window.size - window.limit))

        let advanced = window.limit + n

        // Theorem 1: the advanced limit stays inside the buffer.
        solver.byContra(advanced <= window.size, "Found read where the advanced limit escapes the buffer")

        // Theorem 2: a positive read strictly advances (no stall).
        solver.byContra(advanced > window.limit, "Found positive read that does not advance the limit")
    }
}
