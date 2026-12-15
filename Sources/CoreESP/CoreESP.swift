// Sources/CoreESP/CoreESP.swift
//
// Top-level CoreESP entry point and Seeed Studio XIAO ESP32-C6 board pinout.

public import Core

public enum CoreESP {
    /// Board-specific pin definitions for the Seeed Studio XIAO ESP32-C6.
    public enum XiaoESP32C6 {
        /// Onboard yellow/orange user LED (GPIO15, active-low).
        public static let userLED = EspGPIO.Pin(15)
        /// RF antenna switch power enable (GPIO3, active-low).
        public static let rfSwitchEnable = EspGPIO.Pin(3)
        /// RF antenna switch select (GPIO14: low = internal ceramic, high = external u.FL).
        public static let rfSwitchSelect = EspGPIO.Pin(14)
        /// Boot button (GPIO9, active-low).
        public static let bootButton = EspGPIO.Pin(9)
    }

    /// Configures `Core.Clock.backend` with the ESP32 1 MHz monotonic timer (mirrors `CorePico.installClock()`).
    public static func installClock() {
        EspClock.install()
    }

    /// Configures `Core.Entropy.Backend.defaultBackend` with the ESP32 hardware TRNG.
    public static func installEntropy() {
        EspEntropy.install()
    }

    /// Opt-in: initializes `Core.Allocator.default` using the platform heap (mirrors `CorePico.installHeap()`).
    public static func installHeap() {
        Allocator.default = .system
    }

    /// Opt-in: initializes `Core.Allocator.default` using a custom procedural allocator (mirrors `CorePico.installAllocator(_:)`).
    public static func installAllocator(_ allocator: Allocator) {
        Allocator.default = allocator
    }

    /// Complete device bring-up: installs monotonic clock and hardware RNG entropy backend
    /// (mirrors `CorePico.install()`). Leaves `Allocator.default` zero-heap by default.
    public static func install() {
        installClock()
        installEntropy()
    }

    /// Installs `hooks` as the active `EspPlatform.current` and runs `CoreESP.install()`.
    public static func initialize(with hooks: EspPlatform.Hooks) {
        EspPlatform.current = hooks
        install()
    }

    /// Returns free heap size in bytes reported by the platform.
    @inlinable
    public static func freeHeapBytes() -> UInt32 {
        let hooks = EspPlatform.current
        return hooks.freeHeapBytes(hooks.context)
    }
}
