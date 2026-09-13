// Sources/Core/Time/Duration.swift

/// A span of time as a signed 64-bit nanosecond count (Odin/Go convention).
///
/// Range is ±292 years; arithmetic operators trap on overflow (free via Swift's
/// trapping `Int64` semantics), with `addingSaturating` / `checkedAdd` opt-outs.
///
/// Internals are integers only. `asSeconds` / `seconds(_: Double)` exist for
/// telemetry/debugging convenience — keep control-plane math in integer units.
///
/// ### Edge cases
/// - **Overflow**: `+ - *` and the integer constructors trap (fail-loud).
///   Use the saturating/checked variants at untrusted boundaries.
/// - **Float conversion**: `floatSeconds` rounds to nearest nanosecond
///   and saturates (`+inf` → `.max`, `-inf` → `.min`, `NaN` → `.zero`).
///   Never use float durations for deadlines — binary fractions cannot
///   represent most millisecond values exactly.
/// - **Negative durations** are legal values (past deadlines, time debts),
///   not errors. Only `Clock.sleep` treats them as no-ops.
public struct Duration: Copyable, BitwiseCopyable, Sendable, Comparable, Hashable {
    /// Whole nanoseconds. Negative durations are legal (deadlines in the past).
    public var nanoseconds: Int64

    @inlinable
    public init(nanoseconds: Int64) {
        self.nanoseconds = nanoseconds
    }

    /// Zero duration.
    @inlinable
    public static var zero: Self { Self(nanoseconds: 0) }

    @inlinable
    public static func nanoseconds(_ n: Int64) -> Self { Self(nanoseconds: n) }

    @inlinable
    public static func microseconds(_ n: Int64) -> Self { Self(nanoseconds: n * 1_000) }

    @inlinable
    public static func milliseconds(_ n: Int64) -> Self { Self(nanoseconds: n * 1_000_000) }

    @inlinable
    public static func seconds(_ n: Int64) -> Self { Self(nanoseconds: n * 1_000_000_000) }

    @inlinable
    public static func minutes(_ n: Int64) -> Self { Self(nanoseconds: n * 60_000_000_000) }

    @inlinable
    public static func hours(_ n: Int64) -> Self { Self(nanoseconds: n * 3_600_000_000_000) }

    @inlinable
    public static func days(_ n: Int64) -> Self { Self(nanoseconds: n * 86_400_000_000_000) }

    /// Fractional seconds, rounded to the nearest nanosecond. Saturates on
    /// overflow (`+inf` → `.max`, `-inf` → `.min`, `NaN` → `.zero`).
    /// Telemetry convenience — keep deadlines in integer units. Deliberately
    /// labeled (`floatSeconds`, not `seconds`) so integer literals never go
    /// ambiguous between the `Int64` and `Double` overloads.
    @inlinable
    public static func floatSeconds(_ s: Double) -> Self {
        if s.isNaN { return .zero }
        let ns = (s * 1_000_000_000.0).rounded()
        if ns >= 9_223_372_036_854_775_807.0 { return Self(nanoseconds: Int64.max) }
        if ns <= -9_223_372_036_854_775_808.0 { return Self(nanoseconds: Int64.min) }
        return Self(nanoseconds: Int64(ns))
    }

    /// Fractional milliseconds, rounded to the nearest nanosecond.
    /// Same saturation policy as `floatSeconds`.
    @inlinable
    public static func floatMilliseconds(_ ms: Double) -> Self {
        if ms.isNaN { return .zero }
        let ns = (ms * 1_000_000.0).rounded()
        if ns >= 9_223_372_036_854_775_807.0 { return Self(nanoseconds: Int64.max) }
        if ns <= -9_223_372_036_854_775_808.0 { return Self(nanoseconds: Int64.min) }
        return Self(nanoseconds: Int64(ns))
    }

    /// Whole microseconds, truncating toward zero.
    @inlinable
    public var asMicros: Int64 { nanoseconds / 1_000 }

    /// Whole milliseconds, truncating toward zero.
    @inlinable
    public var asMillis: Int64 { nanoseconds / 1_000_000 }

    /// Whole seconds, truncating toward zero.
    @inlinable
    public var asSecs: Int64 { nanoseconds / 1_000_000_000 }

