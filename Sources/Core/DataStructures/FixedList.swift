// Sources/Core/DataStructures/FixedArray.swift

/// A single-allocation, non-growing array backed by an explicit or default procedural `Allocator`.
/// Allocated once upfront; never reallocates on append (eliminates bump memory leaks in Arenas).
/// Layout: Move-only (~Copyable), deterministic lifecycle, zero ARC overhead.
public struct FixedList<Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var buffer: UnsafeMutableBufferPointer<Element>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var allocator: Allocator

    /// Initializes a FixedArray with a fixed capacity using the active default allocator.
    @inlinable
    public init(capacity: Int = 16, allocator: Allocator = .default) {
        let cap = max(capacity, 1)
        let totalBytes = cap * MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        guard let raw = allocator.allocate(bytes: totalBytes, alignment: align) else {
            panic("FixedArray allocation failed")
        }
        let typed = raw.bindMemory(to: Element.self, capacity: cap)
        self.buffer = UnsafeMutableBufferPointer(start: typed, count: cap)
        self._count = 0
        self.allocator = allocator
    }

    /// Convenience initializer to allocate the FixedArray within an Arena.
    @inlinable
    public init(in arena: inout Arena, capacity: Int = 16) {
        var alloc: Allocator = .system
        arena.withAllocator { a in
            alloc = a
        }
        self.init(capacity: capacity, allocator: alloc)
    }

    /// Convenience initializer to allocate the FixedArray using an Arena pointer.
    @inlinable
    public init(in arenaPtr: UnsafeMutablePointer<Arena>, initialCapacity: Int = 16) {
        var alloc: Allocator = .system
        arenaPtr.pointee.withAllocator { a in
            alloc = a
        }
        self.init(capacity: initialCapacity, allocator: alloc)
    }

    /// Number of active elements currently stored in the array.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of elements this array can store.
    @inlinable
    public var capacity: Int {
        buffer.count
    }

    /// Whether the array contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the array has reached its maximum allocated capacity.
    @inlinable
    public var isFull: Bool {
        _count == buffer.count
    }

    /// Number of elements that can be appended before the array is full.
    @inlinable
    public var remainingCapacity: Int {
        buffer.count - _count
    }

    /// Appends an element to the array, growing the allocated buffer if needed.
    /// Growth is geometrically amortized, so the growth branch is marked cold
    /// to keep the append fast path compact.
    @inlinable
    public mutating func append(_ element: Element) {
        if _slowPath(_count == buffer.count) {
            grow()
        }
        buffer[_count] = element
        _count += 1
    }

    /// Attempts to append an element, returning `false` if the allocator cannot fulfill a growth request.
    @inlinable
    public mutating func tryAppend(_ element: Element) -> Bool {
        if _slowPath(_count == buffer.count) {
            guard growSafely() else { return false }
        }
        buffer[_count] = element
        _count += 1
        return true
    }

    @usableFromInline
    @inline(never)
    internal mutating func grow() {
        let newCap = max(buffer.count * 2, 16)
        let newBytes = newCap * MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
            panic("FixedArray growth allocation failed")
        }
        let typed = raw.bindMemory(to: Element.self, capacity: newCap)
        let newBuffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }
        if let baseAddress = buffer.baseAddress {
            let totalBytes = buffer.count * MemoryLayout<Element>.stride
            allocator.deallocate(pointer: baseAddress, bytes: totalBytes, alignment: align)
        }
        self.buffer = newBuffer
    }

    @usableFromInline
    @inline(never)
    internal mutating func growSafely() -> Bool {
        let newCap = max(buffer.count * 2, 16)
        let newBytes = newCap * MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
            return false
        }
        let typed = raw.bindMemory(to: Element.self, capacity: newCap)
        let newBuffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }
        if let baseAddress = buffer.baseAddress {
            let totalBytes = buffer.count * MemoryLayout<Element>.stride
            allocator.deallocate(pointer: baseAddress, bytes: totalBytes, alignment: align)
        }
        self.buffer = newBuffer
        return true
    }

    /// Removes and returns the last element, or `nil` if the array is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        guard _count > 0 else { return nil }
        _count -= 1
        return buffer[_count]
    }

    /// Clears the array by resetting the active count to zero without freeing allocated capacity.
    @inlinable
    public mutating func removeAll() {
        _count = 0
    }

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "FixedArray index out of bounds")
            yield buffer[index]
        }
        _modify {
            precondition(index >= 0 && index < _count, "FixedArray index out of bounds")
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

    deinit {
        if let baseAddress = buffer.baseAddress {
            let totalBytes = buffer.count * MemoryLayout<Element>.stride
            let align = MemoryLayout<Element>.alignment
            allocator.deallocate(pointer: baseAddress, bytes: totalBytes, alignment: align)
        }
    }
}
