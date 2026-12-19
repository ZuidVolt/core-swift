// Sources/Core/DataStructures/List.swift
import CoreCxx

/// A dynamic, growable contiguous list of `BitwiseCopyable` elements, backed by an
/// explicit procedural `Allocator` or by `Allocator.default`.
///
/// `List` follows Rust's `Vec<T>` and is API-compatible with Swift's `Array`.
///
/// ### Design characteristics
/// - **Zero ARC overhead**: move-only (`~Copyable`), deterministic lifecycle.
/// - **Geometric growth**: doubles capacity on overflow, so appends are $O(1)$
///   amortized. The first allocation is 16 elements.
/// - **Procedural allocator**: `.default`, `.system`, `Arena`, `PoolAllocator`, ...
/// - **Bitwise relocation**: `Element` is `BitwiseCopyable`, so growing is a plain
///   memory copy with no drop glue, and `deinit` has no elements to destroy.
/// - **Zero-copy lending**: lends non-escapable `Span<Element>` and `MutableSpan<Element>`.
///
/// ### Ownership and lifetime contract
/// - The list owns its buffer and frees it through its own `allocator` handle in
///   `deinit`. Nothing else may free that memory.
/// - `List` is move-only. Moving transfers the buffer and the handle, and a
///   moved-from value is never deinitialized, so the buffer is freed exactly once.
/// - Growth reallocates. It first asks `Allocator.resize`, which some backends can
///   satisfy in place. Otherwise it allocates a new block, copies the elements,
///   and frees the old block.
/// - With a bump `Arena`, `free` does nothing and `resize` always bumps forward.
///   Every grow or shrink therefore orphans the previous block until the arena is
///   reset. The list must not outlive its arena, and the arena must not move while
///   the list is alive, because the list stores a handle into the arena's bump
///   state. See `Arena.withAllocator`.
/// - `Allocator` is a plain 16-byte value (procedure plus context). The list
///   copies it at initialization and keeps it until deinit.
public struct List<Element: BitwiseCopyable>: ~Copyable {
    // MARK: - Stored state

    // Invariants:
    // - 0 <= _count <= buffer.count
    // - buffer.count is the allocated capacity, and buffer.baseAddress is nil
    //   exactly when that capacity is 0.
    // - buffer[0..<_count] holds the live elements. Slots past _count are outside
    //   the value: uninitialized, or stale copies left by removals.
    // - buffer was allocated by `allocator` and is only ever freed through it.

    @usableFromInline
    internal var buffer: UnsafeMutableBufferPointer<Element>

    @usableFromInline
    internal var _count: Int

    /// The handle that owns `buffer`'s memory. It may point into an `Arena`, so
    /// the backing arena must outlive this list and must not move.
    @usableFromInline
    internal var allocator: Allocator

    // MARK: - Initialization

    /// Creates an empty list with room for `capacity` elements, using `allocator`.
    ///
    /// `capacity` defaults to 0, so no memory is allocated until the first append,
    /// which allocates 16 elements. A negative capacity is treated as 0.
    ///
    /// The list keeps `allocator` and uses it for every later allocation, resize,
    /// and free of its buffer.
    @inlinable
    public init(capacity: Int = 0, allocator: Allocator = .default) {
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

    /// Creates a list that allocates from `arena`, reserving `capacity` elements.
    ///
    /// The list stores a handle into the arena's bump state, so `arena` must
    /// outlive the list and must not move while the list is alive. The default
    /// capacity is 16 here rather than 0, since arena-backed lists are usually
    /// sized up front.
    @inlinable
    public init(in arena: inout Arena, capacity: Int = 16) {
        let alloc = arena.withAllocator { $0 }
        self.init(capacity: capacity, allocator: alloc)
    }

    /// Creates a list that allocates from the arena at `arenaPtr`.
    ///
    /// The handle addresses the pointee directly, with no temporary and no
    /// writeback window. The pointee must outlive the list and must not move;
    /// the pointer's address is caller-stable.
    @inlinable
    public init(in arenaPtr: UnsafeMutablePointer<Arena>, initialCapacity: Int = 16) {
        self.init(capacity: initialCapacity, allocator: arenaPtr.allocator)
    }

    /// Creates a list holding `count` copies of `repeatedValue`.
    ///
    /// The buffer reserves at least 16 elements, even when `count` is 0.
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

    /// Creates a list from the elements of `sequence`.
    ///
    /// Reserves at least `sequence.underestimatedCount` elements, and at least 16,
    /// before appending the sequence.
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

    /// Creates a list by copying the elements of `span`.
    ///
    /// The buffer reserves at least 16 elements, even when `span` is empty.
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

    // MARK: - Count and capacity

    /// Number of live elements currently stored in the list.
    @inlinable
    public var count: Int {
        _count
    }

    /// Allocated capacity before the next growth is required. 0 until the first
    /// allocation.
    @inlinable
    public var capacity: Int {
        buffer.count
    }

    /// Whether the list contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Reserves room for at least `minimumCapacity` elements.
    ///
    /// Does nothing if the current capacity already suffices. Otherwise grows
    /// geometrically: double the current capacity, or `minimumCapacity` if that
    /// is larger. Unlike `grow`, this traps if the allocator cannot comply.
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        guard minimumCapacity > buffer.count else { return }
        grow(minimumCapacity: minimumCapacity)
    }