    /// Fractional seconds for telemetry/debugging. Control-plane math stays integer.
    @inlinable
    public var asSeconds: Double { Double(nanoseconds) / 1_000_000_000.0 }

    @inlinable
    public var isZero: Bool { nanoseconds == 0 }

    @inlinable
    public var isNegative: Bool { nanoseconds < 0 }

    /// Magnitude (absolute value; stdlib `Numeric.magnitude` parity).
    /// `Int64.min` saturates to `.max` (it has no positive counterpart).
    @inlinable
    public var magnitude: Self {
        if nanoseconds >= 0 { return self }
        if nanoseconds == Int64.min { return Self(nanoseconds: Int64.max) }
        return Self(nanoseconds: -nanoseconds)
    }

    @inlinable
    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(nanoseconds: lhs.nanoseconds + rhs.nanoseconds)
    }

    @inlinable
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.nanoseconds == rhs.nanoseconds
    }

    @inlinable
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }

    @inlinable
    public static func - (lhs: Self, rhs: Self) -> Self {
        Self(nanoseconds: lhs.nanoseconds - rhs.nanoseconds)
    }

    @inlinable
    public static func * (lhs: Self, rhs: Int64) -> Self {
        Self(nanoseconds: lhs.nanoseconds * rhs)
    }

    /// Scalar on the left (`2 * timeout` reads better in deadline math).
    @inlinable
    public static func * (lhs: Int64, rhs: Self) -> Self {
        rhs * lhs
    }

    /// Whole-scalar division with trapping remainder semantics (Swift `/`).
    /// For ratios use `Duration / Duration -> Double`.
    @inlinable
    public static func / (lhs: Self, rhs: Int64) -> Self {
        Self(nanoseconds: lhs.nanoseconds / rhs)
    }

    /// Ratio of two durations (stdlib `/` parity: progress, rates, fractions).
    /// Division by zero follows IEEE (`±inf`, or `NaN` when both are zero).
    /// Extreme magnitudes (> 2^53ns ≈ 104 days) lose a ulp to `Double`
    /// rounding — exact for ordinary timeouts and progress math.
    @inlinable
    public static func / (lhs: Self, rhs: Self) -> Double {
        Double(lhs.nanoseconds) / Double(rhs.nanoseconds)
    }

    @inlinable
    public static prefix func - (d: Self) -> Self {
        Self(nanoseconds: -d.nanoseconds)
    }

    @inlinable
    public static func += (lhs: inout Self, rhs: Self) {
        lhs = lhs + rhs
    }

    @inlinable
    public static func -= (lhs: inout Self, rhs: Self) {
        lhs = lhs - rhs
    }

    /// Saturating add: clamps to `.max`/`.min` instead of trapping.
    @inlinable
    public func addingSaturating(_ other: Self) -> Self {
        let (v, overflow) = nanoseconds.addingReportingOverflow(other.nanoseconds)
        if overflow { return nanoseconds < 0 ? Self(nanoseconds: Int64.min) : Self(nanoseconds: Int64.max) }
        return Self(nanoseconds: v)
    }

    /// Saturating subtract: clamps to `.max`/`.min` instead of trapping.
    @inlinable
    public func subtractingSaturating(_ other: Self) -> Self {
        let (v, overflow) = nanoseconds.subtractingReportingOverflow(other.nanoseconds)
        if overflow {
            return other.nanoseconds < 0 ? Self(nanoseconds: Int64.max) : Self(nanoseconds: Int64.min)
        }
        return Self(nanoseconds: v)
    }

    /// Checked add: `nil` on overflow.
    @inlinable
    public func checkedAdd(_ other: Self) -> Self? {
        let (v, overflow) = nanoseconds.addingReportingOverflow(other.nanoseconds)
        return overflow ? nil : Self(nanoseconds: v)
    }

    /// Checked subtract: `nil` on overflow.
    @inlinable
    public func checkedSub(_ other: Self) -> Self? {
        let (v, overflow) = nanoseconds.subtractingReportingOverflow(other.nanoseconds)
        return overflow ? nil : Self(nanoseconds: v)
    }
}
