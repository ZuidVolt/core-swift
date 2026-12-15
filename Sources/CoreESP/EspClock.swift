// Sources/CoreESP/EspClock.swift
//
// Monotonic clock & sleep helpers backed by EspPlatform.Hooks (esp_timer_get_time).

public import Core

public enum EspClock {
    /// ESP32-C6 `esp_timer` resolution: 1 microsecond (matches `PicoClock.minimumResolution`).
    public static let minimumResolution: Duration = .microseconds(1)

    /// Timer tick frequency: 1 MHz (1 microsecond per tick, matches `PicoClock.frequencyHz`).
    public static let frequencyHz: UInt64 = 1_000_000

    /// Current monotonic uptime in microseconds.
    @inlinable
    public static func nowMicros() -> UInt64 {
        let hooks = EspPlatform.current
        return hooks.clockMicros(hooks.context)
    }

    /// Current monotonic uptime as a Core `Duration`.
    @inlinable
    public static func uptime() -> Duration {
        Duration.microseconds(Int64(bitPattern: nowMicros()))
    }

    /// Sleeps for `duration` (no-op if non-positive).
    @inlinable
    public static func sleep(_ duration: Duration) {
        let nanos = duration.nanoseconds
        guard nanos > 0 else { return }
        let micros = UInt64(nanos / 1_000)
        let hooks = EspPlatform.current
        hooks.delayMicros(hooks.context, micros > 0 ? micros : 1)
    }

    /// Installs `EspClock` as `Core.Clock.backend` so `Instant.now()` and `Stopwatch`
    /// use the ESP32 monotonic timer (matching `CorePico.installClock()`).
    public static func install() {
        Clock.backend = ClockBackend.microseconds(
            nowTicks: {
                let hooks = EspPlatform.current
                return hooks.clockMicros(hooks.context)
            },
            sleepTicks: { us in
                let hooks = EspPlatform.current
                hooks.delayMicros(hooks.context, us)
            },
            wallTicks: {
                let hooks = EspPlatform.current
                return Int64(bitPattern: hooks.clockMicros(hooks.context))
            },
            minimumResolution: minimumResolution
        )
    }
}
