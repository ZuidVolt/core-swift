// Sources/Core/DataStructures/InlineVector.swift

/// An inline dynamic vector with a maximum capacity fixed at compile time.
/// Storage is allocated 100% inline (on the stack or inside enclosing structs); zero heap allocation.
public struct InlineList<Element, let Capacity: Int>: ~Copyable {
    @usableFromInline
    internal var storage: InlineArray<Capacity, Element>

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty InlineVector with underlying inline slots initialized to a repeating value.
    @inlinable
    public init(repeating value: Element) {
        self.storage = InlineArray(repeating: value)
        self._count = 0
    }

    /// Number of active elements currently in the vector.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of elements this vector can store inline.
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the vector contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the vector has reached its compile-time maximum capacity.
    @inlinable
    public var isFull: Bool {
        _count == Capacity
    }

    /// Appends an element in-place. Traps with a precondition failure if the vector is full.
    @inlinable
    public mutating func append(_ element: Element) {
        precondition(_count < Capacity, "InlineVector capacity exceeded")
        storage[_count] = element
        _count += 1
    }

    /// Attempts to append an element in-place.
    /// Returns `false` without modifying state if the array has reached maximum capacity.
    @inlinable
    public mutating func tryAppend(_ element: Element) -> Bool {
        guard _count < Capacity else { return false }
        storage[_count] = element
        _count += 1
        return true
    }

    /// Removes and returns the last element, or `nil` if the array is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        guard _count > 0 else { return nil }
        _count -= 1
        return storage[_count]
    }

    /// Clears all elements by resetting the active count to zero.
    @inlinable
    public mutating func removeAll() {
        _count = 0
    }

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "Index out of bounds")
            yield storage[index]
        }
        _modify {
            precondition(index >= 0 && index < _count, "Index out of bounds")
            yield &storage[index]
        }
    }

    /// Lends a non-escapable read-only Span over the active elements tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        storage.span.extracting(0..<_count)
    }

    /// Executes a closure with a borrowed read-only Span over the active elements.
    @inlinable
    public borrowing func withSpan<R>(_ body: (Span<Element>) throws -> R) rethrows -> R {
        let activeSpan = storage.span.extracting(0..<_count)
        return try body(activeSpan)
    }

    /// Executes a closure with an exclusive mutable Span over the active elements.
    @inlinable
    public mutating func withMutableSpan<R>(
        _ body: (inout MutableSpan<Element>) throws -> R
    ) rethrows -> R {
        var fullSpan = storage.mutableSpan
        var activeSpan = fullSpan._mutatingExtracting(0..<_count)
        return try body(&activeSpan)
    }
}

extension InlineList where Element: ExpressibleByIntegerLiteral {
    /// Convenience initializer for numeric / integer types initialized to 0.
    @inlinable
    public init() {
        self.init(repeating: 0)
    }
}
