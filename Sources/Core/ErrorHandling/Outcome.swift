// Sources/Core/ErrorHandling/Outcome.swift

// MARK: - The Lossless Bridge

/// **Accumulated Faults**
///
/// A universal container that bridges an array of accumulated faults into Swift's
/// standard error handling system.
///
/// Because a standard Swift `Array` does not conform to the `Error` protocol,
/// this type acts as the transport vehicle when you need to exit an `Outcome`
/// pipeline losslessly (preserving every accumulated error) into a `do/catch`
/// block or a standard `Result` type.
///
/// As a `Sequence`, you can seamlessly iterate over the wrapped faults in your catch block:
/// ```swift
/// do {
///     let ast = try parse(file).orThrowAll()
/// } catch let errors as AccumulatedFaults<ParseError> {
///     for error in errors { print(error) }
/// }
/// ```
///
/// ### Use for
/// Exiting a multi-fault `Outcome` pipeline into procedural `do/catch` code or a
/// `Result` without discarding any diagnostic.
/// ### Do not use for
/// Hot paths or interrupt handlers: wrapping is free, but the underlying `[E]`
/// storage is compiler-managed (ARC/CoW). Throwing itself also allocates the
/// existential box — keep this on diagnostic and boundary tiers.
public struct AccumulatedFaults<E: Error & Sendable>: Error, Sequence, Sendable {
    /// The raw, underlying array of accumulated faults.
    public let faults: [E]

    @inlinable
    public init(_ faults: [E]) {
        self.faults = faults
    }

    @inlinable
    public func makeIterator() -> IndexingIterator<[E]> {
        return faults.makeIterator()
    }
}

// MARK: - Outcome

/// **Outcome (generic fault storage)**
///
/// The storage-generic form of the fault-tolerant product type: a primary result
/// value paired with accumulated diagnostics held in a `FaultStore`.
///
/// `OutcomeBase` is the type that does the work. The name `Outcome` is a
/// forwarding alias for the default storage, so everyday code keeps writing
/// `Outcome<T, E>`:
///
/// ```swift
/// public typealias Outcome<T: Sendable, E: Error & Sendable> = OutcomeBase<T, E, [E]>
/// ```
///
/// Embedded or bounded-memory code can name a different store without changing
/// pipeline logic:
///
/// ```swift
/// typealias SmallOutcome<T, E> = OutcomeBase<T, E, InlineFaults<4, E>>
/// ```
///
/// ### Allocation control
/// The default `[E]` store is compiler-managed (ARC, copy-on-write, heap) and
/// invisible to explicit allocators: `Outcome` is the **diagnostics and
/// boundary tier**, not the hot-path tier. `InlineFaults` moves the same
/// pipeline onto fixed inline storage for bare-metal tiers; arena-backed
/// accumulation stays in `List<E>` and is sealed once at the boundary.
///
/// ### Use for
/// Parsers, validators, and multi-stage pipelines where gathering *every* fault
/// matters more than deterministic memory (config loading, source parsing,
/// request validation on hosted tiers).
/// ### Do not use for
/// Per-element hot loops, interrupt handlers, or anything with a fixed memory
/// budget. There, accumulate faults in a `List<E>` (explicit allocator, zero ARC)
/// and seal once via `init(value:faults:)` / `record(contentsOf:)` below.
@_documentation(visibility: internal)
public struct OutcomeBase<T: Sendable, E: Error & Sendable, Faults: FaultStore & Sendable>:
    Sendable
