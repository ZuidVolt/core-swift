// Sources/Core/DataStructures/Statistics.swift — tiny order statistics and
// external-number hygiene.
//
// Both functions are total and allocation-light by design: quantileSorted
// reads a pre-sorted array (sorting stays with the caller, who knows the
// lifecycle of the data), and positiveFinite is a one-line guard that keeps
// untrusted floats (manifest fields, probe output, `1e999`) from reaching
// trapping conversions downstream.

/// Quantile over a sorted array. Callers pass fixed constants; the range
/// guard turns a future edited constant into a recorded violation instead
/// of a silent wrong percentile. Empty input yields 0.0.
public func quantileSorted(_ sorted: [Double], q: Double) -> Double {
    sorted.withSpan { quantileSorted($0, q: q) }
}

/// Borrowed-storage spelling: embedded callers can pass a stack or arena
/// span without materializing an array.
public func quantileSorted(_ sorted: Span<Double>, q: Double) -> Double {
    runtimePrecondition(q >= 0, "quantile at or above zero")
    runtimePrecondition(q <= 1, "quantile at or below one")
    guard !sorted.isEmpty else { return 0.0 }
    let idx = Int(Double(sorted.count) * q)
    let clamped = min(max(idx, 0), sorted.count - 1)
    runtimePostcondition(
        positive: clamped >= 0 && clamped < sorted.count,
        negative: clamped < sorted.count,
        "the quantile index clamps inside the array instead of one past it")
    return sorted[clamped]
}

/// Positive, finite `v`, or `fallback` when it is neither. Numbers that
/// arrive from outside (a manifest field, a probe reading) can spell `1e999`
/// or a negative rate, and both would flow into arithmetic that traps on a
/// `Double`-to-`Int` conversion — a Swift runtime trap no assertion hook
/// can intercept. Sanitizing once here means the domain model only ever
/// holds sane values, so nothing downstream has to assume. Total by
/// construction, so it carries no postcondition of its own; callers that
/// require a positive result state that rule where they consume it.
public func positiveFinite(_ v: Double, fallback: Double) -> Double {
    v.isFinite && v > 0 ? v : fallback
}
