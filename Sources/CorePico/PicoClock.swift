// Sources/CorePico/PicoClock.swift

public import Core

public enum PicoClock {
    /// RP2040 timer peripheral resolution: 1 microsecond.
    public static let minimumResolution: Duration = .microseconds(1)

    /// Timer tick frequency: 1 MHz (1 microsecond per tick).
    public static let frequencyHz: UInt64 = 1_000_000

    /// Default busy-spin threshold for accurate sleep: 5 microseconds.
    public static let defaultSpinThreshold: Duration = .microseconds(5)

    @inlinable
    public static func nanosecondsToMicroseconds(_ nanos: UInt64) -> UInt64 {
        nanos / 1_000
    }

    @inlinable
    public static func microsecondsToNanoseconds(_ micros: UInt64) -> UInt64 {
        micros &* 1_000
    }
}
