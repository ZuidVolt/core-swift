// Sources/Core/ErrorHandling/Result+Extensions.swift
//
// Functional extensions for the Result type supporting Railway Oriented Programming.
// All members are @inlinable zero-cost wrappers: they branch on the enum tag and
// forward values without allocating. (The documented exceptions are the APIs that
// deliberately box into existentials — each names its cost below.)

extension Result {
    /// **Tap (Success Tap)**
    ///
    /// Executes a side-effect closure if the result is `.success`.
    /// Returns the original result unchanged.
    ///
    /// - Parameter action: A closure executed with the success value.
    /// - Returns: The original result.
    @inlinable
    @discardableResult
    public func tap(_ action: (Success) -> Void) -> Self {
        if case .success(let value) = self {
            action(value)
        }
        return self
    }

    /// **TapError (Failure Tap)**
    ///
    /// Executes a side-effect closure if the result is `.failure`.
    /// Returns the original result unchanged.
    ///
    /// - Parameter action: A closure executed with the failure value.
    /// - Returns: The original result.
    @inlinable
    @discardableResult
    public func tapError(_ action: (Failure) -> Void) -> Self {
        if case .failure(let error) = self {
            action(error)
        }
        return self
    }

    /// **Functional Map for Errors**
    ///
    /// Transforms the error type of a Result without touching the success value.
    @inlinable
    public func mapError<NewFailure: Error>(
        _ transform: (Failure) -> NewFailure
    ) -> Result<Success, NewFailure> {
        switch self {
        case .success(let value): return .success(value)
        case .failure(let error): return .failure(transform(error))
        }
    }

    /// **Or Throw (Typed)**
    ///
    /// Unwraps the result if successful, or throws the error if it is a failure.
    /// Utilizes Swift 6 typed throws: the thrown type is statically known, so no
    /// existential box is created on the success path (or when `Failure` is a
    /// trivial error value).
    @inlinable
    public func orThrow() throws(Failure) -> Success {
        switch self {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }

    /// **Recover**
    ///
    /// Allows branching the pipeline to recover from a failure state.
    @inlinable
    public func recover(_ transform: (Failure) -> Result<Success, Failure>) -> Self {
        switch self {
        case .success: return self
        case .failure(let error): return transform(error)
        }
    }

    /// **Erase To Any Error**
    ///
    /// Chains into a Result with a different error domain by erasing both to `any Error`.
    /// This is the explicit escape hatch for moving between typed error tracks.
    ///
    /// ### Use for
    /// Crossing API boundaries that demand a uniform `any Error` failure type
    /// (top-level handlers, heterogeneous error aggregation, host-tier logging).
    /// ### Do not use for
    /// Hot paths or fallible firmware loops: erasing to an existential boxes the
    /// error (heap allocation for non-trivial payloads) and discards the static
    /// type the compiler uses to keep typed throws allocation-free. Prefer
    /// `mapError` into a concrete domain error one level up instead.
    @inlinable
    @diagnose(ExistentialType, as: ignored, reason: "Erasure is the API contract; callers opt into type-erased errors")
    public func eraseToAnyError<NewSuccess, NewFailure: Error>(
        _ transform: (Success) -> Result<NewSuccess, NewFailure>
    ) -> Result<NewSuccess, any Error> {
        switch self {
        case .success(let value):
            return transform(value).mapError { $0 as any Error }
        case .failure(let error):
            return .failure(error as any Error)
        }
    }

    /// **To Outcome (Optional Success)**
    ///
    /// Converts a failing Result directly into an Outcome without needing a fallback
    /// closure, provided the Success type can natively represent a nil/empty state.
    ///
    /// ### Use for
    /// Lifting single-shot `Result` failures into multi-fault `Outcome` pipelines
    /// when the success type has a natural empty value.
    /// ### Do not use for
    /// Success types without a meaningful nil state — forcing one invents a
    /// sentinel that later reads as real data. Use `Outcome(value:faults:)` with an
    /// explicit partial value instead.
    @inlinable
    public func toOutcome() -> Outcome<Success, Failure>
    where Success: ExpressibleByNilLiteral & Sendable, Failure: Sendable {
        switch self {
        case .success(let value):
            return Outcome(value: value, faults: [])
        case .failure(let error):
            return Outcome(value: nil, faults: [error])
        }
    }
}
