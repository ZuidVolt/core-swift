// Sources/CoreESP/EspWatchdog.swift
//
// Move-only (`~Copyable`) hardware watchdog peripheral handle for ESP32-C6,
// mirroring CorePico's `Watchdog` API (`start(timeout:)`, `feed()`,
// `reboot(reason:)`, `causedReboot`, `bootReason`).

public import Core

@frozen
public struct EspWatchdog: ~Copyable {
    @inlinable
    public init() {}

    /// Starts the hardware Task Watchdog Timer (TWDT) with `timeout`.
    @inlinable
    public func start(timeout: Duration) {
        let clampedUs = min(max(timeout.nanoseconds / 1_000, 1), Int64(UInt32.max))
        let hooks = EspPlatform.current
        hooks.watchdogStart(hooks.context, UInt32(clampedUs))
    }

    /// Feeds (resets) the hardware watchdog timer to prevent an automatic reboot.
    @inlinable
    public func feed() {
        let hooks = EspPlatform.current
        hooks.watchdogFeed(hooks.context)
    }

    /// Forces an immediate system reboot, recording an optional `reason` code.
    @inlinable
    public func reboot(reason: UInt32 = 0) {
        let hooks = EspPlatform.current
        hooks.watchdogReboot(hooks.context, reason)
    }

    /// Whether the previous device boot was caused by a watchdog timeout or forced reset.
    @inlinable
    public var causedReboot: Bool {
        Self.bootReason != 0
    }

    /// Telemetry code recorded during the previous reboot (`0` on clean power-on boot).
    @inlinable
    public static var bootReason: UInt32 {
        let hooks = EspPlatform.current
        return hooks.watchdogBootReason(hooks.context)
    }
}
