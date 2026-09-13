// Sources/Core/DataStructures/List.swift
import CoreCxx

/// A dynamic, growable contiguous list backed by an explicit or default procedural `Allocator`.
/// Modeled after Rust's `Vec<T>` and API-compatible with Swift's standard `Array`.
///
/// ### Design Characteristics
/// - **Zero ARC Overhead**: Move-only (`~Copyable`), deterministic lifecycle.
/// - **Geometric Growth**: Automatically reallocates with doubling capacity on overflow ($O(1)$ amortized append).
/// - **Procedural Allocator**: Backed by `Allocator` (`.default`, `.system`, `Arena`, or `PoolAllocator`).
/// - **Bitwise Relocation**: Resizing is a single unrolled `memcpy` without drop-glue overhead.
/// - **Zero-Copy Lending**: Lends non-escapable `Span<Element>` and `MutableSpan<Element>`.
public struct List<Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var buffer: UnsafeMutableBufferPointer<Element>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var allocator: Allocator

    // MARK: - Initializers

    /// Initializes an empty `List` with the specified initial capacity using the active default allocator.
    ///
    /// If `capacity` is 0, no memory is allocated upfront until the first element is appended.
    @inlinable
    public init(capacity: Int = 16, allocator: Allocator = .default) {
        let cap = max(capacity, 0)
        if cap > 0 {
            let totalBytes = cap * MemoryLayout<Element>.stride
            let align = MemoryLayout<Element>.alignment
            guard let raw = allocator.allocate(bytes: totalBytes, alignment: align) else {
                panic("List allocation failed")
            }
            let typed = raw.bindMemory(to: Element.self, capacity: cap)
            self.buffer = UnsafeMutableBufferPointer(start: typed, count: cap)
        } else {
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
        }
        self._count = 0
        self.allocator = allocator
    }

    /// Convenience initializer to allocate the `List` within an Arena.
    @inlinable
    public init(in arena: inout Arena, capacity: Int = 16) {
        var alloc: Allocator = .system
        arena.withAllocator { a in
            alloc = a
        }
        self.init(capacity: capacity, allocator: alloc)
    }

    /// Convenience initializer to allocate the `List` using an Arena pointer.
    /// Uses the pointer directly (`arenaPtr.allocator`) — no temporary,
    /// no writeback window: the handle addresses the pointee itself.
    @inlinable
    public init(in arenaPtr: UnsafeMutablePointer<Arena>, initialCapacity: Int = 16) {
        self.init(capacity: initialCapacity, allocator: arenaPtr.allocator)
    }

    /// Initializes a `List` containing the specified number of repeated values.
    @inlinable
    public init(
        repeating repeatedValue: Element,
        count: Int,
        allocator: Allocator = .default
    ) {
        precondition(count >= 0, "Count must be non-negative")
        self.init(capacity: max(count, 16), allocator: allocator)
        if count > 0, let base = buffer.baseAddress {
            base.initialize(repeating: repeatedValue, count: count)
            self._count = count
        }
    }

    /// Initializes a `List` from any Swift `Sequence`.
    @inlinable
    public init<S: Sequence>(
        contentsOf sequence: S,
        allocator: Allocator = .default
    ) where S.Element == Element {
        let cap = max(sequence.underestimatedCount, 16)
        self.init(capacity: cap, allocator: allocator)
        for element in sequence {
            self.append(element)
        }
    }

    /// Initializes a `List` by copying elements from a borrowed `Span`.
    @inlinable
    public init(span: Span<Element>, allocator: Allocator = .default) {
        let cap = max(span.count, 16)
        self.init(capacity: cap, allocator: allocator)
        if !span.isEmpty, let dst = buffer.baseAddress {
            span.withUnsafeBufferPointer { srcBuf in
                if let src = srcBuf.baseAddress {
                    dst.initialize(from: src, count: span.count)
                    _count = span.count
                }
            }
        }
    }

    #if !Embedded
        /// Initializes a `List` from a standard Swift `Array`.
        @inlinable
        public init(_ array: [Element], allocator: Allocator = .default) {
            let cap = max(array.count, 16)
            self.init(capacity: cap, allocator: allocator)
            if !array.isEmpty, let dst = buffer.baseAddress {
                array.withUnsafeBufferPointer { srcBuf in
                    if let src = srcBuf.baseAddress {
                        dst.initialize(from: src, count: array.count)
                        _count = array.count
                    }
                }
            }
        }

        /// Initializes a `List` from a Swift `ContiguousArray`.
        @inlinable
        public init(_ array: ContiguousArray<Element>, allocator: Allocator = .default) {
            let cap = max(array.count, 16)
            self.init(capacity: cap, allocator: allocator)
            if !array.isEmpty, let dst = buffer.baseAddress {
                array.withUnsafeBufferPointer { srcBuf in
                    if let src = srcBuf.baseAddress {
                        dst.initialize(from: src, count: array.count)
                        _count = array.count
                    }
                }
            }
        }
    #endif

    // MARK: - Properties

    /// Number of active elements currently stored in the list.
    @inlinable
    public var count: Int {
        _count
    }

    /// Current allocated capacity before reallocation is required.
    @inlinable
    public var capacity: Int {
        buffer.count
    }

    /// Whether the list contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Starting index (always 0).
    @inlinable
    public var startIndex: Int {
        0
    }

    /// Past-the-end index (equal to `count`).
    @inlinable
    public var endIndex: Int {
        _count
    }

    /// Valid index range of active elements (`0..<count`).
    @inlinable
    public var indices: Range<Int> {
        0..<_count
    }

    /// The first element of the list, or `nil` if empty.
    @inlinable
    public var first: Element? {
        _count > 0 ? buffer[0] : nil
    }

    /// The last element of the list, or `nil` if empty.
    @inlinable
    public var last: Element? {
        _count > 0 ? buffer[_count - 1] : nil
    }

    // MARK: - Subscripts

    /// Accesses the element at the specified index.
    public subscript(index: Int) -> Element {
        _read {
            precondition(index >= 0 && index < _count, "List index out of bounds")
            yield buffer[index]
        }
        _modify {
            precondition(index >= 0 && index < _count, "List index out of bounds")
            yield &buffer[index]
        }
    }

    // MARK: - Growth and Capacity

    /// Reserves capacity for at least `minimumCapacity` elements.
    /// Reallocates geometrically if `minimumCapacity` exceeds current capacity.
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        guard minimumCapacity > buffer.count else { return }
        grow(minimumCapacity: minimumCapacity)
    }

    /// Shrinks the list's allocated buffer to match its current `count`, freeing unused capacity.
    @inlinable
    public mutating func shrinkToFit() {
        guard buffer.count > _count else { return }
        if _count == 0 {
            if let base = buffer.baseAddress {
                let totalBytes = buffer.count * MemoryLayout<Element>.stride
                let align = MemoryLayout<Element>.alignment
                allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: totalBytes, alignment: align)
            }
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
            return
        }
        let newCap = _count
        let stride = MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        let newBytes = newCap * stride
        guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
            return
        }
        let typed = raw.bindMemory(to: Element.self, capacity: newCap)
        let newBuffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
        if let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }
        if let base = buffer.baseAddress {
            allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: buffer.count * stride, alignment: align)
        }
        self.buffer = newBuffer
    }

    @usableFromInline
    @inline(never)
    internal mutating func grow(minimumCapacity: Int = 0) {
        let currentCap = buffer.count
        var newCap = currentCap == 0 ? 16 : currentCap * 2
        if newCap < minimumCapacity {
            newCap = minimumCapacity
        }
        let stride = MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        let newBytes = newCap * stride

        // Fast path: backends with true reallocation (system realloc, mimalloc,
        // jemalloc) can often extend in place — one proc call, zero copy.
        // Backends without it (arenas copy, pools keep-or-reject) fall through.
        if let base = buffer.baseAddress {
            let oldBytes = currentCap * stride
            if let raw = allocator.resize(
                pointer: UnsafeMutableRawPointer(base),
                oldBytes: oldBytes,
                newBytes: newBytes,
                alignment: align
            ) {
                let typed = raw.bindMemory(to: Element.self, capacity: newCap)
                self.buffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
                return
            }
        } else if currentCap == 0 {
            // No live buffer yet: plain allocation, no resize possible.
            guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
                panic("List allocation failed")
            }
            let typed = raw.bindMemory(to: Element.self, capacity: newCap)
            self.buffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
            return
        }

        guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
            panic("List allocation failed")
        }
        let typed = raw.bindMemory(to: Element.self, capacity: newCap)
        let newBuffer = UnsafeMutableBufferPointer(start: typed, count: newCap)

        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }

        if let base = buffer.baseAddress {
            let oldBytes = currentCap * stride
            allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: oldBytes, alignment: align)
        }

        self.buffer = newBuffer
    }

    /// Attempts geometric growth, returning `false` (without modifying state)
    /// if the allocator cannot fulfill the request.
    @usableFromInline
    @inline(never)
    internal mutating func growSafely(minimumCapacity: Int = 0) -> Bool {
        let currentCap = buffer.count
        var newCap = currentCap == 0 ? 16 : currentCap * 2
        if newCap < minimumCapacity {
            newCap = minimumCapacity
        }
        let stride = MemoryLayout<Element>.stride
        let align = MemoryLayout<Element>.alignment
        let newBytes = newCap * stride

        // Fast path: in-place extension where the backend supports it.
        // A nil resize leaves all state untouched, so fallthrough is safe.
        if let base = buffer.baseAddress {
            let oldBytes = currentCap * stride
            if let raw = allocator.resize(
                pointer: UnsafeMutableRawPointer(base),
                oldBytes: oldBytes,
                newBytes: newBytes,
                alignment: align
            ) {
                let typed = raw.bindMemory(to: Element.self, capacity: newCap)
                self.buffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
                return true
            }
        } else if currentCap == 0 {
            guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
                return false
            }
            let typed = raw.bindMemory(to: Element.self, capacity: newCap)
            self.buffer = UnsafeMutableBufferPointer(start: typed, count: newCap)
            return true
        }

        guard let raw = allocator.allocate(bytes: newBytes, alignment: align) else {
            return false
        }
        let typed = raw.bindMemory(to: Element.self, capacity: newCap)
        let newBuffer = UnsafeMutableBufferPointer(start: typed, count: newCap)

        if _count > 0, let src = buffer.baseAddress, let dst = newBuffer.baseAddress {
            dst.initialize(from: src, count: _count)
        }

        if let base = buffer.baseAddress {
            let oldBytes = currentCap * stride
            allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: oldBytes, alignment: align)
        }

        self.buffer = newBuffer
        return true
    }

    // MARK: - Mutations

    /// Appends a new element to the end of the list, growing storage dynamically if needed.
    /// Growth is geometrically amortized (at most log2(n) growths per n appends),
    /// so the growth branch is marked cold to keep the append fast path compact.
    @inlinable
    public mutating func append(_ element: Element) {
        if _slowPath(_count == buffer.count) {
            grow()
        }
        buffer[_count] = element
        _count += 1
    }

    /// Attempts to append a new element, returning `false` without modifying
    /// state if the allocator cannot fulfill a growth request.
    @inlinable
    @discardableResult
    public mutating func tryAppend(_ element: Element) -> Bool {
        if _slowPath(_count == buffer.count) {
            guard growSafely() else { return false }
        }
        buffer[_count] = element
        _count += 1
        return true
    }

    /// Appends the elements of a sequence to the end of the list.
    @inlinable
    public mutating func append<S: Sequence>(contentsOf sequence: S) where S.Element == Element {
        let needed = _count + sequence.underestimatedCount
        if needed > buffer.count {
            reserveCapacity(needed)
        }
        for element in sequence {
            append(element)
        }
    }

    /// Appends the elements of a borrowed `Span` to the end of the list.
    @inlinable
    public mutating func append(contentsOf span: Span<Element>) {
        if span.isEmpty { return }
        reserveCapacity(_count + span.count)
        span.withUnsafeBufferPointer { srcBuf in
            if let src = srcBuf.baseAddress, let dst = buffer.baseAddress {
                (dst + _count).initialize(from: src, count: span.count)
                _count += span.count
            }
        }
    }

    /// Appends the elements of another borrowed `List` to the end of the list.
    @inlinable
    public mutating func append(contentsOf other: borrowing List<Element>) {
        if other.isEmpty { return }
        reserveCapacity(_count + other.count)
        other.withSpan { span in
            span.withUnsafeBufferPointer { srcBuf in
                if let src = srcBuf.baseAddress, let dst = buffer.baseAddress {
                    (dst + _count).initialize(from: src, count: other.count)
                    _count += other.count
                }
            }
        }
    }

    /// Inserts a new element at the specified index, shifting trailing elements right.
    @inlinable
    public mutating func insert(_ element: Element, at index: Int) {
        precondition(index >= 0 && index <= _count, "List insertion index out of bounds")
        if _count == buffer.count {
            grow()
        }
        let elementsToShift = _count - index
        if elementsToShift > 0, let base = buffer.baseAddress {
            let dst = UnsafeMutableRawPointer(base + index + 1)
            let src = UnsafeRawPointer(base + index)
            dst.copyMemory(from: src, byteCount: elementsToShift * MemoryLayout<Element>.stride)
        }
        buffer[index] = element
        _count += 1
    }

    /// Removes and returns the element at the specified index, shifting trailing elements left.
    @inlinable
    @discardableResult
    public mutating func remove(at index: Int) -> Element {
        precondition(index >= 0 && index < _count, "List index out of bounds")
        let removed = buffer[index]
        let elementsToShift = _count - index - 1
        if elementsToShift > 0, let base = buffer.baseAddress {
            let dst = UnsafeMutableRawPointer(base + index)
            let src = UnsafeRawPointer(base + index + 1)
            dst.copyMemory(from: src, byteCount: elementsToShift * MemoryLayout<Element>.stride)
        }
        _count -= 1
        return removed
    }

    /// Removes and returns the element at `index`, replacing it with the last element ($O(1)$ unordered removal).
    /// Matching Rust's `Vec::swap_remove`.
    @inlinable
    @discardableResult
    public mutating func swapRemove(at index: Int) -> Element {
        precondition(index >= 0 && index < _count, "List index out of bounds")
        let removed = buffer[index]
        let lastIdx = _count - 1
        if index != lastIdx {
            buffer[index] = buffer[lastIdx]
        }
        _count -= 1
        return removed
    }

    /// Removes and returns the last element, or `nil` if the list is empty.
    @inlinable
    public mutating func popLast() -> Element? {
        guard _count > 0 else { return nil }
        _count -= 1
        return buffer[_count]
    }

    /// Removes and returns the first element of the list.
    @inlinable
    @discardableResult
    public mutating func removeFirst() -> Element {
        precondition(_count > 0, "Cannot removeFirst from empty List")
        return remove(at: 0)
    }

    /// Removes and returns the last element of the list.
    @inlinable
    @discardableResult
    public mutating func removeLast() -> Element {
        precondition(_count > 0, "Cannot removeLast from empty List")
        _count -= 1
        return buffer[_count]
    }

    /// Clears the list. If `keepingCapacity` is false, deallocates the underlying buffer.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _count = 0
        if !keepingCapacity {
            if let base = buffer.baseAddress {
                let totalBytes = buffer.count * MemoryLayout<Element>.stride
                let align = MemoryLayout<Element>.alignment
                allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: totalBytes, alignment: align)
            }
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
        }
    }

    /// Exchanges the elements at the specified indices.
    @inlinable
    public mutating func swapAt(_ i: Int, _ j: Int) {
        precondition(i >= 0 && i < _count, "Index i out of bounds")
        precondition(j >= 0 && j < _count, "Index j out of bounds")
        if i != j {
            let tmp = buffer[i]
            buffer[i] = buffer[j]
            buffer[j] = tmp
        }
    }

    // MARK: - Iteration and Search

    /// Calls the given closure on each element in sequence.
    @inlinable
    public func forEach(_ body: (Element) throws -> Void) rethrows {
        for i in 0..<_count {
            try body(buffer[i])
        }
    }

    /// Returns a boolean indicating whether the list contains an element that satisfies the given predicate.
    @inlinable
    public func contains(where predicate: (Element) throws -> Bool) rethrows -> Bool {
        for i in 0..<_count {
            if try predicate(buffer[i]) {
                return true
            }
        }
        return false
    }

    /// Returns the first index where the given predicate returns `true`.
    @inlinable
    public func firstIndex(where predicate: (Element) throws -> Bool) rethrows -> Int? {
        for i in 0..<_count {
            if try predicate(buffer[i]) {
                return i
            }
        }
        return nil
    }

    // MARK: - Zero-Copy Span Views

    /// Lends a non-escapable read-only `Span` over the active elements tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        if _count == 0 {
            return Span()
        }
        return Span(_unsafeElements: buffer).extracting(0..<_count)
    }

    /// Executes a closure with a borrowed read-only `Span` over active elements.
    @inlinable
    public func withSpan<R>(_ body: (Span<Element>) throws -> R) rethrows -> R {
        if _count == 0 {
            return try body(Span())
        }
        let full = Span(_unsafeElements: buffer)
        let active = full.extracting(0..<_count)
        return try body(active)
    }

    /// Executes a closure with an exclusive mutable `MutableSpan` over active elements.
    @inlinable
    public mutating func withMutableSpan<R>(
        _ body: (inout MutableSpan<Element>) throws -> R
    ) rethrows -> R {
        if _count == 0 {
            var empty = MutableSpan(_unsafeElements: buffer)
            return try body(&empty)
        }
        var full = MutableSpan(_unsafeElements: buffer)
        var active = full._mutatingExtracting(0..<_count)
        return try body(&active)
    }

    // MARK: - Deinitialization

    deinit {
        if let base = buffer.baseAddress {
            let totalBytes = buffer.count * MemoryLayout<Element>.stride
            let align = MemoryLayout<Element>.alignment
            allocator.deallocate(pointer: UnsafeMutableRawPointer(base), bytes: totalBytes, alignment: align)
        }
    }
}

