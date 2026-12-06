// Sources/Core/Time/WallClock.swift
#if FoundationInterop && !Embedded
    public import Foundation
#endif

/// A wall-clock reading as nanoseconds since the Unix epoch.
///
/// Wall time is NTP-affected: it can slew, step forwards or backwards, and
/// repeat. It is for talking to external entities (file mtimes, log lines,
/// TLS windows, `Date` bridges) — never for measuring. Anything that needs
/// "how long did X take" is `Instant`.
///
/// ### Reversal policy
/// Differencing is fallible by default, mirroring Rust's `SystemTime`:
/// - `durationSince` saturates to `.zero` when `earlier` is later (a backwards
///   step is data, not a crash).
/// - `checkedDurationSince` returns `nil` on reversal *or* on unrepresentable
///   spans (±292y apart — practically unreachable, total anyway).
/// - Operators trap on overflow like the rest of the library.
public struct UnixMoment: Copyable, BitwiseCopyable, Sendable, Comparable, Hashable {
    /// Nanoseconds since 1970-01-01T00:00:00Z. May be negative (pre-epoch).
    public var epochNanos: Int64

    @inlinable
    public init(epochNanos: Int64) {
        self.epochNanos = epochNanos
    }

    /// Whole seconds since the epoch, truncating toward zero.
    @inlinable
    public var epochSeconds: Int64 { epochNanos / 1_000_000_000 }

    /// Fractional seconds since the epoch, for log lines and telemetry.
    @inlinable
    public var asSeconds: Double { Double(epochNanos) / 1_000_000_000.0 }

    /// `self - earlier`, or `.zero` if `earlier` is later (backwards step).
    /// Clamps to `.max`/`.min` on unrepresentable spans.
    @inlinable
    public func durationSince(_ earlier: Self) -> Duration {
        if epochNanos >= earlier.epochNanos {
            let (v, overflow) = epochNanos.subtractingReportingOverflow(earlier.epochNanos)
            return Duration(nanoseconds: overflow ? Int64.max : v)
        }
        return .zero
    }

    /// `self - earlier`, or `nil` if `earlier` is later or the span is
    /// unrepresentable.
    @inlinable
    public func checkedDurationSince(_ earlier: Self) -> Duration? {
        guard epochNanos >= earlier.epochNanos else { return nil }
        let (v, overflow) = epochNanos.subtractingReportingOverflow(earlier.epochNanos)
        return overflow ? nil : Duration(nanoseconds: v)
    }

    /// Foundation-name alias: `a.duration(to: b) == b.durationSince(a)`.
    @inlinable
    public func duration(to other: Self) -> Duration {
        other.durationSince(self)
    }

    /// Returns the moment `duration` after `self`. Traps on overflow.
    @inlinable
    public func advanced(by duration: Duration) -> Self {
        Self(epochNanos: epochNanos + duration.nanoseconds)
    }

    /// Fallible advance: `nil` on overflow.
    @inlinable
    public func checkedAdvanced(by duration: Duration) -> Self? {
        let (v, overflow) = epochNanos.addingReportingOverflow(duration.nanoseconds)
        return overflow ? nil : Self(epochNanos: v)
    }

    @inlinable
    public static func - (later: Self, earlier: Self) -> Duration {
        later.durationSince(earlier)
    }

    @inlinable
    public static func + (moment: Self, duration: Duration) -> Self {
        moment.advanced(by: duration)
    }

    @inlinable
    public static func - (moment: Self, duration: Duration) -> Self {
        Self(epochNanos: moment.epochNanos - duration.nanoseconds)
    }

    @inlinable
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.epochNanos < rhs.epochNanos
    }
}

/// The wall clock: `CLOCK_REALTIME` on hosted targets via the installed
/// timing backend (same `Clock.withBackend` seam as monotonic time).
public enum WallClock {
    /// Captures the current wall time. May jump either direction between
    /// calls — always difference with the fallible APIs above.
    @inlinable
    public static func now() -> UnixMoment {
        let ticks = Clock.backend.wallTicks
        let val = ticks()
        switch Clock.backend.resolution {
        case .nanoseconds:
            return UnixMoment(epochNanos: val)
        case .microseconds:
            return UnixMoment(epochNanos: val &* 1_000)
        case .milliseconds:
            return UnixMoment(epochNanos: val &* 1_000_000)
        case .custom(let freq):
            return UnixMoment(epochNanos: (val &* 1_000_000_000) / Int64(freq))
        }
    }
}

#if FoundationInterop && !Embedded
    extension UnixMoment {
        /// Bridges a Foundation `Date` (truncates sub-nanosecond precision).
        @inlinable
        public init(_ date: Foundation.Date) {
            self.init(epochNanos: Int64(date.timeIntervalSince1970 * 1_000_000_000.0))
        }

        /// Bridges to Foundation `Date`.
        @inlinable
        public var asDate: Foundation.Date {
            Foundation.Date(timeIntervalSince1970: asSeconds)
        }
    }

    extension Duration {
        /// Bridges a Foundation `TimeInterval` (Double seconds). Same
        /// rounding/saturation policy as `floatSeconds`.
        @inlinable
        public init(timeInterval: Foundation.TimeInterval) {
            self = Self.floatSeconds(timeInterval)
        }

        /// Bridges to Foundation `TimeInterval`.
        @inlinable
        public var timeInterval: Foundation.TimeInterval { asSeconds }
    }
#endif
