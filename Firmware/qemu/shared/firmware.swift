// firmware.swift — shared QEMU smoke firmware: Core linked into bare metal.
//
// Pure-compute Core usage only (no Core IO calls): Duration arithmetic, a
// Swift global with a function-call initializer, and a read of Core's own
// defaultBackend global. All text out goes through the C uart_puts helper
// (C string literals live in .rodata: no heap, no closures, no StaticString
// traversal). Harness verdict: grep for "FIRMWARE RESULT: PASS".
//
// Closure-free by necessity: capturing closures lower to swift_allocObject /
// swift_deallocBox (heap), which bare-metal firmware does not provide unless
// it opts into a heap.
import Core

@_extern(c, "uart_puts")
func uart_puts(_ s: UnsafePointer<CChar>)

@_extern(c, "uart_init")
func uart_init()

func uartPuts(_ s: UnsafePointer<CChar>) {
    uart_puts(s)
}

private func fortyTwo() -> Int32 { 40 + 2 }
private var probeInit: Int32 = fortyTwo()

@_cdecl("firmware_main") public func firmwareMain() -> Int32 {
    uart_init()
    var failures: Int32 = 0

    // T1: Core Duration arithmetic (pure integer math, no clock, no IO).
    if Duration.milliseconds(1500) + Duration.seconds(2) == Duration.milliseconds(3500) {
        uartPuts("T1 PASS duration\n")
    } else {
        uartPuts("T1 FAIL duration\n")
        failures += 1
    }

    // T2: Swift global with a function-call initializer (init_array path).
    if probeInit == 42 {
        uartPuts("T2 PASS global-init\n")
    } else {
        uartPuts("T2 FAIL global-init\n")
        failures += 1
    }

    // T3: Core's own defaultBackend global initialized (platform must read
    // .freestanding; zeroed memory would read .darwin, the first case).
    if IO.Backend.current.platform == .freestanding {
        uartPuts("T3 PASS core-global\n")
    } else {
        uartPuts("T3 FAIL core-global\n")
        failures += 1
    }

    if failures == 0 {
        uartPuts("FIRMWARE RESULT: PASS\n")
    } else {
        uartPuts("FIRMWARE RESULT: FAIL\n")
        failures += 1
    }
    return failures
}
