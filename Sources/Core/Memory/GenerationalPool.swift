// Sources/Core/Memory/GenerationalPool.swift
//
// Generational pools, in reading order:
//
//   1. SlotKey                  shared handle + the ABA invariant
//   2. GenerationalPool         heap tier, geometric growth via an Allocator
//   3. InlineGenerationalPool   fixed tier, 100% inline storage, zero heap
//   4. BoundedGenerationalPool  source-compatible forwarding wrapper over 3
//
// The shared slot layout and free-list mechanics are described once below;
// each tier's documentation then covers only what differs.

// MARK: - Shared vocabulary
//
// Slot layout
// -----------
// A pool is a flat array of slots. Each slot stores:
//
//   value       the live element, or nil when the slot is free
//   generation  occupancy epoch of the slot; 0 is never issued
//   nextFree    next free slot, valid only while this slot is free
//
// Free slots form a singly linked list headed by `freeHead`, with
// `UInt32.max` as the empty sentinel: insertion pops the head, removal pushes
// the removed slot back on it. Live slots are never on the list.
//
// Generational (ABA) invariant
// ----------------------------
// A key pairs a slot index with the generation it observed. Removing an
// element advances that slot's generation before recycling it, and
// `SlotKey.advancedGeneration` guarantees the new value differs from the old
// one and is never 0. A slot is therefore never reused with the generation of
// its previous occupant: every lookup compares index and generation, so a
// stale key keeps failing after the slot has been refilled. After 2^32 - 1
// recycles of one slot the 32-bit generation repeats and an ancient key could
// alias again - the inherent horizon of a finite counter.

/// A handle to one element of a generational pool.
///
/// `index` selects the physical slot and `generation` the occupancy epoch of
/// that slot. Keys are plain 64-bit values: cheap to copy, hash and pass
/// around, and they never keep an element alive.
///
/// A key is honored only while its slot still holds the generation the key was
/// issued for (see "Generational (ABA) invariant" at the top of this file).
/// Removal invalidates every key for the slot, and reuse issues a fresh
/// generation.
public struct SlotKey: Copyable, Equatable, Hashable, Sendable {
    /// Physical slot index.
    public let index: UInt32
    /// Occupancy epoch of that slot when this key was issued.
    public let generation: UInt32

    /// Creates a key from a slot index and generation.
    @inlinable
    public init(index: UInt32, generation: UInt32) {
        self.index = index
        self.generation = generation
    }

    /// The generation a slot advances to when its occupant is removed.
    ///
    /// A wrapping 32-bit successor that skips 0: generations run
    /// 1, 2, ..., UInt32.max, 1, ... with 0 reserved for "never issued". It has
    /// no fixed point, which is what makes a recycled slot reject old keys.
    @inlinable
    @inline(__always)
    internal static func advancedGeneration(_ generation: UInt32) -> UInt32 {
        let bumped = generation &+ 1
        return bumped == 0 ? 1 : bumped
    }
}

#if !Embedded
    extension SlotKey: CustomStringConvertible {
        public var description: String {
            "SlotKey(index: \(index), gen: \(generation))"
        }
    }
#endif

// MARK: - Heap-backed pool

/// A growable generational pool backed by an explicit procedural `Allocator`.
///
/// Slots live in a `List`, so the pool grows geometrically and its capacity is
/// limited only by the allocator. Slots are addressed by index, never by
/// pointer, so keys stay valid across growth.
///
/// `Element: BitwiseCopyable` keeps slots trivially relocatable: growth is a
/// single `memcpy` with no drop glue or retain/release traffic. Back the pool
/// with an `Arena` or `PoolAllocator` (see `init(in:)`) when steady-state
/// allocation must be zero.
///
/// Handle semantics are described by `SlotKey`. For a fixed-capacity,
/// zero-heap pool see `InlineGenerationalPool`.
public struct GenerationalPool<Element: BitwiseCopyable>: ~Copyable {
    /// One slot of this pool; the shared layout is described at the top of
    /// this file.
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

    /// Head of the free list; `UInt32.max` when every slot is live.
    @usableFromInline
    internal var freeHead: UInt32

    /// Number of live elements.
    @usableFromInline
    internal var _count: Int

    /// Creates an empty pool, reserving `initialCapacity` slots up front.
    ///
    /// With a capacity of 0 the first allocation happens on the first insert.
    @inlinable
    public init(initialCapacity: Int = 16, allocator: Allocator = .default) {
        self.slots = List<SlotEntry>(capacity: initialCapacity, allocator: allocator)
        self.freeHead = UInt32.max
        self._count = 0
    }

