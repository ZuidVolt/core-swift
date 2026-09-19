// Sources/Core/Time/Instant.swift

/// A measurement of a monotonically nondecreasing clock, opaque by design.
///
/// Like Rust's `Instant`: there is no accessor for "the" time value — instants
/// can only be compared and differenced. Never persist, serialize, or compare
/// across boots; the epoch is unspecified and backend-defined.
///
/// Consecutive `now()` calls can return *equal* instants (backend granularity,
/// not a bug) — order with `>=`, never `>`.
///
/// Reversed inputs (a later `earlier`) saturate to `.zero` by default, with
/// `checkedDurationSince` for callers that must distinguish. This copies Rust's
/// post-production answer: monotonicity violations from virtualization or
/// hardware bugs must not trap a daemon's hot path.
public struct Instant: Copyable, BitwiseCopyable, Sendable, Comparable, Hashable {
    public var rawTicks: UInt64

    @inlinable
    public var rawNanos: UInt64 {
        switch Clock.backend.resolution {
        case .nanoseconds:
            return rawTicks
        case .microseconds:
            return rawTicks &* 1_000
        case .milliseconds:
            return rawTicks &* 1_000_000
        case .custom(let freq):
            return (rawTicks &* 1_000_000_000) / freq
        }
    }

    @inlinable
    public init(rawTicks: UInt64) {
        self.rawTicks = rawTicks
    }

    @inlinable
    internal init(rawNanos: UInt64) {
        self.rawTicks = rawNanos
    }

    /// Captures the current monotonic reading via the installed clock backend.
    @inlinable
    public static func now() -> Self {
        Self(rawTicks: Clock.backend.nowTicks())
    }

    /// Raw elapsed clock ticks since this instant (saturating).
    @inlinable
    public func elapsedTicks() -> UInt64 {
        Self.now().ticksSince(self)
    }

    /// `self.rawTicks - earlier.rawTicks`, or `0` if `earlier` is later than `self`.
    @inlinable
    public func ticksSince(_ earlier: Self) -> UInt64 {
        rawTicks >= earlier.rawTicks ? rawTicks - earlier.rawTicks : 0
    }

    /// Elapsed monotonic time since this instant (saturating).
    @inlinable
    public func elapsed() -> Duration {
        Self.now().durationSince(self)
    }

    /// `self - earlier`, or `.zero` if `earlier` is later than `self`.
    @inlinable
    public func durationSince(_ earlier: Self) -> Duration {
        guard rawTicks >= earlier.rawTicks else { return .zero }
        let diff = rawTicks - earlier.rawTicks
        let safeDiff = min(diff, UInt64(bitPattern: Int64.max))
        let signed = Int64(bitPattern: safeDiff)
        switch Clock.backend.resolution {
        case .nanoseconds:
            return Duration(nanoseconds: signed)
        case .microseconds:
            return Duration.microseconds(signed)
        case .milliseconds:
            return Duration.milliseconds(signed)
        case .custom(let freq):
            let nanos = (safeDiff &* 1_000_000_000) / freq
            let safeNanos = min(nanos, UInt64(bitPattern: Int64.max))
            return Duration(nanoseconds: Int64(bitPattern: safeNanos))
        }
    }

    /// Foundation-name alias: `start.duration(to: end) == end.durationSince(start)`.
    @inlinable
    public func duration(to other: Self) -> Duration {
        other.durationSince(self)
    }

    /// `self - earlier`, or `nil` if `earlier` is later than `self`.
    @inlinable
    public func checkedDurationSince(_ earlier: Self) -> Duration? {
        guard rawTicks >= earlier.rawTicks else { return nil }
        return durationSince(earlier)
    }

    @usableFromInline
    internal static func durationToTicks(_ duration: Duration) -> Int64 {
        switch Clock.backend.resolution {
        case .nanoseconds:
            return duration.nanoseconds
        case .microseconds:
            return duration.asMicros
        case .milliseconds:
            return duration.asMillis
        case .custom(let freq):
            return Int64((UInt64(bitPattern: duration.nanoseconds) &* freq) / 1_000_000_000)
        }
    }

    /// Returns the instant `duration` after `self`. Traps on overflow
    /// (a deadline ~292+ years out is a programmer error, not a runtime case).
    @inlinable
    public func advanced(by duration: Duration) -> Self {
        let ticks = Self.durationToTicks(duration)
        if ticks >= 0 {
            return Self(rawTicks: rawTicks + UInt64(bitPattern: ticks))
        }
        return Self(rawTicks: rawTicks - UInt64(bitPattern: -ticks))
    }

    /// Fallible advance: `nil` on overflow (including the `Int64.min` edge,
    /// which has no positive counterpart and can never be satisfied).
    @inlinable
    public func checkedAdvanced(by duration: Duration) -> Self? {
        let ticks = Self.durationToTicks(duration)
        if ticks == Int64.min { return nil }
        if ticks >= 0 {
            let (v, overflow) = rawTicks.addingReportingOverflow(UInt64(bitPattern: ticks))
            return overflow ? nil : Self(rawTicks: v)
        }
        let (v, overflow) = rawTicks.subtractingReportingOverflow(UInt64(bitPattern: -ticks))
        return overflow ? nil : Self(rawTicks: v)
    }

    @inlinable
    public static func - (later: Self, earlier: Self) -> Duration {
        later.durationSince(earlier)
    }

    @inlinable
    public static func + (instant: Self, duration: Duration) -> Self {
        instant.advanced(by: duration)
    }

    @inlinable
    public static func - (instant: Self, duration: Duration) -> Self {
        instant.advanced(by: -duration)
    }

    @inlinable
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawTicks < rhs.rawTicks
    }
}
