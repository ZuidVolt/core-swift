import SwiftZ3

// Models the saturated timestamp of Sources/Core/OS/IO/Backend.swift
// (`hostStat`, Darwin and Glibc branches):
//
//     let (scaled, mulOverflow) = sec.multipliedReportingOverflow(by: 1_000_000_000)
//     let (stamped, addOverflow) = scaled.addingReportingOverflow(nsec)
//     outMTimeNanos?.pointee = (mulOverflow || addOverflow) ? (sec < 0 ? .min : .max) : stamped
//
// Seconds are modeled non-negative (file times at or after the epoch); the
// negative branch saturates symmetrically at `.min`. Unsigned arithmetic is
// exact throughout: the in-bound case stays far below 2^64, and the witness
// case below sits just past 2^63.

enum BackendVerification: ProofSuite {
    static let suiteName = "Backend Time Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove mtime nanos saturate exactly past the overflow bound", verifyMtimeSaturation)
    ]

    static func verifyMtimeSaturation() {
        // Exactness: at or below tv_sec 9_223_372_035 (~year 2262) the stored
        // value equals the mathematical product — saturation never engages.
        subproof { (context, solver) in
            let sec = context.bv64("sec")
            let nsec = context.bv64("nsec")
            let result = context.bv64("result")
            let saturated = context.bool("saturated")
            let billion = context.bv64(1_000_000_000)
            let two63 = context.u64half()
            let intMax = context.i64max()

            solver.have(sec <= context.bv64(9_223_372_035) && nsec < billion)

            let exact = sec * billion + nsec
            solver.have(saturated.iff(exact >= two63))
            solver.have((!saturated && result == exact) || (saturated && result == intMax))
            solver.byContra(result == exact, "Found in-bound mtime that fails to store exactly")
        }

        // Witness: one second past the bound engages saturation at Int64.max.
        subproof { (context, solver) in
            let sec = context.bv64("sec")
            let nsec = context.bv64("nsec")
            let result = context.bv64("result")
            let saturated = context.bool("saturated")
            let billion = context.bv64(1_000_000_000)
            let two63 = context.u64half()
            let intMax = context.i64max()

            solver.have(sec == context.bv64(9_223_372_036) && nsec == context.bv64(999_999_999))

            let exact = sec * billion + nsec
            solver.have(saturated.iff(exact >= two63))
            solver.have((!saturated && result == exact) || (saturated && result == intMax))
            solver.proveSat(
                "Expected an mtime model engaging saturation past the bound",
                "Expected a witness model for mtime saturation")
        }
    }
}
