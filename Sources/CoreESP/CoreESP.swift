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

        public enum Antenna: UInt8, Sendable, Equatable, BitwiseCopyable {
            /// Built-in ceramic chip antenna (GPIO14 = low).
            case internalCeramic = 0
            /// External u.FL connector antenna (GPIO14 = high).
            case externalUFL = 1
        }

        /// Powers the RF antenna switch (GPIO3 = low) and selects the active antenna (GPIO14).
        public static func selectAntenna(_ antenna: Antenna) throws(EspGPIO.Error) {
            try rfSwitchEnable.configure(direction: .output, pull: .none)
            try rfSwitchEnable.setLow()
            try rfSwitchSelect.configure(direction: .output, pull: .none)
            try rfSwitchSelect.write(antenna == .internalCeramic ? .low : .high)
        }
    }

    /// Configures `Core.IO.Backend.defaultBackend` to route fd 0 (stdin) and fd 1/2 (stdout/stderr)
    /// through `EspPlatform.current.consoleRead` / `consoleWrite` (mirrors `CorePico.installStandardIO()`).
    public static func installStandardIO() {
        IO.Backend.defaultBackend = IO.Backend.defaultBackend.with {
            $0.readHook = { _, fd, buf, count in
                guard fd == 0 else { return -1 }
                let hooks = EspPlatform.current
                return hooks.consoleRead(hooks.context, buf, count)
            }
            $0.writeHook = { _, fd, buf, count in
                guard fd == 1 || fd == 2 else { return -1 }
                let hooks = EspPlatform.current
                return hooks.consoleWrite(hooks.context, buf, count)
            }
        }
    }

    /// Configures `Core.IO.Backend.defaultBackend` to route stdio through custom
    /// `@convention(c)` read/write hooks (e.g., `ESPUSB.CDCDevice` instead of UART).
    public static func installStandardIO(
        read: ReadHook,
        write: WriteHook
    ) {
        IO.Backend.defaultBackend = IO.Backend.defaultBackend.with {
            $0.readHook = read
            $0.writeHook = write
        }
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
        installStandardIO()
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
