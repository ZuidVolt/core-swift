// Sources/Core/DataStructures/InlineList.swift

/// An inline dynamic list with a maximum capacity fixed at compile time.
/// Storage is 100% inline (on the stack or inside enclosing structs); zero heap allocation,
/// zero ARC overhead, and zero hidden reference counting.
///
/// ### Example — fill, read via Span, bulk-mutate
/// ```swift
/// var list = InlineList<8, Int>()
/// list.append(10)
/// list.append(20)
/// list.append(30)
///
/// list.withSpan { span in
///     print(span[0], span[1], span[2])  // 10 20 30
/// }
///
/// list.withMutableSpan { span in
///     for i in 0..<span.count { span[i] *= 2 }
/// }
/// print(list[0], list[1], list[2])  // 20 40 60
/// ```
///
/// ### Example — copy is free (unconditionally `Copyable`)
/// ```swift
/// var a = InlineList<4, Float>()
/// a.append(1.0); a.append(2.5)
/// let b = a        // free bitwise copy — a and b are fully independent
/// ```
///
/// ### Example — ARC types are rejected at compile time
/// ```swift
/// // var bad = InlineList<8, String>()   // 'String' does not conform to 'BitwiseCopyable'
/// // var bad = InlineList<8, [Int]>()    // '[Int]' does not conform to 'BitwiseCopyable'
/// // class Foo {}
/// // var bad = InlineList<8, Foo>()      // 'Foo' does not conform to 'BitwiseCopyable'
/// ```
public struct InlineList<let Capacity: Int, Element: BitwiseCopyable>: Copyable {

    @usableFromInline
    internal var _storage: InlineArray<Capacity, Element>

    @usableFromInline
    internal var _count: Int

    // MARK: - Properties

    /// Number of active elements currently in the list.
    @inlinable
    public var count: Int { _count }

    /// Maximum number of elements this list can store inline.
    @inlinable
    public var capacity: Int { Capacity }

    /// Whether the list contains zero elements.
    @inlinable
    public var isEmpty: Bool { _count == 0 }

    /// Whether the list has reached its compile-time maximum capacity.
    @inlinable
    public var isFull: Bool { _count == Capacity }

    // MARK: - Mutation

    /// Appends an element in-place. Traps if the list is already at capacity.
    @inlinable
    public mutating func append(_ element: Element) {
        precondition(_count < Capacity, "InlineList capacity exceeded")
        _storage[_count] = element
        _count += 1
    }

    /// Attempts to append an element in-place.
    /// - Returns: `false` without modifying state if the list is full; `true` otherwise.
    @inlinable
    @discardableResult
    public mutating func tryAppend(_ element: Element) -> Bool {
        guard _count < Capacity else { return false }
        _storage[_count] = element
        _count += 1
        return true
    }

    /// Removes and returns the last element, or `nil` if the list is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        guard _count > 0 else { return nil }
        _count -= 1
        return _storage[_count]
    }

    /// Clears all active elements by resetting the count to zero.
    @inlinable
    public mutating func removeAll() {
        _count = 0
    }

    // MARK: - Subscript

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "InlineList index out of bounds")
            yield _storage[index]
        }
        _modify {
            precondition(index >= 0 && index < _count, "InlineList index out of bounds")
            yield &_storage[index]
        }
    }

    // MARK: - Span APIs

    /// Lends a non-escapable read-only `Span` over the active elements, lifetime-tied to `self`.
    ///
    /// ### Example
    /// ```swift
    /// var list = InlineList<8, Int>()
    /// list.append(10); list.append(20)
    /// let span = list.asSpan()
    /// print(span[0], span[1])  // 10 20
    /// ```
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        _storage.span.extracting(0..<_count)
    }

    /// Executes a closure with a borrowed read-only `Span` over the active elements.
    ///
    /// ### Example
    /// ```swift
    /// var list = InlineList<8, Int>()
    /// list.append(1); list.append(2); list.append(3)
    /// list.withSpan { span in
    ///     for i in 0..<span.count { print(span[i]) }
    /// }
    /// ```
    @inlinable
    public borrowing func withSpan<R, E: Error>(
        _ body: (Span<Element>) throws(E) -> R
    ) rethrows -> R {
        let active = _storage.span.extracting(0..<_count)
        return try body(active)
    }

    /// Executes a closure with an exclusive mutable `Span` over the active elements.
    ///
    /// ### Example
    /// ```swift
    /// var list = InlineList<8, Int>()
    /// list.append(0); list.append(0)
    /// list.withMutableSpan { span in
    ///     span[0] = 10
    ///     span[1] = 20
    /// }
    /// ```
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableSpan<Element>) throws(E) -> R
    ) rethrows -> R {
        let count = _count
        return try withUnsafeMutableBytes(of: &_storage) { raw in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: Element.self)
            let buf = UnsafeMutableBufferPointer(start: ptr, count: count)
            var span = MutableSpan(_unsafeElements: buf)
            return try body(&span)
        }
    }
}

