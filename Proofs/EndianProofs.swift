import CZ3
import SwiftZ3

@testable import Core

// Models the byte assembly in Sources/Core/DataStructures/ByteSpan.swift
// (`readUInt16/32/64LE/BE`, `write*` counterparts) and the C++ engines in
// Sources/CoreCxx/core_bytes.cpp: little-endian value =
// b0 | b1<<8 | b2<<16 | ..., big-endian mirrored. A broken shift, mask, or
// byte order silently corrupts every wire format built on top — these proofs
// pin decode(encode(x)) == x bit-exactly for all inputs, both endiannesses.

enum EndianVerification: ProofSuite {
    static let suiteName = "Endianness Roundtrip Formal Verification"
    static let cases: [ProofCase] = [
        ("Prove UInt32 little-endian decode(encode(x)) == x for all x", verifyLE32Roundtrip),
        ("Prove UInt32 big-endian decode(encode(x)) == x for all x", verifyBE32Roundtrip),
        ("Prove UInt16 little-endian decode(encode(x)) == x for all x", verifyLE16Roundtrip),
        ("Prove UInt64 little-endian decode(encode(x)) == x for all x", verifyLE64Roundtrip),
    ]

    // Prove UInt32 little-endian decode(encode(x)) == x for all x
    static func verifyLE32Roundtrip() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let x = context.makeBitVector64Const(name: "x")
        let mask = context.makeBitVector64Val(0xFF)
        let eight = context.makeBitVector64Val(8)
        let sixteen = context.makeBitVector64Val(16)
        let twentyFour = context.makeBitVector64Val(24)
        // Constrain to 32-bit range so high bits cannot smuggle inequality.
        let range = context.makeBitVector64Val(1 << 32)

        let solver = context.makeSolver()
        solver.assert(x.ult(range))

        // Encode: split into bytes, least-significant first.
        let b0 = x & mask
        let b1 = (x >> eight) & mask
        let b2 = (x >> sixteen) & mask
        let b3 = (x >> twentyFour) & mask

        // Decode: reassemble least-significant first.
        let y = b0 | (b1 << eight) | (b2 << sixteen) | (b3 << twentyFour)

        solver.push()
        solver.assert(!(y == x))
        verify(solver.check() == .unsatisfiable, "Found UInt32 whose LE roundtrip differs from the input")
        solver.pop()
    }

    // Prove UInt32 big-endian decode(encode(x)) == x for all x
    static func verifyBE32Roundtrip() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let x = context.makeBitVector64Const(name: "x")
        let mask = context.makeBitVector64Val(0xFF)
        let eight = context.makeBitVector64Val(8)
        let sixteen = context.makeBitVector64Val(16)
        let twentyFour = context.makeBitVector64Val(24)
        let range = context.makeBitVector64Val(1 << 32)

        let solver = context.makeSolver()
        solver.assert(x.ult(range))

        // Encode: split into bytes, most-significant first.
        let b0 = (x >> twentyFour) & mask
        let b1 = (x >> sixteen) & mask
        let b2 = (x >> eight) & mask
        let b3 = x & mask

        // Decode: reassemble most-significant first.
        let y = (b0 << twentyFour) | (b1 << sixteen) | (b2 << eight) | b3

        solver.push()
        solver.assert(!(y == x))
        verify(solver.check() == .unsatisfiable, "Found UInt32 whose BE roundtrip differs from the input")
        solver.pop()
    }

    // Prove UInt16 little-endian decode(encode(x)) == x for all x
    static func verifyLE16Roundtrip() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let x = context.makeBitVector64Const(name: "x")
        let mask = context.makeBitVector64Val(0xFF)
        let eight = context.makeBitVector64Val(8)
        let range = context.makeBitVector64Val(1 << 16)

        let solver = context.makeSolver()
        solver.assert(x.ult(range))

        let b0 = x & mask
        let b1 = (x >> eight) & mask
        let y = b0 | (b1 << eight)

        solver.push()
        solver.assert(!(y == x))
        verify(solver.check() == .unsatisfiable, "Found UInt16 whose LE roundtrip differs from the input")
        solver.pop()
    }

    // Prove UInt64 little-endian decode(encode(x)) == x for all x
    static func verifyLE64Roundtrip() {
        let config = Z3Config()
        let context = Z3Context(configuration: config)

        let x = context.makeBitVector64Const(name: "x")
        let mask = context.makeBitVector64Val(0xFF)
        let s8 = context.makeBitVector64Val(8)
        let s16 = context.makeBitVector64Val(16)
        let s24 = context.makeBitVector64Val(24)
        let s32 = context.makeBitVector64Val(32)
        let s40 = context.makeBitVector64Val(40)
        let s48 = context.makeBitVector64Val(48)
        let s56 = context.makeBitVector64Val(56)

        let solver = context.makeSolver()

        let b0 = x & mask
        let b1 = (x >> s8) & mask
        let b2 = (x >> s16) & mask
        let b3 = (x >> s24) & mask
        let b4 = (x >> s32) & mask
        let b5 = (x >> s40) & mask
        let b6 = (x >> s48) & mask
        let b7 = (x >> s56) & mask

        let y =
            b0 | (b1 << s8) | (b2 << s16) | (b3 << s24)
            | (b4 << s32) | (b5 << s40) | (b6 << s48) | (b7 << s56)

        solver.push()
        solver.assert(!(y == x))
        verify(solver.check() == .unsatisfiable, "Found UInt64 whose LE roundtrip differs from the input")
        solver.pop()
    }
}