// MARK: - Equatable

extension List: Equatable where Element: Equatable {
    @inlinable
    public static func == (lhs: borrowing List, rhs: borrowing List) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] {
                return false
            }
        }
        return true
    }
}

extension List where Element: Equatable {
    /// Returns a boolean indicating whether the list contains the given element.
    @inlinable
    public func contains(_ element: Element) -> Bool {
        for i in 0..<_count {
            if buffer[i] == element {
                return true
            }
        }
        return false
    }

    /// Returns the first index of the given element, or `nil` if not found.
    @inlinable
    public func firstIndex(of element: Element) -> Int? {
        for i in 0..<_count {
            if buffer[i] == element {
                return i
            }
        }
        return nil
    }
}

// MARK: - Swift Builtin Array Interop

#if !Embedded
    extension List {
        /// Converts the `List` into a standard Swift `Array`.
        @inlinable
        public func toArray() -> [Element] {
            var result = [Element]()
            result.reserveCapacity(_count)
            if let base = buffer.baseAddress, _count > 0 {
                let buf = UnsafeBufferPointer(start: base, count: _count)
                result.append(contentsOf: buf)
            }
            return result
        }

        /// Converts the `List` into a standard Swift `ContiguousArray`.
        @inlinable
        public func toContiguousArray() -> ContiguousArray<Element> {
            var result = ContiguousArray<Element>()
            result.reserveCapacity(_count)
            if let base = buffer.baseAddress, _count > 0 {
                let buf = UnsafeBufferPointer(start: base, count: _count)
                result.append(contentsOf: buf)
            }
            return result
        }
    }
#endif
