// Sources/Core/DataStructures/InlineHashSet.swift
public import CoreCxx

/// A fixed-capacity, cache-friendly unique set backed by a freestanding 16-byte SIMD SwissTable engine.
/// Storage is allocated 100% inline on the stack or enclosing struct via SE-0452 `InlineArray`; zero heap allocation.
public struct InlineHashSet<let Capacity: Int, Element: Hashable>: ~Copyable {
    @usableFromInline
    internal var _ctrl: InlineArray<Capacity, UInt8>

    @usableFromInline
    internal var _elements: InlineArray<Capacity, Element?>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _tombstones: Int

    /// Initializes an empty FixedHashSet with compile-time capacity.
    /// `Capacity` must be a power of two greater than or equal to 16.
    @inlinable
    public init() {
        precondition(
            Capacity >= 16 && (Capacity & (Capacity - 1)) == 0,
            "FixedHashSet Capacity must be a power of two >= 16"
        )
        self._ctrl = InlineArray(repeating: 0x80)
        self._elements = InlineArray(repeating: nil)
        self._count = 0
        self._tombstones = 0
    }

    /// Creates a new fixed set with the given elements (matches standard Set).
    @inlinable
    public init<S: Sequence>(_ elements: S) where S.Element == Element {
        self.init()
        var loaded = 0
        for el in elements {
            loaded += 1
            precondition(
                loaded <= (Capacity * 14) / 16,
                "Initial elements exceed FixedHashSet maximum 87.5% load factor"
            )
            _ = self.insert(el)
        }
    }

    /// Number of elements currently stored in the set (matches standard Set).
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of slots in the set (matches standard Set).
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the set contains zero elements (matches standard Set).
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the set has reached the 87.5% maximum load factor threshold.
    @inlinable
    public var isFull: Bool {
        core_table_rehash_needed(usize(_count), usize(_tombstones), usize(Capacity))
    }

