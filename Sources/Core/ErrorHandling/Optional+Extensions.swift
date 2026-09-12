// Sources/Core/ErrorHandling/Optional+Extensions.swift
//
// Functional extensions for the Optional type enhancing pipeline ergonomics.
// `Optional` is the single-failure-mode pipeline type: `map`/`flatMap` already
// exist on it, and these members add the missing lifts into `Result`/`Outcome`
// plus tap/filter conveniences. All members are @inlinable zero-cost wrappers
// except where an existential box is explicitly documented below.

extension Optional {
    /// **Tap (Optional Tap)**
    ///
    /// Executes a side-effect closure if the value is present.
    /// Returns the original optional unchanged.
    ///
    /// - Parameter action: A closure executed with the wrapped value.
    /// - Returns: The original optional.
    @inlinable
    @discardableResult
    public func tap(_ action: (Wrapped) -> Void) -> Self {
        if let value = self {
            action(value)
        }
        return self
    }

    /// **Or Throw**
    ///
    /// Unwraps the optional or throws an error if it is nil.
    /// Utilizes Swift 6 typed throws.
    ///
    /// - Parameter error: The error to throw if the value is nil.
    /// - Returns: The unwrapped value.
    @inlinable
    public func orThrow<E: Error>(_ error: @autoclosure () -> E) throws(E) -> Wrapped {
        guard let value = self else {
            throw error()
        }
        return value
    }

    /// **To Result**
    ///
    /// Converts the optional to a Result type.
    ///
    /// - Parameter error: The error to use if the optional is nil.
    /// - Returns: A Result containing the wrapped value or the provided error.
    ///
    /// ### Use for
    /// Lifting hot-path `Optional` fast-path returns (`tryInsert`, lookups) into
    /// `Result` pipelines exactly once, at the point where the *reason* for
    /// absence starts to matter.
    /// ### Do not use for
    /// Per-element conversion inside the hot loop itself — keep `nil` flowing
    /// there and convert once per batch. Note the failure type is `any Error`:
    /// the box is compiler-managed, so treat the resulting `Result` as a
    /// boundary-tier value, not firmware-loop state.
    @inlinable
    public func toResult(error: @autoclosure () -> any Error) -> Result<Wrapped, any Error> {
        if let value = self {
            return .success(value)
        } else {
            return .failure(error())
        }
    }

    /// **Filter**
    ///
    /// Returns the optional if it matches the predicate, otherwise returns nil.
    @inlinable
    public func filter(_ predicate: (Wrapped) -> Bool) -> Wrapped? {
        if let value = self, predicate(value) {
            return value
        }
        return nil
    }

    /// **Unwrap (Defaulting & Recording)**
    ///
    /// Repairs a missing value by providing a default, while simultaneously
    /// recording the provided error to document that a repair occurred.
    /// Bridges safely into an Outcome accumulation pipeline.
    ///
    /// ### Use for
    /// Degraded-mode parsing/validation: keep a usable partial value *and* a
    /// paper trail that a repair happened.
    /// ### Do not use for
    /// Cases where no safe default exists — a fabricated fallback that reads as
    /// genuine data is worse than a propagated `nil`. Use `orThrow`/`toResult`
    /// there instead.
    @inlinable
    public func unwrap<E: Error>(
        default fallback: Wrapped,
        recording error: @autoclosure () -> E
    ) -> Outcome<Wrapped, E> where Wrapped: Sendable, E: Sendable {
        if let value = self {
            return Outcome(value: value, faults: [])
        } else {
            return Outcome(value: fallback, faults: [error()])
        }
    }
}
