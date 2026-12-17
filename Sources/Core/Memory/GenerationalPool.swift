// Sources/Core/DataStructures/GenerationalPool.swift

/// A lightweight 64-bit handle pointing to an element in a GenerationalPool.
/// Pairs a physical slot index with a generational counter to provide ABA protection
/// and prevent use-after-free bugs without garbage collection or reference counting.
public struct SlotKey: Copyable, Equatable, Hashable, Sendable {
    public let index: UInt32
    public let generation: UInt32

    @inlinable
    public init(index: UInt32, generation: UInt32) {
        self.index = index
        self.generation = generation
    }
}

#if !Embedded
    extension SlotKey: CustomStringConvertible {
        public var description: String {
            "SlotKey(index: \(index), gen: \(generation))"
        }
    }
#endif

/// A generational object pool inspired by Rust's `slotmap` and generational arenas.
/// Provides O(1) insertion, O(1) removal, and O(1) safe handle lookup.
/// Stale handles return `nil` automatically when their target has been deleted or reused.
///
/// ### Storage
/// Slot storage is a `List<SlotEntry>` backed by an explicit procedural `Allocator`
/// — zero ARC, zero CoW, deterministic lifecycle. `Element: BitwiseCopyable` is
/// required so geometric growth can relocate slots with a single `memcpy`
/// without drop-glue or retain/release traffic.
public struct GenerationalPool<Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal struct SlotEntry: BitwiseCopyable {
        @usableFromInline
        internal var value: Element?
        @usableFromInline
        internal var generation: UInt32
        @usableFromInline
        internal var nextFree: UInt32

        @inlinable
        internal init(generation: UInt32, value: Element?, nextFree: UInt32) {
            self.value = value
            self.generation = generation
            self.nextFree = nextFree
        }
    }

    @usableFromInline
    internal var slots: List<SlotEntry>

    @usableFromInline
    internal var freeHead: UInt32

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty generational pool with reserved capacity.
    @inlinable
    public init(initialCapacity: Int = 16, allocator: Allocator = .default) {
        self.slots = List<SlotEntry>(capacity: initialCapacity, allocator: allocator)
        self.freeHead = UInt32.max
        self._count = 0
    }

    /// Convenience initializer to allocate the pool's slot storage within an Arena.
    @inlinable
    public init(in arena: inout Arena, initialCapacity: Int = 16) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(initialCapacity: initialCapacity, allocator: alloc)
    }

    /// Number of active live elements currently in the pool.
    @inlinable
    public var count: Int {
        _count
    }

    /// Total number of physical slots currently allocated.
    @inlinable
    public var capacity: Int {
        slots.count
    }

    /// Whether the pool contains zero active elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Inserts an element into the pool, returning a generational `SlotKey`.
    @inlinable
    public mutating func insert(_ element: Element) -> SlotKey {
        _count += 1
        if freeHead != UInt32.max {
            let idx = Int(freeHead)
            freeHead = slots[idx].nextFree
            slots[idx].value = element
            return SlotKey(index: UInt32(idx), generation: slots[idx].generation)
        }
        let idx = UInt32(slots.count)
        let entry = SlotEntry(generation: 1, value: element, nextFree: UInt32.max)
        slots.append(entry)
        return SlotKey(index: idx, generation: 1)
    }

    /// Removes an element by key. Returns `nil` if the key is stale or invalid (double-free safe).
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? {
        let idx = Int(key.index)
        guard idx < slots.count else { return nil }
        guard slots[idx].generation == key.generation else { return nil }
        guard let val = slots[idx].value else { return nil }

        slots[idx].value = nil
        // Increment generation to invalidate all existing handles to this slot
        slots[idx].generation &+= 1
        // If generation overflow wraps to 0, advance to 1 (0 reserved if needed)
        if slots[idx].generation == 0 {
            slots[idx].generation = 1
        }
        slots[idx].nextFree = freeHead
        freeHead = UInt32(idx)
        _count -= 1
        return val
    }

    /// Accesses the element associated with the given key. Returns `nil` if stale.
    @inlinable
    public subscript(key: SlotKey) -> Element? {
        get {
            let idx = Int(key.index)
            guard idx < slots.count, slots[idx].generation == key.generation else {
                return nil
            }
            return slots[idx].value
        }
        set {
            let idx = Int(key.index)
            guard idx < slots.count, slots[idx].generation == key.generation else {
                return
            }
            slots[idx].value = newValue
        }
    }

    /// Checks whether the given key points to an active, non-stale element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool {
        let idx = Int(key.index)
        guard idx < slots.count else { return false }
        return slots[idx].generation == key.generation && slots[idx].value != nil
    }

    /// Removes all elements and resets the pool.
    @inlinable
    public mutating func removeAll() {
        for i in 0..<slots.count {
            if slots[i].value != nil {
                slots[i].value = nil
                slots[i].generation &+= 1
            }
        }
        slots.removeAll(keepingCapacity: true)
        freeHead = UInt32.max
        _count = 0
    }
}