    /// Shrinks the buffer to exactly `count` elements, freeing unused capacity.
    ///
    /// With `count == 0` the buffer is released entirely. If the allocator cannot
    /// provide the smaller block, the list is left unchanged. On an arena the
    /// smaller block is bumped fresh and the old one is orphaned.
    @inlinable
    public mutating func shrinkToFit() {
        guard buffer.count > _count else { return }
        if _count == 0 {
            deallocateBuffer()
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

    /// Grows the buffer to hold at least `minimumCapacity` elements, trapping if
    /// the allocator cannot comply.
    @usableFromInline
    @inline(never)
    internal mutating func grow(minimumCapacity: Int = 0) {
        if _slowPath(!growSafely(minimumCapacity: minimumCapacity)) {
            panic("List allocation failed")
        }
    }

    /// Grows geometrically: 16 on the first allocation, then doubling, honoring
    /// `minimumCapacity` when it is larger.
    ///
    /// Returns `false` without modifying any state if the allocator cannot comply.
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
        // A nil resize leaves all state untouched (see `Allocator.resize`),
        // so falling through to allocate-and-copy is safe.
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
            // First allocation: nothing to copy and nothing to free.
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

    // MARK: - Element access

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

    /// Valid index range of live elements (`0..<count`).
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

    /// Accesses the element at `index`.
    ///
    /// Reads yield the stored element; writes modify it in place. Traps unless
    /// `0 <= index < count`.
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

    // MARK: - Span views

    /// Lends a non-escapable read-only `Span` over the live elements, tied to
    /// self's lifetime. Returns an empty span when the list is empty.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<Element> {
        if _count == 0 {
            return Span()
        }
        return Span(_unsafeElements: buffer).extracting(0..<_count)
    }

    /// Runs `body` with a borrowed read-only `Span` over the live elements.
    /// The span passed for an empty list is empty.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) rethrows -> R {
        if _count == 0 {
            return try body(Span())
        }
        let bufferSpan = Span(_unsafeElements: buffer)
        let activeSpan = bufferSpan.extracting(0..<_count)
        return try body(activeSpan)
    }

