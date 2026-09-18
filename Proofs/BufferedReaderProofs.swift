import SwiftZ3

// Models the cursor core of Sources/Core/OS/IO/BufferedReader.swift:
//
//     public var bufferedBytes: Int { limit - cursor }                    // :57
//     public mutating func consume(_ amt: Int) {                          // :63
//         cursor += min(max(0, amt), limit - cursor)
//     }
//     let available = limit - cursor                                      // :149,171
//     let toCopy = min(available, buffer.count)                           // :150
//     let needed = buffer.count - offset                                  // :172
//     let toCopy = min(available, needed)                                 // :173
//     let countToAppend = offset + 1                                      // :228
//
// `consume` takes a signed `Int`: a non-negative amount is its unsigned
// value (at most `Int64.max`), a negative amount has the high bit set.
// Both paths are proved with NO magnitude bound on `amt` — the
// `cursor += min(max(0, amt), limit - cursor)` form cannot trap on any input
// once the invariant holds, which the previous
// `min(cursor + max(0, amt), limit)` form could not claim. `min` enters
// through its relational spec (`solver.minIs`), which determines the value
// uniquely on a total order — the same trust basis as Swift stdlib `min`
// itself.

enum BufferedReaderVerification: ProofSuite {
    static let suiteName = "BufferedReader Cursor Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove bufferedBytes is non-negative and bounded", verifyBufferedBytesBounded),
        ("Prove consume clamps into range for non-negative amounts", verifyConsumeNonNegative),
        ("Prove consume stays in range for negative amounts", verifyConsumeNegative),
        ("Prove read copy step stays in bounds and advances", verifyCopyStepAdvances),
        ("Prove readExact iteration makes strict progress", verifyReadExactProgress),
        ("Prove readLine newline advance stays in window", verifyLineAdvanceInWindow),
        ("Prove stripTrailingNewline removes at most one CRLF", verifyStripNewlineBounded),
        ("Prove readAll accumulation never wraps and always advances or throws", verifyReadAllAccumulationFirewall),
    ]

    static func verifyBufferedBytesBounded() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        window.haveInvariant(on: solver)

        // Theorem: limit - cursor neither underflows nor exceeds the buffer.
        solver.byContra(
            ((window.limit - window.cursor) >= context.bv64(0))
                && ((window.limit - window.cursor) <= window.size),
            "Found cursor state where bufferedBytes escapes [0, BufferSize]")
    }

    static func verifyConsumeNonNegative() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let amt = context.bv64("amt")
        let toAdd = context.bv64("toAdd")
        let intMax = context.i64max()

        window.haveInvariant(on: solver)
        solver.have(amt <= intMax)
        solver.minIs(toAdd, amt, window.available())

        let result = window.cursor + toAdd

        // Theorem 1: the advanced cursor stays inside [cursor, limit] for any
        // non-negative amount, however large.
        solver.byContra(
            (result >= window.cursor) && (result <= window.limit),
            "Found consume where the advanced cursor escapes [cursor, limit]")

        // Theorem 2: advancing saturates exactly when amt covers the window.
        solver.byContra(
            (result == window.limit).iff(amt >= window.available()),
            "Found consume where saturation disagrees with amt covering the window")
    }

    static func verifyConsumeNegative() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let amt = context.bv64("amt")
        let toAdd = context.bv64("toAdd")
        let zero = context.bv64(0)
        let intMax = context.i64max()

        window.haveInvariant(on: solver)
        solver.have(amt > intMax)
        solver.minIs(toAdd, zero, window.available())

        let result = window.cursor + toAdd

        // Theorem: a negative amount clamps to zero, so consume reduces to
        // cursor + min(0, window) == cursor — the cursor never moves.
        solver.byContra(
            (result == window.cursor) && (result <= window.limit),
            "Found consume where a negative amount moves the cursor")
    }

    static func verifyCopyStepAdvances() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let bufCount = context.bv64("bufCount")
        let toCopy = context.bv64("toCopy")
        let bound = context.bv64(1 << 40)

        window.haveInvariant(on: solver)
        solver.have(bufCount <= bound)
        solver.minIs(toCopy, window.available(), bufCount)

        // Theorem 1: the copy fits both the window and the destination.
        solver.byContra(
            (toCopy <= window.available()) && (toCopy <= bufCount),
            "Found copy step where toCopy exceeds the window or the destination")

        // Theorem 2: advancing by toCopy never leaves the buffer.
        solver.byContra(
            ((window.cursor + toCopy) >= window.cursor) && ((window.cursor + toCopy) <= window.limit),
            "Found copy step where cursor + toCopy escapes [cursor, limit]")
    }

    static func verifyReadExactProgress() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let offset = context.bv64("offset")
        let bufCount = context.bv64("bufCount")
        let toCopy = context.bv64("toCopy")
        let one = context.bv64(1)
        let bound = context.bv64(1 << 40)

        window.haveInvariant(on: solver)
        solver.have(window.cursor < window.limit)
        solver.have(offset < bufCount && bufCount <= bound)

        let needed = bufCount - offset
        solver.minIs(toCopy, window.available(), needed)

        // Theorem 1: every iteration copies at least one byte (termination).
        solver.byContra(toCopy >= one, "Found readExact iteration that copies zero bytes")

        // Theorem 2: neither accumulator escapes its bound.
        solver.byContra(
            ((offset + toCopy) <= bufCount) && ((window.cursor + toCopy) <= window.limit),
            "Found readExact iteration where an accumulator escapes its bound")
    }

    static func verifyLineAdvanceInWindow() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let offset = context.bv64("offset")
        let one = context.bv64(1)

        window.haveInvariant(on: solver)
        solver.have(offset < window.available())

        let countToAppend = offset + one

        // Theorem: consuming through the newline lands inside the window.
        solver.byContra(
            (countToAppend <= window.available()) && ((window.cursor + countToAppend) <= window.limit),
            "Found readLine advance escaping the buffered window")
    }

    static func verifyStripNewlineBounded() {
        let (context, solver) = proofContext()

        let count = context.bv64("count")
        let stripped = context.bv64("stripped")
        let lastIsLF = context.bool("lastIsLF")
        let secondIsCR = context.bool("secondIsCR")
        let one = context.bv64(1)
        let two = context.bv64(2)
        let bound = context.bv64(1 << 40)

        solver.have(count >= one && count <= bound)
        solver.have(
            ((lastIsLF && secondIsCR && count >= two) && stripped == count - two)
                || ((lastIsLF && !(secondIsCR && count >= two)) && stripped == count - one)
                || (!lastIsLF && stripped == count))

        // Theorem: stripping removes nothing or one LF or one CRLF — never more.
        solver.byContra(
            (stripped <= count) && ((count - stripped) <= two),
            "Found stripTrailingNewline removing more than one CRLF")
    }

    static func verifyReadAllAccumulationFirewall() {
        let (context, solver) = proofContext()

        let window = BufferWindow.fresh(context)
        let total = context.bv64("total")
        let step = context.bv64("step")
        let result = context.bv64("result")
        let thrown = context.bool("thrown")
        let one = context.bv64(1)
        let intMax = context.i64max()

        window.haveInvariant(on: solver)
        solver.have(total <= intMax)
        solver.have(step >= one && step <= window.size)
        proveAccumulationFirewall(
            solver, total: total, step: step, result: result, thrown: thrown, "Found readAll step")
    }
}