/// A bounded generational object pool with a maximum capacity fixed at compile time
/// but storage allocated dynamically through an explicit procedural `Allocator`.
///
/// This is the middle tier between `GenerationalPool` (unbounded, geometric growth)
/// and `InlineGenerationalPool` (fully stack/BSS-resident):
/// - **One upfront allocation**: the full `MaxCapacity` slot buffer is reserved at
///   init, so steady-state insert/remove never allocates — ideal for Arenas, where
///   `List` growth would orphan bump memory on every doubling.
/// - **Deterministic footprint**: worst-case memory is known before first insert.
/// - **Fallible inserts**: `tryInsert` returns `nil` at capacity with zero state
///   change instead of growing or trapping the allocator.
///
/// `Element: BitwiseCopyable` is required so slots can relocate with a single
/// `memcpy` without drop-glue or retain/release traffic.
public struct BoundedGenerationalPool<let MaxCapacity: Int, Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal struct SlotEntry: BitwiseCopyable {
        @usableFromInline
        internal var value: Element?
        @usableFromInline
        internal var generation: UInt32
        @usableFromInline
        internal var nextFree: UInt32

        @inlinable
        internal init(generation: UInt32, value: Element?, nextFree: UInt32) {
            self.value = value
            self.generation = generation
            self.nextFree = nextFree
        }
    }

    @usableFromInline
    internal var slots: List<SlotEntry>

    @usableFromInline
    internal var freeHead: UInt32

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty bounded pool, reserving the full `MaxCapacity` slot
    /// buffer upfront in a single allocation. Performs zero allocations afterwards.
    @inlinable
    public init(allocator: Allocator = .default) {
        self.slots = List<SlotEntry>(capacity: MaxCapacity, allocator: allocator)
        self.freeHead = UInt32.max
        self._count = 0
    }

    /// Convenience initializer reserving the slot buffer within an Arena.
    @inlinable
    public init(in arena: inout Arena) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(allocator: alloc)
    }

    /// Number of active live elements currently in the pool.
    @inlinable
    public var count: Int {
        _count
    }

    /// Compile-time maximum number of elements this pool can store.
    @inlinable
    public var capacity: Int {
        MaxCapacity
    }

    /// Whether the pool contains zero active elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the pool has reached its maximum compile-time capacity.
    @inlinable
    public var isFull: Bool {
        _count == MaxCapacity
    }

    /// Attempts to insert an element into the pool, returning a generational `SlotKey`.
    /// Returns `nil` without modifying state if the pool is full.
    @inlinable
    public mutating func tryInsert(_ element: Element) -> SlotKey? {
        if freeHead != UInt32.max {
            let idx = Int(freeHead)
            freeHead = slots[idx].nextFree
            slots[idx].value = element
            _count += 1
            return SlotKey(index: UInt32(idx), generation: slots[idx].generation)
        }
        guard slots.count < MaxCapacity else { return nil }
        let idx = UInt32(slots.count)
        slots.append(SlotEntry(generation: 1, value: element, nextFree: UInt32.max))
        _count += 1
        return SlotKey(index: idx, generation: 1)
    }

    /// Inserts an element into the pool, returning a generational `SlotKey`.
    /// Traps with a precondition failure if capacity is exceeded.
    @inlinable
    public mutating func insert(_ element: Element) -> SlotKey {
        guard let key = tryInsert(element) else {
            panic("BoundedGenerationalPool capacity exceeded")
        }
        return key
    }

    /// Removes an element by key. Returns `nil` if the key is stale or invalid (double-free safe).
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? {
        let idx = Int(key.index)
        guard idx < slots.count else { return nil }
        guard slots[idx].generation == key.generation else { return nil }
        guard let val = slots[idx].value else { return nil }

        slots[idx].value = nil
        // Increment generation to invalidate all existing handles to this slot
        slots[idx].generation &+= 1
        // If generation overflow wraps to 0, advance to 1 (0 reserved if needed)
        if slots[idx].generation == 0 {
            slots[idx].generation = 1
        }
        slots[idx].nextFree = freeHead
        freeHead = UInt32(idx)
        _count -= 1
        return val
    }

    /// Accesses the element associated with the given key. Returns `nil` if stale.
    @inlinable
    public subscript(key: SlotKey) -> Element? {
        get {
            let idx = Int(key.index)
            guard idx < slots.count, slots[idx].generation == key.generation else {
                return nil
            }
            return slots[idx].value
        }
        set {
            let idx = Int(key.index)
            guard idx < slots.count, slots[idx].generation == key.generation else {
                return
            }
            slots[idx].value = newValue
        }
    }

    /// Checks whether the given key points to an active, non-stale element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool {
        let idx = Int(key.index)
        guard idx < slots.count else { return false }
        return slots[idx].generation == key.generation && slots[idx].value != nil
    }

    /// Removes all elements and re-chains the free list deterministically from
    /// index 0, preserving generation history. Performs zero allocations.
    @inlinable
    public mutating func removeAll() {
        for i in 0..<slots.count {
            if slots[i].value != nil {
                slots[i].value = nil
                slots[i].generation &+= 1
                if slots[i].generation == 0 {
                    slots[i].generation = 1
                }
            }
            slots[i].nextFree = (i + 1 < slots.count) ? UInt32(i + 1) : UInt32.max
        }
        freeHead = slots.isEmpty ? UInt32.max : 0
        _count = 0
    }
}