    /// Creates an empty pool whose slot storage grows from `arena`.
    @inlinable
    public init(in arena: inout Arena, initialCapacity: Int = 16) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(initialCapacity: initialCapacity, allocator: alloc)
    }

    /// The number of live elements.
    @inlinable
    public var count: Int {
        _count
    }

    /// The number of physical slots currently allocated.
    ///
    /// This is `slots.count`, so it reports 0 after `removeAll()` even though
    /// the backing buffer is retained.
    @inlinable
    public var capacity: Int {
        slots.count
    }

    /// Whether the pool holds no live elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Inserts an element and returns its key.
    ///
    /// Reuses the most recently freed slot when one is available, otherwise
    /// appends a slot (growing geometrically).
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

    /// Removes the element for `key` and returns it.
    ///
    /// Returns `nil` when the key is stale, out of range, or was already
    /// removed (double-free safe). The slot is recycled and its generation
    /// advanced, invalidating every key issued for it.
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? {
        let idx = Int(key.index)
        guard idx < slots.count else { return nil }
        guard slots[idx].generation == key.generation else { return nil }
        guard let val = slots[idx].value else { return nil }

        slots[idx].value = nil
        slots[idx].generation = SlotKey.advancedGeneration(slots[idx].generation)
        slots[idx].nextFree = freeHead
        freeHead = UInt32(idx)
        _count -= 1
        return val
    }

    /// Accesses the element for `key`, or `nil` when the key is stale.
    ///
    /// Assigning through a stale key is a no-op. Assigning `nil` clears the
    /// slot's value without recycling the slot or invalidating its key; use
    /// `remove(_:)` to free a slot.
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

    /// Whether `key` refers to a live element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool {
        let idx = Int(key.index)
        guard idx < slots.count else { return false }
        return slots[idx].generation == key.generation && slots[idx].value != nil
    }

    /// Removes every element and drops all slots, keeping the backing buffer.
    ///
    /// Because the slots themselves are discarded, generations restart at 1:
    /// keys issued before this call may alias elements inserted afterwards.
    /// `InlineGenerationalPool.removeAll()` does not have this caveat.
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

// MARK: - Inline pool

/// A generational pool with a compile-time capacity and 100% inline storage.
///
/// Slots live in an SE-0452 `InlineArray`, so the pool performs zero heap
/// allocations and works on bare-metal Embedded Swift and microcontrollers.
/// `tryInsert(_:)` reports a full pool with `nil`; `insert(_:)` traps instead.
///
/// Handle semantics are described by `SlotKey`. For the heap-growing tier see
/// `GenerationalPool`; `BoundedGenerationalPool` forwards to this type.
public struct InlineGenerationalPool<let Capacity: Int, Element>: ~Copyable {
    /// One slot of this pool; the shared layout is described at the top of
    /// this file.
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

    /// Head of the free list; `UInt32.max` when every slot is live.
    @usableFromInline
    internal var freeHead: UInt32

    /// Number of live elements.
    @usableFromInline
    internal var _count: Int

    /// Creates an empty pool with every slot pre-chained onto the free list.
    @inlinable
    public init() {
        self.slots = InlineArray<Capacity, SlotEntry>(
            repeating: SlotEntry(generation: 1, value: nil, nextFree: UInt32.max))
        self.freeHead = (Capacity > 0) ? 0 : UInt32.max
        self._count = 0
        for i in 0..<Capacity {
            self.slots[i].nextFree = (i + 1 < Capacity) ? UInt32(i + 1) : UInt32.max
        }
    }

    /// The number of live elements.
    @inlinable
    public var count: Int {
        _count
    }

    /// The compile-time maximum number of elements (`Capacity`).
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the pool holds no live elements.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether every slot is live.
    @inlinable
    public var isFull: Bool {
        _count == Capacity
    }

    /// Inserts an element if a free slot exists, returning its key.
    ///
    /// Returns `nil` and leaves the pool unchanged when it is full.
    @inlinable
    public mutating func tryInsert(_ element: Element) -> SlotKey? {
        guard freeHead != UInt32.max else { return nil }
        let idx = Int(freeHead)
        freeHead = slots[idx].nextFree
        slots[idx].value = element
        _count += 1
        return SlotKey(index: UInt32(idx), generation: slots[idx].generation)
    }

    /// Inserts an element, trapping if the pool is full.
    @inlinable
    public mutating func insert(_ element: Element) -> SlotKey {
        guard let key = tryInsert(element) else {
            panic("FixedGenerationalPool capacity exceeded")
        }
        return key
    }

