// Sources/Core/ErrorHandling/FaultStorage.swift

// MARK: - Fault Store

/// **Fault Store**
///
/// The pluggable fault storage behind an `Outcome`.
///
/// `OutcomeBase` is generic over the container that holds accumulated faults:
/// the default `Outcome<T, E>` stores them in a compiler-managed `[E]`, while a
/// bounded-memory caller can run the same pipeline over `InlineFaults` (fixed
/// capacity, fully inline, zero heap) without changing pipeline code.
///
/// ### Use for
/// Choosing the memory domain of a diagnostic pipeline: heap array for hosted
/// boundaries, inline buffer for bare-metal or allocation-averse code.
/// ### Do not use for
/// Sharing faults across copies through a runtime allocator: a `FaultStore` is
/// a value type, so arena-backed storage would alias across copies. Arena
/// accumulation belongs in `List<E>` and is sealed into an `Outcome` once via
/// `OutcomeBase.init(value:faults:)`.
@_documentation(visibility: internal)
public protocol FaultStore<Element>: Copyable {
    associatedtype Element

    /// Creates an empty store.
    init()

    /// Number of stored faults.
    var count: Int { get }

    /// Whether no faults are stored.
    var isEmpty: Bool { get }

    /// The first stored fault, if any.
    var first: Element? { get }

    /// A contiguous snapshot of the stored faults. `[Element]` returns itself
    /// (copy-on-write, no element copy); other stores build a fresh array.
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored,
        reason: "Boundary snapshot by contract: [E] returns itself; bounded stores materialize once on exit")
    var elements: [Element] { get }

    /// Ensures room for at least `minimumCapacity` faults where the storage
    /// supports reserving (inline storage ignores this).
    mutating func reserveCapacity(_ minimumCapacity: Int)

    /// Appends one fault.
    mutating func append(_ fault: Element)

    /// Appends every fault from another store of the same kind.
    mutating func appendFaults(contentsOf other: Self)

    /// Appends faults from a borrowed contiguous buffer.
    mutating func appendBuffer(_ buffer: UnsafeBufferPointer<Element>)

    /// Calls `body` on each stored fault in order.
    borrowing func forEachElement(_ body: (Element) -> Void)
}

extension FaultStore {
    /// Default snapshot: one array, filled by iteration.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored,
        reason: "Boundary snapshot by contract: [E] returns itself; bounded stores materialize once on exit")
    public var elements: [Element] {
        var array: [Element] = []
        array.reserveCapacity(count)
        forEachElement { array.append($0) }
        return array
    }

    /// Default reservation: storage without a reserve knob ignores it.
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {}

    /// Default buffer append: reserve once, then append element-wise.
    @inlinable
    public mutating func appendBuffer(_ buffer: UnsafeBufferPointer<Element>) {
        reserveCapacity(count + buffer.count)
        for index in 0..<buffer.count {
            append(buffer[index])
        }
    }
}

// MARK: - Array (the default store)

extension Array: FaultStore {
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored,
        reason: "Boundary snapshot by contract: [E] returns itself; bounded stores materialize once on exit")
    public var elements: [Element] { self }

    @inlinable
    public mutating func appendFaults(contentsOf other: Self) {
        reserveCapacity(count + other.count)
        for fault in other {
            append(fault)
        }
    }

    @inlinable
    public borrowing func forEachElement(_ body: (Element) -> Void) {
        for index in 0..<count {
            body(self[index])
        }
    }
}

// MARK: - Inline Faults

/// A fixed-capacity, fully inline fault store.
///
/// Storage is `InlineArray<Capacity, Element?>`, so it works for any `Element`
/// (including ARC-managed error payloads) and never touches the heap. Appending
/// past `Capacity` traps; `tryAppend` reports the overflow instead.
///
/// ### Example
/// ```swift
/// var faults = InlineFaults<4, ParseFault>()
/// faults.append(.invalidToken)
/// let outcome = InlineOutcome<Int, ParseFault, 4>(value: 1, faults: faults)
/// ```
public struct InlineFaults<let Capacity: Int, Element>: Copyable {

    @usableFromInline
    internal var _storage: InlineArray<Capacity, Element?>

    @usableFromInline
    internal var _count: Int

    /// Creates an empty inline fault store with every slot vacant.
    @inlinable
    public init() {
        self._storage = InlineArray(repeating: nil)
        self._count = 0
    }

    /// Number of stored faults.
    @inlinable
    public var count: Int { _count }

    /// Compile-time capacity.
    @inlinable
    public var capacity: Int { Capacity }

    /// Whether no faults are stored.
    @inlinable
    public var isEmpty: Bool { _count == 0 }

    /// Whether the store has reached its compile-time capacity.
    @inlinable
    public var isFull: Bool { _count == Capacity }

    /// The first stored fault, if any.
    @inlinable
    public var first: Element? { _count > 0 ? _storage[0] : nil }

    /// Accesses a stored fault.
    @inlinable
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "InlineFaults index out of bounds")
            yield _storage[index]!
        }
    }

    /// Appends one fault. Traps if the store is full.
    @inlinable
    public mutating func append(_ fault: Element) {
        precondition(_count < Capacity, "InlineFaults capacity exceeded")
        _storage[_count] = fault
        _count += 1
    }

    /// Attempts to append one fault, returning `false` when full.
    @inlinable
    @discardableResult
    public mutating func tryAppend(_ fault: Element) -> Bool {
        guard _count < Capacity else { return false }
        _storage[_count] = fault
        _count += 1
        return true
    }

    /// Releases every stored fault and resets the count.
    @inlinable
    public mutating func removeAll() {
        for index in 0..<_count {
            _storage[index] = nil
        }
        _count = 0
    }
}

extension InlineFaults: Sendable where Element: Sendable {}

extension InlineFaults: Equatable where Element: Equatable {
    @inlinable
    public static func == (lhs: InlineFaults, rhs: InlineFaults) -> Bool {
        guard lhs._count == rhs._count else { return false }
        for index in 0..<lhs._count where lhs._storage[index] != rhs._storage[index] {
            return false
        }
        return true
    }
}

extension InlineFaults: FaultStore where Element: Copyable {
    @inlinable
    public borrowing func forEachElement(_ body: (Element) -> Void) {
        for index in 0..<_count {
            body(_storage[index]!)
        }
    }

    @inlinable
    public mutating func appendFaults(contentsOf other: Self) {
        precondition(_count + other._count <= Capacity, "InlineFaults capacity exceeded")
        other.forEachElement { append($0) }
    }
}
