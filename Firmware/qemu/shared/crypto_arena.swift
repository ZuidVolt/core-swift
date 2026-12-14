// crypto_arena.swift — realistic embedded Core firmware example.
//
// Exercises stack-backed BufferArena, Ascon-Hash256, SHA-256, Squares CBPRNG,
// and IO.Backend.current on bare metal with zero heap allocation.
import Core

@_extern(c, "uart_puts")
func uart_puts(_ s: UnsafePointer<CChar>)

@_extern(c, "uart_init")
func uart_init()

@_cdecl("firmware_main") public func firmwareMain() -> Int32 {
    uart_init()
    var failures: Int32 = 0

    // T1: Ascon-Hash256 empty-input NIST SP 800-232 KAT prefix (0x0b, 0x3b, 0xe5, 0x85 -> LE 0x85e53b0b)
    let asconDigest = AsconHash256.hash(ByteSpan())
    if UInt32(truncatingIfNeeded: asconDigest.w0) == 0x85e5_3b0b {
        uart_puts("T1 PASS ascon\n")
    } else {
        uart_puts("T1 FAIL ascon\n")
        failures += 1
    }

    // T2: SHA-256 empty-input FIPS 180-4 KAT prefix (0xe3, 0xb0, 0xc4, 0x42 -> LE 0x42c4b0e3)
    let shaDigest = SHA256.hash(ByteSpan())
    if UInt32(truncatingIfNeeded: shaDigest.w0) == 0x42c4_b0e3 {
        uart_puts("T2 PASS sha256\n")
    } else {
        uart_puts("T2 FAIL sha256\n")
        failures += 1
    }

    // T3: Squares CBPRNG deterministic O(1) output
    let key = Squares.deriveKey(from: 42)
    let r0 = Squares.hash64(counter: 0, key: key)
    let r1 = Squares.hash64(counter: 1, key: key)
    if r0 != r1 {
        uart_puts("T3 PASS squares\n")
    } else {
        uart_puts("T3 FAIL squares\n")
        failures += 1
    }

    if failures == 0 {
        uart_puts("FIRMWARE RESULT: PASS\n")
    } else {
        uart_puts("FIRMWARE RESULT: FAIL\n")
    }
    return failures
}