    /// Removes the element for `key` and returns it.
    ///
    /// Same stale-key and double-free contract as
    /// `GenerationalPool.remove(_:)`.
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? {
        let idx = Int(key.index)
        guard idx < Capacity else { return nil }
        guard slots[idx].generation == key.generation else { return nil }
        guard let val = slots[idx].value else { return nil }

        slots[idx].value = nil
        slots[idx].generation = SlotKey.advancedGeneration(slots[idx].generation)
        slots[idx].nextFree = freeHead
        freeHead = UInt32(idx)
        _count -= 1
        return val
    }

    /// Accesses the element for `key`, or `nil` when the key is stale.
    ///
    /// Same stale-key rules as `GenerationalPool`'s subscript: stale writes are
    /// no-ops and assigning `nil` does not recycle the slot.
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

    /// Whether `key` refers to a live element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool {
        let idx = Int(key.index)
        guard idx < Capacity else { return false }
        return slots[idx].generation == key.generation && slots[idx].value != nil
    }

    /// Removes every element while preserving generation history.
    ///
    /// Each live slot advances its generation and the free list is re-chained
    /// from slot 0, so keys issued before the call stay stale. O(`Capacity`).
    @inlinable
    public mutating func removeAll() {
        for i in 0..<Capacity {
            if slots[i].value != nil {
                slots[i].value = nil
                slots[i].generation = SlotKey.advancedGeneration(slots[i].generation)
            }
            slots[i].nextFree = (i + 1 < Capacity) ? UInt32(i + 1) : UInt32.max
        }
        freeHead = (Capacity > 0) ? 0 : UInt32.max
        _count = 0
    }
}

// MARK: - Bounded wrapper

/// A fixed-capacity generational pool with the capacity encoded in the type.
///
/// A thin forwarding wrapper over `InlineGenerationalPool`: storage is fully
/// inline, so the pool never touches the heap. The `allocator` and `arena`
/// initializer parameters are accepted for source compatibility and ignored.
///
/// ### Stack budget
/// Footprint grows with `MaxCapacity` times the slot stride (roughly 16 bytes
/// per slot on a 32-bit target plus the key): about 136 B at 8, 1 KB at 64 and
/// 4 KB at 256. A 4-8 KB MCU task stack cannot afford the large end - keep
/// `MaxCapacity` small on embedded targets and use the heap `GenerationalPool`
/// when the bound is large.
///
/// `Element: BitwiseCopyable` is kept on this spelling for source
/// compatibility; `InlineGenerationalPool` itself does not require it.
public struct BoundedGenerationalPool<let MaxCapacity: Int, Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var storage: InlineGenerationalPool<MaxCapacity, Element>

    /// Creates an empty pool. `allocator` is ignored: storage is inline.
    @inlinable
    public init(allocator: Allocator = .default) {
        _ = allocator
        self.storage = InlineGenerationalPool()
    }

    /// Creates an empty pool. `arena` is ignored: storage is inline.
    @inlinable
    public init(in arena: inout Arena) {
        self.storage = InlineGenerationalPool()
    }

    /// The number of live elements.
    @inlinable
    public var count: Int { storage.count }

    /// The compile-time maximum number of elements (`MaxCapacity`).
    @inlinable
    public var capacity: Int { storage.capacity }

    /// Whether the pool holds no live elements.
    @inlinable
    public var isEmpty: Bool { storage.isEmpty }

    /// Whether every slot is live.
    @inlinable
    public var isFull: Bool { storage.isFull }

    /// Inserts if there is room, returning `nil` when full.
    @inlinable
    public mutating func tryInsert(_ element: Element) -> SlotKey? { storage.tryInsert(element) }

    /// Inserts, trapping when full.
    @inlinable
    public mutating func insert(_ element: Element) -> SlotKey { storage.insert(element) }

    /// Removes by key (double-free safe).
    @inlinable
    public mutating func remove(_ key: SlotKey) -> Element? { storage.remove(key) }

    /// Accesses the element for `key`, or `nil` when the key is stale.
    @inlinable
    public subscript(key: SlotKey) -> Element? {
        get { storage[key] }
        set { storage[key] = newValue }
    }

    /// Whether `key` refers to a live element.
    @inlinable
    public func contains(_ key: SlotKey) -> Bool { storage.contains(key) }

    /// Removes every element while preserving generation history.
    @inlinable
    public mutating func removeAll() { storage.removeAll() }
}
