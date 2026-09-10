// Sources/Core/DataStructures/ArenaArray.swift

/// A resizable dynamic array allocated inside an explicit Arena.
/// Memory growth bumps within the arena; bulk deallocation occurs when the Arena resets or exits scope.
/// Strictly move-only (~Copyable) to prevent aliased mutations on arena memory.
public struct ArenaArray<Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var buffer: UnsafeMutableBufferPointer<Element>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var arena: UnsafeMutablePointer<Arena>

    /// Initializes a new dynamic array allocated within the supplied arena.
    @inlinable
    public init(in arena: UnsafeMutablePointer<Arena>, initialCapacity: Int = 16) {
        let cap = max(initialCapacity, 1)
        self.arena = arena
        guard let buf = arena.pointee.allocate(Element.self, count: cap) else {
            fatalError("Failed to allocate initial buffer in Arena")
        }
        self.buffer = buf
        self._count = 0
    }

    /// Number of elements currently stored in the array.
    @inlinable
    public var count: Int {
        _count
    }

    /// Total capacity currently allocated in the arena buffer.
    @inlinable
    public var capacity: Int {
        buffer.count
    }

    /// Whether the array contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Appends an element to the array, growing the arena buffer if needed.
    @inlinable
    public mutating func append(_ element: Element) {
        if _count == buffer.count {
            grow()
        }
        buffer[_count] = element
        _count += 1
    }

    /// Attempts to append an element, returning `false` if the arena cannot fulfill a growth request.
    @inlinable
    public mutating func tryAppend(_ element: Element) -> Bool {
        if _count == buffer.count {
            guard growSafely() else { return false }
        }
        buffer[_count] = element
        _count += 1
        return true
    }

    /// Removes and returns the last element, or `nil` if the array is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        guard _count > 0 else { return nil }
        _count -= 1
        return buffer[_count]
    }

    /// Clears the array by resetting the element count to zero without freeing arena capacity.
    @inlinable
    public mutating func removeAll() {
        _count = 0
    }

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "Index out of bounds")
            yield buffer[index]
        }
        _modify {
            precondition(index >= 0 && index < _count, "Index out of bounds")
            yield &buffer[index]
        }
    }

    /// Lends a non-escapable read-only Span over the active elements tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        Span(_unsafeElements: buffer).extracting(0..<_count)
    }

    /// Executes a closure with a borrowed read-only Span over the active elements.
    @inlinable
    public func withSpan<R>(_ body: (Span<Element>) throws -> R) rethrows -> R {
        let full = Span(_unsafeElements: buffer)
        let active = full.extracting(0..<_count)
        return try body(active)
    }

    /// Executes a closure with an exclusive mutable Span over the active elements.
    @inlinable
    public mutating func withMutableSpan<R>(
        _ body: (inout MutableSpan<Element>) throws -> R
    ) rethrows -> R {
        var full = MutableSpan(_unsafeElements: buffer)
        var active = full._mutatingExtracting(0..<_count)
        return try body(&active)
    }

    @usableFromInline
    @inline(never)
    internal mutating func grow() {
        let newCap = buffer.count * 2
        guard let newBuffer = arena.pointee.allocate(Element.self, count: newCap) else {
            fatalError("Arena exhausted during ArenaArray growth")
        }
        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }
        self.buffer = newBuffer
    }

    @usableFromInline
    @inline(never)
    internal mutating func growSafely() -> Bool {
        let newCap = buffer.count * 2
        guard let newBuffer = arena.pointee.allocate(Element.self, count: newCap) else {
            return false
        }
        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }
        self.buffer = newBuffer
        return true
    }
}
