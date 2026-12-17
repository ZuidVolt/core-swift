#if Embedded
// Sources/CoreESP/EspHardwareInit.swift
//
// Built-in C11 ABI bindings for `core_esp_shim.c` and `core_esp_net_shim.c`.
// Emits plain undefined symbols in `CoreESP.o` (no ESP-IDF headers needed at
// compile time); `--gc-sections` strips unused Wi-Fi/lwIP symbols to 0 bytes.

import Core

@_extern(c, "core_esp_gpio_config")
private func coreEspGpioConfig(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32, _ dir: UInt8, _ pull: UInt8) -> Int32

@_extern(c, "core_esp_gpio_read")
private func coreEspGpioRead(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32) -> Int32

@_extern(c, "core_esp_gpio_write")
private func coreEspGpioWrite(_ ctx: UnsafeMutableRawPointer?, _ pin: UInt32, _ level: UInt8) -> Int32

@_extern(c, "core_esp_clock_micros")
private func coreEspClockMicros(_ ctx: UnsafeMutableRawPointer?) -> UInt64

@_extern(c, "core_esp_delay_micros")
private func coreEspDelayMicros(_ ctx: UnsafeMutableRawPointer?, _ us: UInt64)

@_extern(c, "core_esp_fill_random")
private func coreEspFillRandom(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeMutableRawPointer?, _ len: Int) -> Int32

@_extern(c, "core_esp_free_heap")
private func coreEspFreeHeap(_ ctx: UnsafeMutableRawPointer?) -> UInt32

@_extern(c, "core_esp_console_write")
private func coreEspConsoleWrite(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeRawPointer?, _ count: Int) -> Int

@_extern(c, "core_esp_console_read")
private func coreEspConsoleRead(_ ctx: UnsafeMutableRawPointer?, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int

#if Net
@_extern(c, "core_esp_wifi_init")
private func coreEspWifiInit(_ ctx: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "core_esp_wifi_connect")
private func coreEspWifiConnect(
    _ ctx: UnsafeMutableRawPointer?,
    _ ssid: UnsafePointer<UInt8>?,
    _ ssidLen: Int,
    _ pass: UnsafePointer<UInt8>?,
    _ passLen: Int
) -> Int32

@_extern(c, "core_esp_wifi_disconnect")
private func coreEspWifiDisconnect(_ ctx: UnsafeMutableRawPointer?) -> Int32

@_extern(c, "core_esp_wifi_status")
private func coreEspWifiStatus(
    _ ctx: UnsafeMutableRawPointer?,
    _ outIpv4: UnsafeMutablePointer<UInt32>?,
    _ outRssi: UnsafeMutablePointer<Int8>?
) -> Int32
#endif

extension CoreESP {
    /// Initializes `CoreESP` with the standard ESP-IDF C11 shim (`core_esp_shim.c`).
    /// Zero Wi-Fi/lwIP symbols are referenced, so `--gc-sections` keeps flash lean.
    public static func initializeHardware() {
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
        initialize(with: hooks)
    }

    #if Net
    /// Initializes `CoreESP` with both `core_esp_shim.c` and `core_esp_net_shim.c`
    /// (`EspWiFi` + lwIP).
    public static func initializeHardwareWithNet() {
        var hooks = EspPlatform.Hooks(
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
        hooks.wifiInit = { ctx in coreEspWifiInit(ctx) }
        hooks.wifiConnect = { ctx, s, sl, p, pl in coreEspWifiConnect(ctx, s, sl, p, pl) }
        hooks.wifiDisconnect = { ctx in coreEspWifiDisconnect(ctx) }
        hooks.wifiStatus = { ctx, ip, rssi in coreEspWifiStatus(ctx, ip, rssi) }
        initialize(with: hooks)
    }
    #endif
}
#endif