    /// Runs `body` with an exclusive mutable `MutableSpan` over the live elements.
    /// The span passed for an empty list is empty.
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableSpan<Element>) throws(E) -> R
    ) rethrows -> R {
        if _count == 0 {
            var empty = MutableSpan(_unsafeElements: buffer)
            return try body(&empty)
        }
        var bufferSpan = MutableSpan(_unsafeElements: buffer)
        var activeSpan = bufferSpan._mutatingExtracting(0..<_count)
        return try body(&activeSpan)
    }

    // MARK: - Appending

    /// Appends `element`, growing storage if the list is full.
    ///
    /// Growth is amortized: at most log2(n) growths for n appends. The growth
    /// branch is marked cold to keep the append fast path compact.
    @inlinable
    public mutating func append(_ element: Element) {
        if _slowPath(_count == buffer.count) {
            grow()
        }
        buffer[_count] = element
        _count += 1
    }

    /// Appends `element` if the list can grow, returning `false` without
    /// modifying state when the allocator cannot fulfill the request.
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

    /// Appends the elements of `sequence`.
    ///
    /// Reserves `_count + sequence.underestimatedCount` up front when that
    /// exceeds the current capacity, then appends one element at a time.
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

    /// Appends the elements of a borrowed `Span`.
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

    /// Appends the elements of another borrowed `List`.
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

    // MARK: - Inserting and removing

    /// Inserts `element` at `index`, shifting trailing elements right.
    /// Traps unless `0 <= index <= count`.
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

    /// Removes and returns the element at `index`, shifting trailing elements
    /// left. Traps unless `0 <= index < count`.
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

    /// Removes and returns the element at `index` by moving the last element
    /// into its place. $O(1)$, but does not preserve order. Matches Rust's
    /// `Vec::swap_remove`. Traps unless `0 <= index < count`.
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

    /// Removes and returns the first element. Traps if the list is empty.
    @inlinable
    @discardableResult
    public mutating func removeFirst() -> Element {
        precondition(_count > 0, "Cannot removeFirst from empty List")
        return remove(at: 0)
    }

    /// Removes and returns the last element. Traps if the list is empty.
    @inlinable
    @discardableResult
    public mutating func removeLast() -> Element {
        precondition(_count > 0, "Cannot removeLast from empty List")
        _count -= 1
        return buffer[_count]
    }

    /// Removes all elements.
    ///
    /// When `keepingCapacity` is false (the default), the buffer is freed through
    /// the allocator and capacity becomes 0. When true, the allocation is kept and
    /// only the count resets; stale element bits past the count are harmless
    /// because `Element` is `BitwiseCopyable`.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _count = 0
        if !keepingCapacity {
            deallocateBuffer()
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
        }
    }

    /// Exchanges the elements at indices `i` and `j`. Both must be in bounds.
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

    // MARK: - Iteration and search

    /// Calls `body` on each live element in order.
    @inlinable
    public func forEach<E: Error>(_ body: (Element) throws(E) -> Void) rethrows {
        for i in 0..<_count {
            try body(buffer[i])
        }
    }

    /// Returns whether any live element satisfies `predicate`.
    ///
    /// This is the predicate form. The `Equatable` form `contains(_:)` lives in
    /// the `Element: Equatable` extension below.
    @inlinable
    public func contains<E: Error>(where predicate: (Element) throws(E) -> Bool) rethrows -> Bool {
        for i in 0..<_count {
            if try predicate(buffer[i]) {
                return true
            }
        }
        return false
    }

    /// Returns the first index whose element satisfies `predicate`, or `nil`.
    ///
    /// This is the predicate form. `firstIndex(of:)` in the `Element: Equatable`
    /// extension is its equality-based twin.
    @inlinable
    public func firstIndex<E: Error>(where predicate: (Element) throws(E) -> Bool) rethrows -> Int? {
        for i in 0..<_count {
            if try predicate(buffer[i]) {
                return i
            }
        }
        return nil
    }

    // MARK: - Buffer release and deinitialization

    /// Frees the backing buffer through `allocator`, if there is one.
    ///
    /// `buffer` is not reset here. Callers that keep the value alive must
    /// overwrite `buffer` immediately, as `removeAll(keepingCapacity: false)`
    /// and the empty case of `shrinkToFit` do. Shared by those two and `deinit`.
    @inlinable
    internal func deallocateBuffer() {
        guard let base = buffer.baseAddress else { return }
        allocator.deallocate(
            pointer: UnsafeMutableRawPointer(base),
            bytes: buffer.count * MemoryLayout<Element>.stride,
            alignment: MemoryLayout<Element>.alignment
        )
    }

    /// Releases the backing buffer. For arena-backed lists this does nothing:
    /// the arena owns the memory and frees all of it at once.
    deinit {
        deallocateBuffer()
    }
}

// MARK: - Equatable

extension List: Equatable where Element: Equatable {
    /// Two lists are equal when they have the same count and equal elements in
    /// the same order. Capacity and allocator do not participate.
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
    /// Returns whether the list contains `element`.
    ///
    /// This is the equality form. `contains(where:)` is the predicate form and
    /// needs no `Equatable` conformance.
    @inlinable
    public func contains(_ element: Element) -> Bool {
        for i in 0..<_count {
            if buffer[i] == element {
                return true
            }
        }
        return false
    }

    /// Returns the first index of `element`, or `nil` if not found.
    ///
    /// This is the equality form. `firstIndex(where:)` is the predicate form.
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

// MARK: - Swift Array interop

#if !Embedded
    extension List {
        /// Creates a list by copying the elements of a Swift `Array`.
        ///
        /// The buffer reserves at least 16 elements, even for an empty array.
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

        /// Creates a list by copying the elements of a Swift `ContiguousArray`.
        ///
        /// The buffer reserves at least 16 elements, even for an empty array.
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

        /// Converts the list into a standard Swift `Array`, copying the elements.
        @inlinable
        @diagnose(
            ReturnTypeImplicitCopy, as: ignored,
            reason: "Snapshot accessor by contract; iteration twins cover hot paths")
        public func toArray() -> [Element] {
            var result = [Element]()
            result.reserveCapacity(_count)
            if let base = buffer.baseAddress, _count > 0 {
                let buf = UnsafeBufferPointer(start: base, count: _count)
                result.append(contentsOf: buf)
            }
            return result
        }

        /// Converts the list into a standard Swift `ContiguousArray`, copying
        /// the elements.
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
