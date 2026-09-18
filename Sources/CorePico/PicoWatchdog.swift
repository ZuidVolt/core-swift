// Sources/CorePico/PicoWatchdog.swift

public import Core

/// Peripheral handle for the RP2040 Hardware Watchdog and power management unit.
///
/// Provides hardware timeout supervision, manual reboot triggering, and crash reason
/// telemetry preserved across resets via RP2040 scratch register 4.
@frozen
public struct Watchdog: ~Copyable {
    @inlinable
    public init() {}

    /// Starts the hardware watchdog timer with the specified countdown timeout.
    /// On RP2040, the maximum countdown delay is ~8.3 seconds (0x7FFFFF µs at 1MHz tick).
    @inlinable
    public func start(timeout: Duration) {
        let us = UInt32(min(max(timeout.nanoseconds / 1_000, 1), 0x7F_FFFF))
        #if Embedded
            // Load timer with 2 * us (RP2040 watchdog counts down at 2 ticks per µs)
            if let loadPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.watchdogBase + 0x04) {
                loadPtr.pointee = us &* 2
            }
            // Enable watchdog timer
            if let ctrlPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.watchdogBase) {
                ctrlPtr.pointee = (1 << 30) | (us &* 2)
            }
        #else
            PicoVirtualPlatform.startWatchdog(timeoutMicros: us)
        #endif
    }

    /// Feeds (reloads) the hardware watchdog countdown timer to prevent an automatic reboot.
    @inlinable
    public func feed() {
        #if Embedded
            if let loadPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.watchdogBase + 0x04),
                let ctrlPtr = UnsafePointer<UInt32>(bitPattern: PicoIO.watchdogBase) {
                let time = ctrlPtr.pointee & 0x00FF_FFFF
                loadPtr.pointee = time
            }
        #else
            PicoVirtualPlatform.feedWatchdog()
        #endif
    }

    /// Forces an immediate system reboot via the hardware watchdog, storing an optional
    /// `reason` code in persistent scratch register 4.
    @inlinable
    public func reboot(reason: UInt32 = 0) -> Never {
        #if Embedded
            // Store reason code in scratch register 4 (survives watchdog reboot)
            if let scratchPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.watchdogScratch4) {
                scratchPtr.pointee = reason
            }
            // Trigger immediate watchdog reset
            if let ctrlPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.watchdogBase) {
                ctrlPtr.pointee = (1 << 31)
            }
            while true {}
        #else
            PicoVirtualPlatform.triggerWatchdogReboot(reason: reason)
            fatalError("Watchdog reboot simulated")
        #endif
    }

    /// Whether the previous device boot was caused by a watchdog timeout or forced reset.
    @inlinable
    public var causedReboot: Bool {
        #if Embedded
            if let reasonPtr = UnsafePointer<UInt32>(bitPattern: PicoIO.watchdogBase + 0x08) {
                return reasonPtr.pointee != 0
            }
            return false
        #else
            return PicoVirtualPlatform.watchdogCausedReboot
        #endif
    }

    /// Telemetry code stored in scratch register 4 during the previous reboot (0 if clean boot).
    @inlinable
    public static var bootReason: UInt32 {
        #if Embedded
            if let scratchPtr = UnsafePointer<UInt32>(bitPattern: PicoIO.watchdogScratch4) {
                return scratchPtr.pointee
            }
            return 0
        #else
            return PicoVirtualPlatform.watchdogBootReason
        #endif
    }
}
