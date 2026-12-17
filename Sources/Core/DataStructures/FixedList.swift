// Sources/Core/DataStructures/FixedList.swift

/// A fixed-capacity list with a maximum capacity fixed at compile time.
///
/// Backed by exactly one `List` buffer reserved upfront for `MaxCapacity`
/// elements through an explicit procedural `Allocator` — it never grows, so
/// steady-state use performs zero allocations and never orphans bump memory in
/// Arenas. The middle tier between `List` (unbounded geometric growth) and
/// `InlineList` (fully stack-resident):
/// - **One upfront allocation**: the full `MaxCapacity` buffer is reserved at
///   init; `append` past the ceiling traps, `tryAppend` returns `false`.
/// - **Deterministic footprint**: worst-case memory is known before first insert.
/// - **Zero ARC overhead**: move-only (`~Copyable`), deterministic lifecycle.
///
/// `Element: BitwiseCopyable` is required so the buffer can relocate with a
/// single `memcpy` without drop-glue or retain/release traffic.
public struct FixedList<let MaxCapacity: Int, Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var storage: List<Element>

    /// Initializes an empty bounded list, reserving the full `MaxCapacity`
    /// buffer upfront in a single allocation using an explicit allocator
    /// (defaults to the active `Allocator.default`).
    @inlinable
    public init(allocator: Allocator = .default) {
        self.storage = List<Element>(capacity: MaxCapacity, allocator: allocator)
    }

    /// Convenience initializer reserving the buffer within an Arena.
    @inlinable
    public init(in arena: inout Arena) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(allocator: alloc)
    }

    /// Convenience initializer reserving the buffer using an Arena pointer.
    /// Uses the pointer directly (`arenaPtr.allocator`) — no temporary,
    /// no writeback window: the handle addresses the pointee itself.
    @inlinable
    public init(in arenaPtr: UnsafeMutablePointer<Arena>) {
        self.init(allocator: arenaPtr.allocator)
    }

    /// Number of active elements currently stored in the list.
    @inlinable
    public var count: Int {
        storage.count
    }

    /// Compile-time maximum number of elements this list can store.
    @inlinable
    public var capacity: Int {
        MaxCapacity
    }

    /// Whether the list contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        storage.isEmpty
    }

    /// Whether the list has reached its maximum compile-time capacity.
    @inlinable
    public var isFull: Bool {
        storage.count == MaxCapacity
    }

    /// Number of elements that can be appended before the list is full.
    @inlinable
    public var remainingCapacity: Int {
        MaxCapacity - storage.count
    }

    /// Appends an element. Traps if the list is already at capacity —
    /// use `tryAppend` for fallible inserts.
    @inlinable
    public mutating func append(_ element: Element) {
        guard storage.count < MaxCapacity else {
            panic("BoundedList capacity exceeded")
        }
        storage.append(element)
    }

    /// Attempts to append an element, returning `false` without modifying
    /// state if the list is full.
    @inlinable
    @discardableResult
    public mutating func tryAppend(_ element: Element) -> Bool {
        guard storage.count < MaxCapacity else { return false }
        storage.append(element)
        return true
    }

    /// Removes and returns the last element, or `nil` if the list is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        storage.popLast()
    }

    /// Clears the list, keeping the reserved buffer for reuse by default.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = true) {
        storage.removeAll(keepingCapacity: keepingCapacity)
    }

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < storage.count, "BoundedList index out of bounds")
            yield storage[index]
        }
        _modify {
            precondition(index >= 0 && index < storage.count, "BoundedList index out of bounds")
            yield &storage[index]
        }
    }

    /// Lends a non-escapable read-only `Span` over the active elements tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        storage.asSpan()
    }

    /// Executes a closure with a borrowed read-only `Span` over the active elements.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) rethrows -> R {
        try storage.withSpan(body)
    }

    /// Executes a closure with an exclusive mutable `Span` over the active elements.
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableSpan<Element>) throws(E) -> R
    ) rethrows -> R {
        try storage.withMutableSpan(body)
    }

    deinit {
        // Storage deinitializes itself through its own Allocator handle.
    }
}

// MARK: - Equatable

extension FixedList: Equatable where Element: Equatable {
    @inlinable
    public static func == (lhs: borrowing FixedList, rhs: borrowing FixedList) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] { return false }
        }
        return true
    }
}

// MARK: - Swift Builtin Array Interop

#if !Embedded
    extension FixedList {
        /// Converts the `BoundedList` into a standard Swift `Array`.
        @inlinable
        @diagnose(
            ReturnTypeImplicitCopy, as: ignored,
            reason: "Snapshot accessor by contract; iteration twins cover hot paths")
        public func toArray() -> [Element] {
            storage.toArray()
        }

        /// Converts the `BoundedList` into a standard Swift `ContiguousArray`.
        @inlinable
        public func toContiguousArray() -> ContiguousArray<Element> {
            storage.toContiguousArray()
        }
    }
#endif