/// An inline generational object pool with a maximum capacity fixed at compile time.
/// Storage is allocated 100% inline via SE-0452 `InlineArray`; zero heap allocations.
/// Strictly safe for bare-metal Embedded Swift and microcontrollers.
public struct InlineGenerationalPool<let Capacity: Int, Element>: ~Copyable {
    @usableFromInline
    internal struct SlotEntry {
        @usableFromInline
        internal var value: Element?
        @usableFromInline
        internal var generation: UInt32
        @usableFromInline
        internal var nextFree: UInt32

        @inlinable
        internal init(generation: UInt32, value: Element?, nextFree: UInt32) {
            self.value = value
            self.generation = generation
            self.nextFree = nextFree
        }
    }

    @usableFromInline
    internal var slots: InlineArray<Capacity, SlotEntry>

    @usableFromInline
    internal var freeHead: UInt32

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty inline generational pool with pre-chained free list.
    @inlinable
    public init() {
        var s = InlineArray<Capacity, SlotEntry>(repeating: SlotEntry(generation: 1, value: nil, nextFree: UInt32.max))
        for i in 0..<Capacity {
            s[i].nextFree = (i + 1 < Capacity) ? UInt32(i + 1) : UInt32.max
        }
        self.slots = s
        self.freeHead = (Capacity > 0) ? 0 : UInt32.max
        self._count = 0
    }

    /// Number of active live elements currently in the pool.
    @inlinable
    public var count: Int {
        _count
    }

    /// Compile-time maximum number of elements this pool can store.
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the pool contains zero active elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the pool has reached its maximum compile-time capacity.
    @inlinable
    public var isFull: Bool {
        _count == Capacity
    }

    /// Attempts to insert an element into the pool, returning a generational `SlotKey`.
    /// Returns `nil` without modifying state if the pool is full.
    @inlinable
    public mutating func tryInsert(_ element: Element) -> SlotKey? {
        guard freeHead != UInt32.max else { return nil }
        let idx = Int(freeHead)
        freeHead = slots[idx].nextFree
        slots[idx].value = element
        _count += 1
        return SlotKey(index: UInt32(idx), generation: slots[idx].generation)
    }

    /// Inserts an element into the pool, returning a generational `SlotKey`.
    /// Traps with a precondition failure if capacity is exceeded.
    @inlinable
    public mutating func insert(_ element: Element) -> SlotKey {
        guard let key = tryInsert(element) else {
            panic("FixedGenerationalPool capacity exceeded")
        }
        return key
    }

    /// Removes an element by key. Returns `nil` if the key is stale or invalid (double-free safe).
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? {
        let idx = Int(key.index)
        guard idx < Capacity else { return nil }
        guard slots[idx].generation == key.generation else { return nil }
        guard let val = slots[idx].value else { return nil }

        slots[idx].value = nil
        slots[idx].generation &+= 1
        if slots[idx].generation == 0 {
            slots[idx].generation = 1
        }
        slots[idx].nextFree = freeHead
        freeHead = UInt32(idx)
        _count -= 1
        return val
    }

    /// Accesses the element associated with the given key. Returns `nil` if stale.
    @inlinable
    public subscript(key: SlotKey) -> Element? {
        get {
            let idx = Int(key.index)
            guard idx < Capacity, slots[idx].generation == key.generation else {
                return nil
            }
            return slots[idx].value
        }
        set {
            let idx = Int(key.index)
            guard idx < Capacity, slots[idx].generation == key.generation else {
                return
            }
            slots[idx].value = newValue
        }
    }

    /// Checks whether the given key points to an active, non-stale element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool {
        let idx = Int(key.index)
        guard idx < Capacity else { return false }
        return slots[idx].generation == key.generation && slots[idx].value != nil
    }

    /// Removes all elements and resets the pool.
    @inlinable
    public mutating func removeAll() {
        for i in 0..<Capacity {
            if slots[i].value != nil {
                slots[i].value = nil
                slots[i].generation &+= 1
                if slots[i].generation == 0 {
                    slots[i].generation = 1
                }
            }
            slots[i].nextFree = (i + 1 < Capacity) ? UInt32(i + 1) : UInt32.max
        }
        freeHead = (Capacity > 0) ? 0 : UInt32.max
        _count = 0
    }
}
