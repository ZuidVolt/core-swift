import SwiftZ3

// Models the mask core of Sources/Core/OS/IO/Reactor/Interest.swift,
// Event.swift, ReactorDriver.swift demux (`runLoop`), and the
// VirtualIO.swift poll flag tests:
//
//     Interest: read = 1 << 0, write = 1 << 1,                       // Interest.swift:15-24
//               edgeTriggered = 1 << 2, oneShot = 1 << 3
//     Event.Flags: readable = 1 << 0, writable = 1 << 1,             // Event.swift:36-45
//                  hangup = 1 << 2, error = 1 << 3
//     demux: DEL (3) iff hangup/error or no wakers remain,           // ReactorDriver.swift:208-224
//            else MOD (2) with remaining.union(.oneShot)
//     poll tests: (events & 1) read, (events & 2) write,             // VirtualIO.swift:1185-1235
//                 (events & 8) one-shot disarm
//
// `rawValue` is `UInt32`, so masks are modeled as 32-bit vectors — the only
// suite that type-matches the implementation width exactly. `Interest` and
// `Event.Flags` are distinct domains: `Interest.oneShot` (8) shares a value
// with `Event.Flags.error` (8) without aliasing, which the disjointness
// proofs pin down per domain.

enum ReactorMaskVerification: ProofSuite {
    static let suiteName = "Reactor Interest & Event Mask Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove Interest bits are pairwise disjoint single bits", verifyInterestBitsDisjoint),
        ("Prove Event flags are pairwise disjoint single bits", verifyEventFlagsDisjoint),
        ("Prove default masks equal their documented values", verifyDefaultMasks),
        ("Prove one-shot rearm preserves direction bits", verifyRearmPreservesDirection),
        ("Prove rearm path always has a direction bit set", verifyRearmPathNonEmpty),
        ("Prove poll direction tests are disjoint from disarm", verifyPollTestsDisjoint),
    ]
    static func verifyInterestBitsDisjoint() {
        let (context, solver) = proofContext()

        proveFlagTable(context, solver, [1, 2, 4, 8], "Found overlapping Interest bits")
    }

    static func verifyEventFlagsDisjoint() {
        let (context, solver) = proofContext()

        proveFlagTable(context, solver, [1, 2, 4, 8], "Found overlapping Event flags")
    }

    static func verifyDefaultMasks() {
        let (context, solver) = proofContext()

        let read = context.bv32(1)
        let write = context.bv32(2)
        let edge = context.bv32(4)

        // Theorem 1: the named defaults equal their documented raw values.
        solver.byContra((read | edge) == context.bv32(5), "Found defaultRead differing from [.read, .edgeTriggered]")
        solver.byContra(
            (write | edge) == context.bv32(6), "Found defaultWrite differing from [.write, .edgeTriggered]")
        solver.byContra(
            (read | write | edge) == context.bv32(7),
            "Found defaultReadWrite differing from [.read, .write, .edgeTriggered]")

        // Theorem 2: the combined default still tests positive for each direction.
        let combined = read | write | edge
        solver.byContra(
            ((combined & read) == read) && ((combined & write) == write),
            "Found combined default mask that drops a direction bit")
    }

    static func verifyRearmPreservesDirection() {
        let (context, solver) = proofContext()

        let remaining = context.bv32("remaining")
        let read = context.bv32(1)
        let write = context.bv32(2)
        let oneShot = context.bv32(8)

        solver.have(remaining <= context.bv32(3))

        let rearmed = remaining | oneShot

        // Theorem 1: rearming sets the one-shot bit.
        solver.byContra((rearmed & oneShot) == oneShot, "Found rearm that drops the one-shot bit")

        // Theorem 2: rearming preserves both direction bits exactly.
        solver.byContra(
            ((rearmed & read) == (remaining & read)) && ((rearmed & write) == (remaining & write)),
            "Found rearm that alters a direction bit")
    }

    static func verifyRearmPathNonEmpty() {
        let (context, solver) = proofContext()

        let readWaiting = context.bool("readWaiting")
        let writeWaiting = context.bool("writeWaiting")
        let remaining = context.bv32("remaining")
        let read = context.bv32(1)
        let write = context.bv32(2)
        let zero = context.bv32(0)

        solver.have(readWaiting.implies((remaining & read) == read))
        solver.have(writeWaiting.implies((remaining & write) == write))
        solver.have(readWaiting || writeWaiting)

        // Theorem: reaching the MOD path means a direction bit is set, so the
        // rearmed interest is never empty.
        solver.refute(remaining == zero, "Found rearm path with an empty interest mask")
    }

    static func verifyPollTestsDisjoint() {
        let (context, solver) = proofContext()

        let directions = context.bv32(3)
        let hangupError = context.bv32(12)
        let disarm = context.bv32(8)
        let zero = context.bv32(0)

        // Theorem 1: the one-shot disarm test never aliases a direction test.
        solver.byContra((disarm & directions) == zero, "Found disarm bit aliasing a direction bit")

        // Theorem 2: hangup/error wake neither direction bit directly.
        solver.byContra(
            (hangupError & directions) == zero, "Found hangup/error bit aliasing a direction bit")
    }
}
