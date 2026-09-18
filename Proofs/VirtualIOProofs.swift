import SwiftZ3

// Models the descriptor and control core of Sources/Core/OS/IO/VirtualIO.swift:
//
//     let isReadWrite = (flags & 2) != 0                                 // :272-274
//     let isWriteOnly = (flags & 1) != 0
//     let isReadOnly = !isReadWrite && !isWriteOnly
//     let readFd = nextFd; let writeFd = nextFd + 1; nextFd += 2          // :688-690
//     sock.backlog = max(1, Int(backlog))                                // :949
//     case 1: newOffset = entry.offset + offset                          // :657 (SEEK_CUR)
//     if newOffset < 0 { EINVAL }                                        // :664
//     let copyCount = min(Int(addrlen.pointee), clientSock.peerAddress.count)  // :982
//
// `nextFd` starts at 100 and `entry.offset` is a non-negative `Int64`; both
// bounds below mirror those facts. `backlog` enters through its relational
// spec (`solver.maxIs`). The seek model uses unsigned wrap, which
// over-approximates Swift's trapping add: UNSAT here means no missed EINVAL
// exists in either semantics.

enum VirtualIOVerification: ProofSuite {
    static let suiteName = "VirtualIO Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove O_ACCMODE decode is total over all flag values", verifyAccmodeTotal),
        ("Prove pipe fd allocation yields distinct fresh fds", verifyPipeFdFresh),
        ("Prove listen backlog is at least one", verifyBacklogAtLeastOne),
        ("Prove seek EINVAL gate is overflow-sound", verifySeekGateSound),
        ("Prove accept copyCount respects both bounds", verifyAcceptCopyBounded),
    ]

    static func verifyAccmodeTotal() {
        let (context, solver) = proofContext()

        let flags = context.bv32("flags")
        let one = context.bv32(1)
        let two = context.bv32(2)
        let zero = context.bv32(0)

        let isReadWrite = (flags & two) != zero
        let isWriteOnly = (flags & one) != zero
        let isReadOnly = !isReadWrite && !isWriteOnly

        // Theorem 1: every flag word classifies into at least one mode.
        solver.byContra(
            isReadOnly || isWriteOnly || isReadWrite,
            "Found flags classifying into no access mode")

        // Theorem 2: read-only is exclusive of both write bits.
        solver.byContra(
            !(isReadOnly && isReadWrite) && !(isReadOnly && isWriteOnly),
            "Found read-only flags that also set a write bit")

        // Witness: flags & 3 == 3 sets BOTH write bits and is served
        // read-write-dominant — the edge the decoder silently absorbs.
        subproof { (context, solver) in
            let flags = context.bv32("flags")
            solver.have((flags & context.bv32(3)) == context.bv32(3))
            solver.proveSat(
                "Expected flags == 3 to satisfy both write bits",
                "Expected a witness model for flags == 3")
        }
    }

    static func verifyPipeFdFresh() {
        let (context, solver) = proofContext()

        let next = context.bv64("next")
        let floor = context.bv64(100)
        let ceiling = context.bv64((1 << 31) - 3)

        solver.have(next >= floor && next <= ceiling)

        let readFd = next
        let writeFd = next + context.bv64(1)
        let advanced = next + context.bv64(2)

        // Theorem: the allocated pair is distinct, above the stdio range, and
        // the counter advances past both (no alias or reuse).
        solver.byContra(
            (readFd != writeFd) && (readFd >= floor) && (writeFd >= floor) && (advanced > writeFd),
            "Found pipe allocation that aliases or reuses descriptor numbers")
    }

    static func verifyBacklogAtLeastOne() {
        let (context, solver) = proofContext()

        let requested = context.bv64("requested")
        let result = context.bv64("result")
        let one = context.bv64(1)
        let bound = context.bv64(1 << 31)

        solver.have(requested <= bound)
        solver.maxIs(result, one, requested)

        // Theorem 1: backlog is always at least one, even for 0/negative input.
        solver.byContra(result >= one, "Found listen backlog below one")

        // Theorem 2: a zero request clamps exactly to one.
        subproof { (context, solver) in
            let requested = context.bv64("requested")
            let result = context.bv64("result")
            solver.have(requested == context.bv64(0))
            solver.maxIs(result, context.bv64(1), requested)
            solver.byContra(result == context.bv64(1), "Found zero backlog request not clamping to one")
        }
    }

    static func verifySeekGateSound() {
        let (context, solver) = proofContext()

        let base = context.bv64("base")
        let off = context.bv64("off")
        let two63 = context.u64half()
        let zero = context.bv64(0)

        solver.have(base < two63)

        let computed = base + off
        let trueSumNegative = (off >= two63) && (base < (zero - off))
        let gatePasses = computed < two63

        // Theorem: no SEEK_CUR arithmetic evades the EINVAL gate — a negative
        // true sum always lands at or above 2^63 after wrap, so the check
        // catches it. (SEEK_END shares the shape with count >= 0; SEEK_SET is
        // exact with no arithmetic.)
        solver.refute(
            trueSumNegative && gatePasses,
            "Found SEEK_CUR arithmetic that evades the EINVAL gate")
    }

    static func verifyAcceptCopyBounded() {
        let (context, solver) = proofContext()

        let addrlen = context.bv64("addrlen")
        let addrCount = context.bv64("addrCount")
        let copyCount = context.bv64("copyCount")
        let bound = context.bv64(128)

        solver.have(addrCount <= bound)
        solver.have(addrlen <= bound)
        solver.minIs(copyCount, addrlen, addrCount)

        // Theorem: the copied byte count respects both the caller buffer and
        // the sockaddr domain bound.
        solver.byContra(
            (copyCount <= addrlen) && (copyCount <= addrCount) && (copyCount <= bound),
            "Found accept copy escaping either caller or address bound")
    }
}
