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
    @usableFromInline
    internal var rawNanos: UInt64

    @inlinable
    internal init(rawNanos: UInt64) {
        self.rawNanos = rawNanos
    }

    /// Captures the current monotonic reading via the installed clock backend.
    @inlinable
    public static func now() -> Self {
        Self(rawNanos: Clock.backend.nowNanos())
    }

    /// Elapsed monotonic time since this instant (saturating).
    @inlinable
    public func elapsed() -> Duration {
        Self.now().durationSince(self)
    }

    /// `self - earlier`, or `.zero` if `earlier` is later than `self`.
    @inlinable
    public func durationSince(_ earlier: Self) -> Duration {
        if rawNanos >= earlier.rawNanos {
            let diff = rawNanos - earlier.rawNanos
            return Duration(nanoseconds: diff > UInt64(bitPattern: Int64.max) ? Int64.max : Int64(bitPattern: diff))
        }
        return .zero
    }

    /// Foundation-name alias: `start.duration(to: end) == end.durationSince(start)`.
    @inlinable
    public func duration(to other: Self) -> Duration {
        other.durationSince(self)
    }

    /// `self - earlier`, or `nil` if `earlier` is later than `self`.
    @inlinable
    public func checkedDurationSince(_ earlier: Self) -> Duration? {
        guard rawNanos >= earlier.rawNanos else { return nil }
        let diff = rawNanos - earlier.rawNanos
        return Duration(nanoseconds: diff > UInt64(bitPattern: Int64.max) ? Int64.max : Int64(bitPattern: diff))
    }

    /// Returns the instant `duration` after `self`. Traps on overflow
    /// (a deadline ~292+ years out is a programmer error, not a runtime case).
    @inlinable
    public func advanced(by duration: Duration) -> Self {
        if duration.nanoseconds >= 0 {
            return Self(rawNanos: rawNanos + UInt64(bitPattern: duration.nanoseconds))
        }
        return Self(rawNanos: rawNanos - UInt64(bitPattern: -duration.nanoseconds))
    }

    /// Fallible advance: `nil` on overflow (including the `Int64.min` edge,
    /// which has no positive counterpart and can never be satisfied).
    @inlinable
    public func checkedAdvanced(by duration: Duration) -> Self? {
        if duration.nanoseconds == Int64.min { return nil }
        if duration.nanoseconds >= 0 {
            let (v, overflow) = rawNanos.addingReportingOverflow(UInt64(bitPattern: duration.nanoseconds))
            return overflow ? nil : Self(rawNanos: v)
        }
        let (v, overflow) = rawNanos.subtractingReportingOverflow(UInt64(bitPattern: -duration.nanoseconds))
        return overflow ? nil : Self(rawNanos: v)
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
        lhs.rawNanos < rhs.rawNanos
    }
}