where Faults.Element == E {

    /// The primary value produced by the operation. May be a partial or "poisoned" state.
    public var value: T

    @usableFromInline
    internal var _faults: Faults

    /// The accumulated faults in their native storage. Fast O(1) amortized appends.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var faults: Faults { _faults }

    /// Returns `true` if no faults have been accumulated.
    @inlinable
    public var isPerfect: Bool { _faults.isEmpty }

    /// Number of accumulated faults.
    @inlinable
    public var faultCount: Int { _faults.count }

    /// Creates a new Outcome.
    ///
    /// - Parameters:
    ///   - value: The primary result value.
    ///   - faults: The initial faults in their native storage. Defaults to empty.
    @inlinable
    public init(value: T, faults: Faults = Faults()) {
        self.value = value
        self._faults = faults
    }

    // MARK: - Pipeline Constructors

    /// **Pure**
    ///
    /// Lifts a raw value into an Outcome with no errors.
    @inlinable
    public static func pure(_ value: T) -> Self {
        return Self(value: value, faults: Faults())
    }

    // MARK: - Accumulation Mechanics

    /// **Record (Procedural Accumulation)**
    ///
    /// Appends a fault in-place. Use for accumulation inside procedural `for-in` loops.
    ///
    /// ```swift
    /// var outcome = Outcome.pure(initialState)
    /// for token in tokens {
    ///     if token.isInvalid { outcome.record(.invalidToken) }
    /// }
    /// ```
    @inlinable
    public mutating func record(_ fault: E) {
        self._faults.append(fault)
    }

    /// **Record (Bulk Procedural Accumulation)**
    ///
    /// Appends multiple faults in-place.
    @inlinable
    public mutating func record(_ faults: [E]) {
        self._faults.reserveCapacity(self._faults.count + faults.count)
        for fault in faults {
            self._faults.append(fault)
        }
    }

    /// **Appending (Functional Accumulation)**
    ///
    /// Consumes the current Outcome and yields a new one with the appended fault.
    /// The `consuming` modifier lets the compiler reuse the caller's memory,
    /// eliminating struct copy overhead when chaining in point-free pipelines.
    ///
    /// ```swift
    /// let next = outcome.appending(.missingSemicolon)
    /// ```
    @inlinable
    public consuming func appending(_ fault: E) -> Self {
        var copy = self
        copy.record(fault)
        return copy
    }

    // MARK: - Functional Transformations

    /// **Map**
    ///
    /// Transforms the success value while carrying all accumulated faults forward.
    @inlinable
    public func map<U: Sendable>(_ transform: (T) -> U) -> OutcomeBase<U, E, Faults> {
        return OutcomeBase<U, E, Faults>(value: transform(value), faults: _faults)
    }

    /// **Map Faults**
    ///
    /// Transforms the type of the accumulated faults. The result uses the
    /// default `[F]` storage because a store of one element type cannot be
    /// retyped into a store of another.
    @inlinable
    public func mapFaults<F: Error & Sendable>(_ transform: (E) -> F) -> Outcome<T, F> {
        var mapped: [F] = []
        mapped.reserveCapacity(_faults.count)
        _faults.forEachElement { mapped.append(transform($0)) }
        return Outcome<T, F>(value: value, faults: mapped)
    }

    /// **Map Faults (storage-preserving)**
    ///
    /// Retypes the faults into an explicitly chosen store, keeping the embedded
    /// or bounded-memory tier when the mapped fault type still fits it.
    @inlinable
    public func mapFaults<F: Error & Sendable, S: FaultStore & Sendable>(
        _ transform: (E) -> F,
        into sink: S.Type
    ) -> OutcomeBase<T, F, S> where S.Element == F {
        var mapped = S()
        mapped.reserveCapacity(_faults.count)
        _faults.forEachElement { mapped.append(transform($0)) }
        return OutcomeBase<T, F, S>(value: value, faults: mapped)
    }

    /// **FlatMap**
    ///
    /// Transforms the value into a new Outcome, concatenating the fault
    /// collections from both operations.
    @inlinable
    public func flatMap<U: Sendable>(_ transform: (T) -> OutcomeBase<U, E, Faults>) -> OutcomeBase<U, E, Faults> {
        let next = transform(value)
        var merged = _faults
        merged.appendFaults(contentsOf: next._faults)
        return OutcomeBase<U, E, Faults>(value: next.value, faults: merged)
    }

    /// **Try Map (The Boundary Seam)**
    ///
    /// Transforms the value with a typed-throwing closure. Short-circuits on fatal
    /// failure (`F`), but carries all accumulated errors (`E`) forward on success.
    ///
    /// ```swift
    /// let outcome = try parseOutcome.tryMap { ast throws(IOError) in
    ///     try writeAST(ast)
    /// }
    /// ```
    @inlinable
    public func tryMap<U: Sendable, F: Error>(
        _ transform: (T) throws(F) -> U
    ) throws(F) -> OutcomeBase<U, E, Faults> {
        return OutcomeBase<U, E, Faults>(value: try transform(value), faults: _faults)
    }

    /// **Recover**
    ///
    /// Branches the pipeline on the error path. If faults exist, passes the full
    /// fault collection to `transform` to produce a replacement Outcome.
    @inlinable
    public func recover(_ transform: (Faults) -> Self) -> Self {
        return _faults.isEmpty ? self : transform(_faults)
    }

    /// **Zip**
    ///
    /// Combines two independent Outcomes — tupling their values and concatenating
    /// their fault collections unconditionally.
    @inlinable
    public func zip<U: Sendable>(_ other: OutcomeBase<U, E, Faults>) -> OutcomeBase<(T, U), E, Faults> {
        var merged = _faults
        merged.appendFaults(contentsOf: other._faults)
        return OutcomeBase<(T, U), E, Faults>(
            value: (value, other.value),
            faults: merged
        )
    }

    // MARK: - Lossy Exits (Sum Type / First Error Only)

    /// **To Result (Strict)**
    ///
    /// Converts to a standard `Result`, discarding all but the first accumulated fault.
    /// Use this when the caller only cares *that* an operation failed, not everything
    /// that went wrong.
    @inlinable
    public func toResult() -> Result<T, E> {
        if let first = _faults.first { return .failure(first) }
        return .success(value)
    }

    /// **Or Throw**
    ///
    /// Throws the first accumulated fault, immediately exiting the caller's scope.
    /// Silent data loss of subsequent faults occurs if count > 1 — prefer
    /// `orThrowAll()` when every diagnostic matters.
    @inlinable
    public func orThrow() throws(E) -> T {
        if let first = _faults.first { throw first }
        return value
    }

    // MARK: - Lossless Exits (Product Type / All Errors)

    /// **To Accumulated Result**
    ///
    /// Packs the value and ALL accumulated faults into a standard `Result`,
    /// using the `AccumulatedFaults` wrapper to satisfy the `Error` constraint.
    ///
    /// ### Use for
    /// Returning a multi-fault diagnostic across an API boundary typed as `Result`.
    /// ### Do not use for
    /// Hot paths: the `AccumulatedFaults` box plus the underlying array are
    /// compiler-managed allocations. Seal once per operation, not per element.
    @inlinable
    public func toAccumulatedResult() -> Result<T, AccumulatedFaults<E>> {
        let snapshot = _faults.elements
        return snapshot.isEmpty ? .success(value) : .failure(AccumulatedFaults(snapshot))
    }

    /// **Or Throw All**
    ///
    /// Throws ALL accumulated faults via the `AccumulatedFaults` wrapper.
    /// This is the safest procedural exit strategy for diagnostic-heavy pipelines.
    ///
    /// ### Use for
    /// Batch operations (file parse, config validation) where the caller must see
    /// every fault in a single `catch`.
    /// ### Do not use for
    /// Fallible hot loops — throwing boxes the error existentially. Prefer typed
    /// `throws(E)` per-error propagation or `Bool`/`Optional` fast-path returns there.
    @inlinable
    public func orThrowAll() throws(AccumulatedFaults<E>) -> T {
        let snapshot = _faults.elements
        if !snapshot.isEmpty { throw AccumulatedFaults(snapshot) }
        return value
    }

    /// **To Tuple**
    ///
    /// Destructures the Outcome into a raw tuple.
    @inlinable
    public func toTuple() -> (T, Faults) {
        return (value, _faults)
    }

    /// **Unpack**
    ///
    /// Destructures the Outcome into a procedural closure block.
    /// The bridge to exit a functional pipeline into block-based logic.
    @inlinable
    public func unpack<ResultType, E2: Error>(
        _ transform: (T, Faults) throws(E2) -> ResultType
    ) rethrows -> ResultType {
        return try transform(value, _faults)
    }

    // MARK: - Side Effects

    /// **Tap Error**
    ///
    /// Executes a side-effect with the full accumulated faults if any
    /// faults exist, then returns `self` unchanged.
    @inlinable
    @discardableResult
    public func tapError(_ action: (Faults) -> Void) -> Self {
        if !_faults.isEmpty { action(_faults) }
        return self
    }
}

