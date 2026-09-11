// Sources/Core/DataStructures/HashSet.swift
public import CoreCxx

/// A high-performance, cache-coherent unique set backed by a freestanding 16-byte SIMD SwissTable engine.
/// Supports both standard procedural allocation and custom `Arena` allocation.
public struct HashSet<Element: Hashable>: ~Copyable {
    @usableFromInline
    internal var _ctrl: UnsafeMutablePointer<UInt8>

    @usableFromInline
    internal var _elements: UnsafeMutablePointer<Element>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _tombstones: Int

    @usableFromInline
    internal var _capacity: Int

    @usableFromInline
    internal var allocator: Allocator

    /// Computes the layout and total bytes for a single contiguous set allocation.
    @inlinable
    internal static func bufferLayout(capacity: Int) -> (totalBytes: Int, elemOffset: Int, alignment: Int) {
        let ctrlBytes = capacity
        let elemAlign = MemoryLayout<Element>.alignment
        let elemOffset = (ctrlBytes + elemAlign - 1) & ~(elemAlign - 1)
        let elemBytes = capacity * MemoryLayout<Element>.stride
        let totalBytes = elemOffset + elemBytes
        let maxAlign = max(16, elemAlign)
        return (totalBytes, elemOffset, maxAlign)
    }

    /// Initializes an empty HashSet with the active default allocator.
    @inlinable
    public init(initialCapacity: Int = 16) {
        self.init(allocator: .default, initialCapacity: initialCapacity)
    }

    /// Initializes an empty HashSet with at least the given minimum capacity (matches standard Set).
    @inlinable
    public init(minimumCapacity: Int = 16) {
        let cap = max(16, nextPowerOfTwo((minimumCapacity * 16 + 13) / 14))
        self.init(allocator: .default, initialCapacity: cap)
    }

    /// Initializes an empty HashSet using a specified procedural Allocator.
    @inlinable
    public init(allocator: Allocator = .default, initialCapacity: Int = 16) {
        let cap = max(16, nextPowerOfTwo(initialCapacity))
        self.allocator = allocator
        self._capacity = cap
        self._count = 0
        self._tombstones = 0

        let (totalBytes, elemOffset, maxAlign) = Self.bufferLayout(capacity: cap)
        guard let rawBuffer = allocator.allocate(bytes: totalBytes, alignment: maxAlign) else {
            fatalError("Failed to allocate single storage buffer for HashSet")
        }
        self._ctrl = rawBuffer.bindMemory(to: UInt8.self, capacity: cap)
        core_table_ctrl_init(self._ctrl, UInt(cap))
        self._elements = (rawBuffer + elemOffset).bindMemory(to: Element.self, capacity: cap)
    }

