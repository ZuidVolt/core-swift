// blinky.swift — minimal embedded firmware example.
//
// Imports Core and uses only Duration arithmetic + a simulated GPIO toggle loop
// (no IO.Backend, no allocators, no hashing). Linked with --gc-sections to
// measure the absolute floor of importing Core on bare metal.
import Core

@_extern(c, "uart_puts")
func uart_puts(_ s: UnsafePointer<CChar>)

@_extern(c, "uart_init")
func uart_init()

@_cdecl("firmware_main") public func firmwareMain() -> Int32 {
    uart_init()

    let interval = Duration.milliseconds(250)
    var elapsed = Duration.zero
    var ledState: UInt8 = 0
    var toggles: Int32 = 0

    while elapsed < Duration.seconds(1) {
        ledState ^= 1
        elapsed = elapsed + interval
        toggles += 1
    }

    if toggles == 4 && ledState == 0 {
        uart_puts("T1 PASS blinky\n")
        uart_puts("FIRMWARE RESULT: PASS\n")
        return 0
    } else {
        uart_puts("T1 FAIL blinky\n")
        uart_puts("FIRMWARE RESULT: FAIL\n")
        return 1
    }
}