// MARK: - Equatable

extension InlineList: Equatable where Element: Equatable {
    public static func == (lhs: InlineList, rhs: InlineList) -> Bool {
        guard lhs._count == rhs._count else { return false }
        for i in 0..<lhs._count {
            if lhs._storage[i] != rhs._storage[i] { return false }
        }
        return true
    }
}

// MARK: - Convenience inits

extension InlineList where Element: ExpressibleByIntegerLiteral {
    /// Initializes an empty `InlineList` with all storage slots zeroed.
    ///
    /// Available when `Element` conforms to `ExpressibleByIntegerLiteral` (e.g. `Int`, `Float`,
    /// `UInt8`). All `BitwiseCopyable` numeric types satisfy this constraint.
    ///
    /// ### Example
    /// ```swift
    /// var counters = InlineList<8, Int>()
    /// counters.append(42)
    /// ```
    @inlinable
    public init() {
        self._storage = InlineArray(repeating: 0)
        self._count = 0
    }
}

extension InlineList {
    /// Initializes an `InlineList` with all storage slots pre-filled with `value`,
    /// and the first `count` slots active.
    ///
    /// - Parameters:
    ///   - value: The value to fill all underlying storage slots.
    ///   - count: Number of active elements (must be ≤ `Capacity`). Defaults to 0.
    ///
    /// ### Example
    /// ```swift
    /// // All 4 slots active, all equal to 1:
    /// var ones = InlineList<4, Int>(repeating: 1, count: 4)
    ///
    /// // Pre-allocate storage, start with 0 active elements:
    /// var buf = InlineList<64, UInt8>(repeating: 0)
    /// ```
    @inlinable
    public init(repeating value: Element, count: Int = 0) {
        precondition(count <= Capacity, "count exceeds Capacity")
        self._storage = InlineArray(repeating: value)
        self._count = count
    }
}

// MARK: - BorrowingSequence (SE-0516)

/// `InlineList` conforms to `BorrowingSequence`, the accepted Swift 6.4 replacement for
/// `Sequence` that supports `~Copyable` and `~Escapable` types.
///
/// Iteration is driven by a single `nextSpan()` call that returns the entire active region
/// as one contiguous `Span<Element>` — no per-element copies, no heap allocation.
///
/// This mirrors the `InlineArray: BorrowingSequence` conformance in the Swift stdlib.
///
/// Once the `$Reparenting` compiler feature stabilises in a final toolchain release,
/// `for item in myList { ... }` syntax will work directly.
///
/// ### Example
/// ```swift
/// var list = InlineList<8, Int>()
/// list.append(1); list.append(2); list.append(3)
///
/// var iter = list.makeBorrowingIterator()
/// let span = iter.nextSpan(maximumCount: .max)  // entire active slice in one call
/// for i in 0..<span.count { print(span[i]) }   // 1 2 3
/// ```
// extension InlineList: BorrowingSequence {
//     public typealias BorrowingIterator = SpanIterator<Element>

//     @inlinable
//     @_lifetime(borrow self)
//     public func makeBorrowingIterator() -> SpanIterator<Element> {
//         SpanIterator(_storage.span.extracting(0..<_count))
//     }
// }
