import SwiftZ3

// Models the small-integer codecs shared by Sources/Core/OS/IO/Error.swift
// (`fromErrno(_:platform:)`) and the wait-status encode of
// Sources/Core/OS/IO/VirtualIO.swift (`processWaitPid`):
//
//     case (35, .darwin), (11, .linux): return .wouldBlock                // Error.swift:36
//     case (54, .darwin), (104, .linux): return .connectionReset          // Error.swift:38
//     if entry.terminationSignal != 0 {                                   // VirtualIO.swift:1447-1451
//         status.pointee = entry.terminationSignal & 0x7F
//     } else {
//         status.pointee = (entry.exitStatus & 0xFF) << 8
//     }
//
// Platforms are modeled as 0 = darwin, 1 = linux, matching the two hosted
// branches. The crossed negatives below pin the documented EDEADLK/EAGAIN
// collision: the same number means different errors per platform.

enum ErrnoVerification: ProofSuite {
    static let suiteName = "Errno Mapping Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove errno platform pairs never alias across platforms", verifyErrnoNoAlias),
        ("Prove wait status codec separates exit and signal", verifyStatusCodec),
    ]

    static func verifyErrnoNoAlias() {
        // Negative: Linux EDEADLK (35) must not alias wouldBlock.
        subproof { (context, solver) in
            let code = context.bv32(35)
            let plat = context.bv32("plat")
            let linux = context.bv32(1)
            solver.have(plat == linux)
            solver.byContra(
                !errnoIsWouldBlock(code: code, platform: plat),
                "Linux EDEADLK (35) aliases wouldBlock")
        }

        // Positive parity: Darwin 54 maps to connectionReset.
        subproof { (context, solver) in
            let code = context.bv32("code")
            let plat = context.bv32("plat")
            let darwin = context.bv32(0)
            solver.have(code == context.bv32(54) && plat == darwin)
            solver.byContra(
                errnoIsConnectionReset(code: code, platform: plat),
                "Darwin 54 does not map to connectionReset")
        }

        // Crossed negative: Darwin's 54 on Linux must not alias connectionReset.
        subproof { (context, solver) in
            let code = context.bv32("code")
            let plat = context.bv32("plat")
            let linux = context.bv32(1)
            solver.have(code == context.bv32(54) && plat == linux)
            solver.byContra(
                !errnoIsConnectionReset(code: code, platform: plat),
                "Darwin-54-on-Linux aliases connectionReset")
        }
    }

    static func verifyStatusCodec() {
        let (context, solver) = proofContext()

        let exit = context.bv32("exit")
        let status = (exit & context.bv32(0xFF)) << context.bv32(8)
        let lowByte = context.bv32(0xFF)
        let eight = context.bv32(8)
        let zero = context.bv32(0)

        // Theorem 1: exit statuses live in the high bytes, so they never
        // collide with signal-in-low-bits encodings.
        solver.byContra((status & lowByte) == zero, "Found exit status leaking into the low byte")

        // Theorem 2: decoding inverts the encode.
        solver.byContra(
            ((status >> eight) & lowByte) == (exit & lowByte),
            "Found exit status that does not survive encode/decode roundtrip")
    }
}
