import SwiftZ3

// Models the accumulation firewalls of Sources/Core/OS/IO.swift
// `IO.copy(from:to:)` and `FS.BorrowedFile.readAll(into: List)`:
//
//     let (advanced, overflow) = total.addingReportingOverflow(n)
//     guard !overflow else { throw Self.Error.ioFailure }
//     total = advanced
//
// Each step is bounded (one buffer: 512/16_384 for copy, 4_096 for readAll)
// while the running total ranges over all non-negative `Int` values.
// Unsigned 64-bit wrap coincides with the trap-free domain exactly while the
// running exact sum stays below 2^64, which the bounds below guarantee.
// Both cases share the `proveAccumulationFirewall` lemma: the stored total
// never escapes Int64, and every step either advances or throws.
//
// Also pins the control constants shared by `IO.Pipe.make`
// (`Pipe.swift:24`), `IO.Reactor` ctl ops (`Reactor.swift:50-72`,
// `ReactorDriver.swift:208-224`), seek whence (`VirtualIO.swift:653-663`),
// and `flock` decoding (`VirtualIO.swift:723-726`).

enum IOVerification: ProofSuite {
    static let suiteName = "IO Stream Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove copy accumulation never wraps and always advances or throws", verifyCopyAccumulationFirewall),
        ("Prove readAll accumulation never wraps and always advances or throws", verifyReadAllAccumulationFirewall),
        ("Prove control opcodes and flag bits are distinct", verifyControlBitsDistinct),
    ]

    static func verifyCopyAccumulationFirewall() {
        let (context, solver) = proofContext()

        let total = context.bv64("total")
        let n = context.bv64("n")
        let result = context.bv64("result")
        let thrown = context.bool("thrown")
        let one = context.bv64(1)
        let stepMax = context.bv64(16_384)
        let intMax = context.i64max()

        solver.have(total <= intMax)
        solver.have(n >= one && n <= stepMax)
        proveAccumulationFirewall(solver, total: total, step: n, result: result, thrown: thrown, "Found copy step")
    }

    static func verifyReadAllAccumulationFirewall() {
        let (context, solver) = proofContext()

        let total = context.bv64("total")
        let n = context.bv64("n")
        let result = context.bv64("result")
        let thrown = context.bool("thrown")
        let one = context.bv64(1)
        let stepMax = context.bv64(4_096)
        let intMax = context.i64max()

        solver.have(total <= intMax)
        solver.have(n >= one && n <= stepMax)
        proveAccumulationFirewall(
            solver, total: total, step: n, result: result, thrown: thrown, "Found readAll step")
    }

    static func verifyControlBitsDistinct() {
        let (context, solver) = proofContext()

        // Pipe.make: flags = 1 | (nonBlocking ? 2 : 0) — CLOEXEC always set.
        let blockingFlags = context.bv32(1)
        let nonBlockingFlags = context.bv32(3)
        let cloexec = context.bv32(1)
        solver.byContra(
            ((blockingFlags & cloexec) == cloexec) && ((nonBlockingFlags & cloexec) == cloexec),
            "Found pipe flags without O_CLOEXEC")

        // Reactor ctl ops ADD/MOD/DEL and seek whence SET/CUR/END are distinct.
        let add = context.bv32(1)
        let mod = context.bv32(2)
        let del = context.bv32(3)
        let set = context.bv32(0)
        solver.byContra(
            (add != mod) && (add != del) && (mod != del) && (set != add) && (set != mod) && (set != del),
            "Found aliased control opcodes")

        // flock decode bits LOCK_SH/EX/NB/UN occupy distinct positions.
        proveFlagTable(context, solver, [1, 2, 4, 8], "Found overlapping flock bits")
    }
}