// MARK: - Forwarding Aliases

/// The default Outcome: faults in a compiler-managed `[E]` array.
public typealias Outcome<T: Sendable, E: Error & Sendable> = OutcomeBase<T, E, [E]>

/// An Outcome whose faults live in fixed inline storage: zero heap, bounded by
/// `Capacity`, copyable value semantics.
public typealias InlineOutcome<T: Sendable, E: Error & Sendable, let Capacity: Int> =
    OutcomeBase<T, E, InlineFaults<Capacity, E>>

// MARK: - Explicit-Allocator Bridges (Copy-In Seals)

extension OutcomeBase where E: BitwiseCopyable {
    /// **Seal from an explicit-allocator fault buffer.**
    ///
    /// Copies faults accumulated in a `List<E>` (arena-, pool-, or
    /// counting-allocator-backed, zero ARC) into this Outcome's storage.
    /// This is the designed crossing point from the deterministic hot-path tier
    /// into the compiler-managed diagnostics tier: accumulate in explicit memory
    /// per element, seal once per operation.
    ///
    /// ### Use for
    /// Sealing a batch of hot-loop faults into a returnable diagnostic value.
    /// ### Do not use for
    /// Per-element sealing inside the loop itself — that reintroduces one copy
    /// per element. Accumulate first, seal once.
    @inlinable
    public init(value: T, faults: borrowing List<E>) {
        self.value = value
        var storage = Faults()
        storage.reserveCapacity(faults.count)
        faults.withSpan { span in
            span.withUnsafeBufferPointer { buffer in
                storage.appendBuffer(buffer)
            }
        }
        self._faults = storage
    }