    /// Validates that the requested capacity does not exceed the compile-time bound (matches standard Set).
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        precondition(
            minimumCapacity <= (Capacity * 14) / 16,
            "FixedHashSet cannot reserve beyond maximum capacity \(Capacity)"
        )
    }

    /// Fast read-only lookup: ignores tombstones and returns as soon as the element or an empty slot is reached.
    @inlinable
    internal func findReadSlot(forElement element: Element) -> Int {
        let hash = UInt64(bitPattern: Int64(element.hashValue))
        var seq = core_probe_init(usize(Capacity), u64(hash))
        let hasTombstones = _tombstones > 0

        return withUnsafePointer(to: _ctrl) { ctrlPtr in
            let rawCtrl = UnsafeRawPointer(ctrlPtr).assumingMemoryBound(to: UInt8.self)
            while true {
                let groupStart = Int(seq.group_idx) &* 16
                let res = core_probe_group_fast(&seq, rawCtrl, hasTombstones)

                var matchMask = res.match_mask
                while matchMask != 0 {
                    let bit = Int(matchMask.trailingZeroBitCount)
                    let slot = groupStart &+ bit
                    if let el = _elements[slot], el == element {
                        return slot
                    }
                    matchMask &= (matchMask &- 1)
                }

                if res.empty_mask != 0 || seq.step >= seq.num_groups {
                    return -1
                }
            }
        }
    }

    /// Finds the slot index for a given element, and optionally the slot for insertion.
    @inlinable
    internal func findInsertSlot(forElement element: Element, hash: UInt64) -> (slot: Int, insertSlot: Int) {
        var seq = core_probe_init(usize(Capacity), u64(hash))
        let hasTombstones = _tombstones > 0
        var firstTombstone: Int = -1

        return withUnsafePointer(to: _ctrl) { ctrlPtr in
            let rawCtrl = UnsafeRawPointer(ctrlPtr).assumingMemoryBound(to: UInt8.self)
            while true {
                let groupStart = Int(seq.group_idx) &* 16
                let res = core_probe_group_fast(&seq, rawCtrl, hasTombstones)

                var matchMask = res.match_mask
                while matchMask != 0 {
                    let bit = Int(matchMask.trailingZeroBitCount)
                    let slot = groupStart &+ bit
                    if let el = _elements[slot], el == element {
                        return (slot, -1)
                    }
                    matchMask &= (matchMask &- 1)
                }

                if res.empty_mask != 0 {
                    let emptySlot = groupStart &+ Int(res.empty_mask.trailingZeroBitCount)
                    let ins = (firstTombstone >= 0) ? firstTombstone : emptySlot
                    return (-1, ins)
                }

                if hasTombstones, firstTombstone < 0, res.deleted_mask != 0 {
                    firstTombstone = groupStart &+ Int(res.deleted_mask.trailingZeroBitCount)
                }

                if seq.step >= seq.num_groups {
                    break
                }
            }
            return (-1, firstTombstone)
        }
    }

    /// Finds the slot index for a given element, and optionally the slot for insertion.
    @inlinable
    internal func findSlot(forElement element: Element) -> (slot: Int, insertSlot: Int) {
        let hash = UInt64(bitPattern: Int64(element.hashValue))
        return findInsertSlot(forElement: element, hash: hash)
    }

    /// Returns `true` if the set contains the specified element (matches standard Set).
    @inlinable
    public func contains(_ element: Element) -> Bool {
        findReadSlot(forElement: element) >= 0
    }

    /// Inserts the specified element into the set if not already present (matches standard Set).
    /// Returns a tuple indicating whether the element was inserted and the resulting element.
    @inlinable
    @discardableResult
    public mutating func insert(_ element: Element) -> (inserted: Bool, memberAfterInsert: Element) {
        let hash = UInt64(bitPattern: Int64(element.hashValue))
        let (slot, insertSlot) = findInsertSlot(forElement: element, hash: hash)
        if slot >= 0, let existing = _elements[slot] {
            return (false, existing)
        }

        guard insertSlot >= 0 else {
            panic("FixedHashSet capacity exceeded")
        }

        precondition(!isFull, "FixedHashSet load factor exceeded 87.5% maximum")

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _elements[insertSlot] = element

        return (true, element)
    }

    /// Inserts the specified element into the set, updating any existing matching element (matches standard Set).
    /// Returns the existing matching element if replaced, or nil if newly inserted.
    @inlinable
    @discardableResult
    public mutating func update(with newMember: Element) -> Element? {
        let hash = UInt64(bitPattern: Int64(newMember.hashValue))
        let (slot, insertSlot) = findInsertSlot(forElement: newMember, hash: hash)
        if slot >= 0, let existing = _elements[slot] {
            _elements[slot] = newMember
            return existing
        }

        guard insertSlot >= 0 else {
            panic("FixedHashSet capacity exceeded")
        }

        precondition(!isFull, "FixedHashSet load factor exceeded 87.5% maximum")

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _elements[insertSlot] = newMember

        return nil
    }

    /// Removes the specified element from the set (matches standard Set).
    /// Returns the removed element if present, or nil otherwise.
    @inlinable
    @discardableResult
    public mutating func remove(_ element: Element) -> Element? {
        let (slot, _) = findSlot(forElement: element)
        guard slot >= 0 else { return nil }

        let old = _elements[slot]
        _ctrl[slot] = 0xFF
        _elements[slot] = nil
        _count -= 1
        _tombstones += 1
        return old
    }

    /// Removes all elements from the set (matches standard Set).
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _ = keepingCapacity
        self._ctrl = InlineArray(repeating: 0x80)
        self._elements = InlineArray(repeating: nil)
        self._count = 0
        self._tombstones = 0
    }

    /// An array containing all active elements in this set.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var elements: [Element] {
        var result: [Element] = []
        result.reserveCapacity(_count)
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, let el = _elements[i] {
                result.append(el)
            }
        }
        return result
    }

    /// Iterates over all active elements in the set (matches standard Set).
    @inlinable
    public func forEach<E: Error>(_ body: (Element) throws(E) -> Void) rethrows {
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80 {
                if let el = _elements[i] {
                    try body(el)
                }
            }
        }
    }

    // =========================================================================
    // Set Algebra Operations
    // =========================================================================

    /// Adds the elements of the given set to this set.
    @inlinable
    public mutating func formUnion(_ other: borrowing InlineHashSet<Capacity, Element>) {
        for i in 0..<Capacity {
            if other._ctrl[i] < 0x80, let el = other._elements[i] {
                _ = insert(el)
            }
        }
    }

    /// Removes the elements of the given set from this set.
    @inlinable
    public mutating func subtract(_ other: borrowing InlineHashSet<Capacity, Element>) {
        for i in 0..<Capacity {
            if other._ctrl[i] < 0x80, let el = other._elements[i] {
                _ = remove(el)
            }
        }
    }

    /// Returns a boolean value indicating whether this set is a subset of the given set.
    @inlinable
    public func isSubset(of other: borrowing InlineHashSet<Capacity, Element>) -> Bool {
        guard _count <= other._count else { return false }
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, let el = _elements[i] {
                if !other.contains(el) {
                    return false
                }
            }
        }
        return true
    }

    /// Returns a boolean value indicating whether this set is a superset of the given set.
    @inlinable
    public func isSuperset(of other: borrowing InlineHashSet<Capacity, Element>) -> Bool {
        other.isSubset(of: self)
    }

    /// Returns a boolean value indicating whether this set has no members in common with the given set.
    @inlinable
    public func isDisjoint(with other: borrowing InlineHashSet<Capacity, Element>) -> Bool {
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, let el = _elements[i] {
                if other.contains(el) {
                    return false
                }
            }
        }
        return true
    }
}
