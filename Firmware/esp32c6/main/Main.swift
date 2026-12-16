// Firmware/esp32c6/main/Main.swift
//
// Seeed Studio XIAO ESP32-C6 bring-up firmware built on Core + CoreESP.
// Wires EspPlatform.Hooks to ESP-IDF via core_esp_shim.c, verifies Core
// cryptography + hardware RNG UUIDs with zero heap allocations, and blinks
// the onboard user LED (GPIO15).

import Core
import CoreESP

@_extern(c, "core_esp_gpio_config")
func coreEspGpioConfig(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32, _ dir: UInt8, _ pull: UInt8) -> Int32

@_extern(c, "core_esp_gpio_read")
func coreEspGpioRead(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32) -> Int32

@_extern(c, "core_esp_gpio_write")
func coreEspGpioWrite(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32, _ level: UInt8) -> Int32

@_extern(c, "core_esp_clock_micros")
func coreEspClockMicros(_ ctx: UnsafeMutableRawPointer?) -> UInt64

@_extern(c, "core_esp_delay_micros")
func coreEspDelayMicros(_ ctx: UnsafeMutableRawPointer?, _ us: UInt64)

@_extern(c, "core_esp_fill_random")
func coreEspFillRandom(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeMutableRawPointer?, _ len: Int) -> Int32

@_extern(c, "core_esp_free_heap")
func coreEspFreeHeap(_ ctx: UnsafeMutableRawPointer?) -> UInt32

@_extern(c, "core_esp_console_write")
func coreEspConsoleWrite(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeRawPointer?, _ count: Int) -> Int

@_extern(c, "core_esp_console_read")
func coreEspConsoleRead(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int

private func consolePuts(_ s: StaticString) {
    _ = IO.Backend.current.write(1, s.utf8Start, s.utf8CodeUnitCount)
}

@_cdecl("core_esp_firmware_main")
public func coreEspFirmwareMain() {
    let hooks = EspPlatform.Hooks(
        gpioConfig: { ctx, pin, dir, pull in coreEspGpioConfig(ctx, pin, dir, pull) },
        gpioRead: { ctx, pin in coreEspGpioRead(ctx, pin) },
        gpioWrite: { ctx, pin, level in coreEspGpioWrite(ctx, pin, level) },
        clockMicros: { ctx in coreEspClockMicros(ctx) },
        delayMicros: { ctx, us in coreEspDelayMicros(ctx, us) },
        fillRandom: { ctx, buf, len in coreEspFillRandom(ctx, buf, len) },
        freeHeapBytes: { ctx in coreEspFreeHeap(ctx) },
        consoleWrite: { ctx, buf, count in coreEspConsoleWrite(ctx, buf, count) },
        consoleRead: { ctx, buf, count in coreEspConsoleRead(ctx, buf, count) }
    )
    CoreESP.initialize(with: hooks)

    consolePuts("\n=== CoreESP XIAO ESP32-C6 Bring-Up ===\n")

    // Verify Ascon-Hash256 + SHA-256 + hardware TRNG UUID.v4
    let ascon = AsconHash256.hash(ByteSpan())
    let sha = SHA256.hash(ByteSpan())
    if UInt32(truncatingIfNeeded: ascon.w0) == 0x85e5_3b0b
        && UInt32(truncatingIfNeeded: sha.w0) == 0x42c4_b0e3
    {
        consolePuts("PASS: AsconHash256 + SHA256 KATs\n")
    } else {
        consolePuts("FAIL: Hash KAT mismatch\n")
    }

    do {
        let u1 = try UUID.v4()
        let u2 = try UUID.v4()
        if u1 != u2 {
            consolePuts("PASS: Hardware TRNG UUID.v4\n")
        }
    } catch {
        consolePuts("FAIL: Hardware TRNG error\n")
    }

    // Configure onboard ceramic antenna + user LED (GPIO15)
    let led = CoreESP.XiaoESP32C6.userLED
    do {
        try CoreESP.XiaoESP32C6.selectAntenna(.internalCeramic)
        try led.configure(direction: .output, pull: .none)
    } catch {
        consolePuts("FAIL: GPIO init\n")
    }

    consolePuts("Blinking XIAO ESP32-C6 user LED (GPIO15)...\n")
    while true {
        do {
            try led.setLow()   // active-low: ON
            EspClock.sleep(.milliseconds(500))
            try led.setHigh()  // active-low: OFF
            EspClock.sleep(.milliseconds(500))
        } catch {
            EspClock.sleep(.seconds(1))
        }
    }
}