    /// **Seal from a borrowed contiguous fault view.**
    ///
    /// Same crossing point as `init(value:faults:)` for any contiguous source
    /// (`List.withSpan`, array spans, arena slices).
    ///
    /// ### Use for
    /// Sealing faults from any `Span<E>` view without routing through a `List`.
    /// ### Do not use for
    /// Escaping the span — the faults are copied in, the view is not retained.
    @inlinable
    public init(value: T, faults: Span<E>) {
        self.value = value
        var storage = Faults()
        storage.reserveCapacity(faults.count)
        if !faults.isEmpty {
            faults.withUnsafeBufferPointer { buffer in
                storage.appendBuffer(buffer)
            }
        }
        self._faults = storage
    }

    /// **Record from an explicit-allocator fault buffer.**
    ///
    /// Appends faults accumulated in a `List<E>` into this Outcome.
    ///
    /// ### Use for
    /// Flushing a per-phase scratch `List` into a long-lived diagnostic Outcome.
    /// ### Do not use for
    /// The per-element path — call `record(_:)` directly when already holding `E`.
    @inlinable
    public mutating func record(contentsOf faults: borrowing List<E>) {
        self._faults.reserveCapacity(self._faults.count + faults.count)
        faults.withSpan { span in
            span.withUnsafeBufferPointer { buffer in
                self._faults.appendBuffer(buffer)
            }
        }
    }

    /// **Record from a borrowed contiguous fault view.**
    ///
    /// Appends faults from any `Span<E>` view into this Outcome.
    ///
    /// ### Use for
    /// Merging span-viewed faults (e.g. a slice of another buffer) into diagnostics.
    /// ### Do not use for
    /// Escaping the span — the faults are copied in, the view is not retained.
    @inlinable
    public mutating func record(contentsOf faults: Span<E>) {
        self._faults.reserveCapacity(self._faults.count + faults.count)
        if !faults.isEmpty {
            faults.withUnsafeBufferPointer { buffer in
                self._faults.appendBuffer(buffer)
            }
        }
    }
}

// MARK: - Array Extensions

extension Array {

    /// **Collect Outcome**
    ///
    /// Collapses an array of `Outcome`s into a single `Outcome` carrying all
    /// partial values and the full concatenated fault collection.
    ///
    /// All values are preserved regardless of whether any source `Outcome` has
    /// faults — consistent with product-type semantics.
    ///
    /// ```swift
    /// let outcomes = inputs.map(validate)      // [Outcome<T, MyError>]
    /// let combined = outcomes.collectOutcome() // Outcome<[T], MyError>
    /// ```
    @inlinable
    public func collectOutcome<T: Sendable, E: Error & Sendable, Faults: FaultStore & Sendable>()
        -> OutcomeBase<[T], E, Faults>
    where Element == OutcomeBase<T, E, Faults>, Faults.Element == E {
        collectOutcome(into: Faults.self)
    }

    /// **Collect Outcome (explicit aggregate store)**
    ///
    /// Same collapse as `collectOutcome()`, but the aggregate faults land in a
    /// caller-chosen store. Use this when the elements use bounded storage:
    /// the plain form reuses the element store, whose compile-time capacity may
    /// be smaller than the total number of faults across all elements.
    @inlinable
    public func collectOutcome<
        T: Sendable, E: Error & Sendable,
        Faults: FaultStore & Sendable, Aggregate: FaultStore & Sendable
    >(into aggregate: Aggregate.Type) -> OutcomeBase<[T], E, Aggregate>
    where Element == OutcomeBase<T, E, Faults>, Faults.Element == E, Aggregate.Element == E {
        var values: [T] = []
        values.reserveCapacity(count)
        var totalFaults = 0
        for outcome in self {
            totalFaults += outcome.faultCount
        }
        var faults = Aggregate()
        faults.reserveCapacity(totalFaults)
        for outcome in self {
            values.append(outcome.value)
            outcome._faults.forEachElement { faults.append($0) }
        }
        return OutcomeBase<[T], E, Aggregate>(value: values, faults: faults)
    }
}