    /// Initializes an empty HashSet allocated directly within an Arena.
    @inlinable
    public init(in arena: inout Arena, initialCapacity: Int = 16) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(allocator: alloc, initialCapacity: initialCapacity)
    }

    /// Creates a new set from the given array of elements (matches standard Set).
    @inlinable
    public init(_ elements: [Element], allocator: Allocator = .default) {
        self.init(allocator: allocator, initialCapacity: elements.count)
        for el in elements {
            _ = self.insert(el)
        }
    }

    deinit {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                _elements.advanced(by: i).deinitialize(count: 1)
            }
        }
        let (totalBytes, _, maxAlign) = Self.bufferLayout(capacity: _capacity)
        allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: totalBytes, alignment: maxAlign)
    }

    /// Number of elements in the set (matches standard Set).
    @inlinable
    public var count: Int {
        _count
    }

    /// Total capacity currently allocated in the set (matches standard Set).
    @inlinable
    public var capacity: Int {
        _capacity
    }

    /// Whether the set contains zero elements (matches standard Set).
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Reserves enough space to store the specified number of elements (matches standard Set).
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        let required = (minimumCapacity * 16 + 13) / 14
        if required > _capacity {
            rehash(to: required)
        }
    }

    /// Fast read-only lookup: ignores tombstones and returns as soon as the element or an empty slot is reached.
    @inlinable
    internal func findReadSlot(forElement element: Element) -> Int {
        let hash = UInt64(bitPattern: Int64(element.hashValue))
        var seq = core_probe_init(UInt(_capacity), hash)
        let hasTombstones = _tombstones > 0

        while true {
            let groupStart = Int(seq.group_idx) &* 16
            let res = core_probe_group_fast(&seq, _ctrl, hasTombstones)

            var matchMask = res.match_mask
            while matchMask != 0 {
                let bit = Int(matchMask.trailingZeroBitCount)
                let slot = groupStart &+ bit
                if _elements[slot] == element {
                    return slot
                }
                matchMask &= (matchMask &- 1)
            }

            if res.empty_mask != 0 || seq.step >= seq.num_groups {
                return -1
            }
        }
    }

    /// Finds the slot index for a given element, and optionally the slot for insertion.
    @inlinable
    internal func findInsertSlot(forElement element: Element, hash: UInt64) -> (slot: Int, insertSlot: Int) {
        var seq = core_probe_init(UInt(_capacity), hash)
        let hasTombstones = _tombstones > 0
        var firstTombstone: Int = -1

        while true {
            let groupStart = Int(seq.group_idx) &* 16
            let res = core_probe_group_fast(&seq, _ctrl, hasTombstones)

            var matchMask = res.match_mask
            while matchMask != 0 {
                let bit = Int(matchMask.trailingZeroBitCount)
                let slot = groupStart &+ bit
                if _elements[slot] == element {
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

    /// Finds the slot index for a given element, and optionally the slot for insertion.
    @inlinable
    internal func findSlot(forElement element: Element) -> (slot: Int, insertSlot: Int) {
        let hash = UInt64(bitPattern: Int64(element.hashValue))
        return findInsertSlot(forElement: element, hash: hash)
    }

    /// Rehashes the set to a new capacity, purging tombstones.
    @usableFromInline
    internal mutating func rehash(to newCapacity: Int) {
        let newCap = max(16, nextPowerOfTwo(newCapacity))
        let (newTotal, newElemOffset, newAlign) = Self.bufferLayout(capacity: newCap)
        guard let newRaw = allocator.allocate(bytes: newTotal, alignment: newAlign) else {
            fatalError("Failed to allocate new buffer during HashSet rehash")
        }
        let newCtrl = newRaw.bindMemory(to: UInt8.self, capacity: newCap)
        core_table_ctrl_init(newCtrl, UInt(newCap))
        let newElems = (newRaw + newElemOffset).bindMemory(to: Element.self, capacity: newCap)

        // Transfer active items using move
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                let el = _elements.advanced(by: i).move()
                let hash = UInt64(bitPattern: Int64(el.hashValue))
                var seq = core_probe_init(UInt(newCap), hash)
                var inserted = false

                while !inserted {
                    let groupStart = Int(seq.group_idx) &* 16
                    let res = core_probe_group_fast(&seq, newCtrl, false)
                    if res.empty_mask != 0 {
                        let emptySlot = groupStart &+ Int(res.empty_mask.trailingZeroBitCount)
                        let h2 = UInt8(hash & 0x7F)
                        newCtrl[emptySlot] = h2
                        newElems.advanced(by: emptySlot).initialize(to: el)
                        inserted = true
                    }
                }
            }
        }

        let (oldTotal, _, oldAlign) = Self.bufferLayout(capacity: _capacity)
        allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: oldTotal, alignment: oldAlign)

        self._ctrl = newCtrl
        self._elements = newElems
        self._capacity = newCap
        self._tombstones = 0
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
        if core_table_rehash_needed(UInt(_count), UInt(_tombstones), UInt(_capacity)) {
            let newCap = (_tombstones > _count) ? _capacity : (_capacity * 2)
            rehash(to: newCap)
        }

        let hash = UInt64(bitPattern: Int64(element.hashValue))
        let (slot, insertSlot) = findInsertSlot(forElement: element, hash: hash)
        if slot >= 0 {
            return (false, _elements[slot])
        }

        guard insertSlot >= 0 else {
            fatalError("No insertion slot available even after rehash")
        }

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _elements.advanced(by: insertSlot).initialize(to: element)

        return (true, element)
    }

    /// Inserts the specified element into the set, updating any existing matching element (matches standard Set).
    /// Returns the existing matching element if replaced, or nil if newly inserted.
    @inlinable
    @discardableResult
    public mutating func update(with newMember: Element) -> Element? {
        if core_table_rehash_needed(UInt(_count), UInt(_tombstones), UInt(_capacity)) {
            let newCap = (_tombstones > _count) ? _capacity : (_capacity * 2)
            rehash(to: newCap)
        }

        let hash = UInt64(bitPattern: Int64(newMember.hashValue))
        let (slot, insertSlot) = findInsertSlot(forElement: newMember, hash: hash)
        if slot >= 0 {
            let old = _elements.advanced(by: slot).move()
            _elements.advanced(by: slot).initialize(to: newMember)
            return old
        }

        guard insertSlot >= 0 else {
            fatalError("No insertion slot available even after rehash")
        }

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _elements.advanced(by: insertSlot).initialize(to: newMember)

        return nil
    }

    /// Removes the specified element from the set (matches standard Set).
    /// Returns the removed element if present, or nil otherwise.
    @inlinable
    @discardableResult
    public mutating func remove(_ element: Element) -> Element? {
        let (slot, _) = findSlot(forElement: element)
        guard slot >= 0 else { return nil }

        let old = _elements.advanced(by: slot).move()
        _ctrl[slot] = 0xFF
        _count -= 1
        _tombstones += 1
        return old
    }

    /// Removes all elements from the set (matches standard Set).
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                _elements.advanced(by: i).deinitialize(count: 1)
            }
        }
        if keepingCapacity {
            core_table_ctrl_init(_ctrl, UInt(_capacity))
            _count = 0
            _tombstones = 0
        } else {
            let (oldTotal, _, oldAlign) = Self.bufferLayout(capacity: _capacity)
            allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: oldTotal, alignment: oldAlign)
            self._capacity = 16
            self._count = 0
            self._tombstones = 0
            let (newTotal, elemOffset, maxAlign) = Self.bufferLayout(capacity: 16)
            guard let raw = allocator.allocate(bytes: newTotal, alignment: maxAlign) else {
                fatalError("Failed to allocate buffer for HashSet.removeAll")
            }
            self._ctrl = raw.bindMemory(to: UInt8.self, capacity: 16)
            core_table_ctrl_init(self._ctrl, 16)
            self._elements = (raw + elemOffset).bindMemory(to: Element.self, capacity: 16)
        }
    }

    /// An array containing all active elements in this set.
    @inlinable
    public var elements: [Element] {
        var result: [Element] = []
        result.reserveCapacity(_count)
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                result.append(_elements[i])
            }
        }
        return result
    }

    /// Iterates over all active elements in the set (matches standard Set).
    @inlinable
    public func forEach(_ body: (Element) throws -> Void) rethrows {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                try body(_elements[i])
            }
        }
    }

    // =========================================================================
    // Set Algebra Operations
    // =========================================================================

    /// Returns a new set containing the elements of this set and the given set.
    @inlinable
    public func union(_ other: borrowing HashSet<Element>) -> HashSet<Element> {
        var result = HashSet<Element>(allocator: allocator, initialCapacity: max(_capacity, other._capacity))
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                _ = result.insert(_elements[i])
            }
        }
        for i in 0..<other._capacity {
            if other._ctrl[i] < 0x80 {
                _ = result.insert(other._elements[i])
            }
        }
        return result
    }

    /// Adds the elements of the given set to this set.
    @inlinable
    public mutating func formUnion(_ other: borrowing HashSet<Element>) {
        for i in 0..<other._capacity {
            if other._ctrl[i] < 0x80 {
                _ = insert(other._elements[i])
            }
        }
    }

    /// Returns a new set with the elements of this set that are not in the given set.
    @inlinable
    public func subtracting(_ other: borrowing HashSet<Element>) -> HashSet<Element> {
        var result = HashSet<Element>(allocator: allocator, initialCapacity: _capacity)
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                let el = _elements[i]
                if !other.contains(el) {
                    _ = result.insert(el)
                }
            }
        }
        return result
    }

    /// Removes the elements of the given set from this set.
    @inlinable
    public mutating func subtract(_ other: borrowing HashSet<Element>) {
        for i in 0..<other._capacity {
            if other._ctrl[i] < 0x80 {
                _ = remove(other._elements[i])
            }
        }
    }

    /// Returns a new set with the elements that are common to both this set and the given set.
    @inlinable
    public func intersection(_ other: borrowing HashSet<Element>) -> HashSet<Element> {
        var result = HashSet<Element>(allocator: allocator, initialCapacity: min(_capacity, other._capacity))
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                let el = _elements[i]
                if other.contains(el) {
                    _ = result.insert(el)
                }
            }
        }
        return result
    }

    /// Returns a boolean value indicating whether this set is a subset of the given set.
    @inlinable
    public func isSubset(of other: borrowing HashSet<Element>) -> Bool {
        guard _count <= other._count else { return false }
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                if !other.contains(_elements[i]) {
                    return false
                }
            }
        }
        return true
    }

    /// Returns a boolean value indicating whether this set is a superset of the given set.
    @inlinable
    public func isSuperset(of other: borrowing HashSet<Element>) -> Bool {
        other.isSubset(of: self)
    }

    /// Returns a boolean value indicating whether this set has no members in common with the given set.
    @inlinable
    public func isDisjoint(with other: borrowing HashSet<Element>) -> Bool {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                if other.contains(_elements[i]) {
                    return false
                }
            }
        }
        return true
    }
}
