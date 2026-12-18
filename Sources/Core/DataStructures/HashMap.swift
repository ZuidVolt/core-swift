// Sources/Core/DataStructures/HashMap.swift
public import CoreCxx

@inlinable
internal func nextPowerOfTwo(_ n: Int) -> Int {
    guard n > 1 else { return 1 }
    let maxSafe = 1 &<< (Int.bitWidth - 2)
    guard n <= maxSafe else { return maxSafe }
    return 1 &<< (Int.bitWidth - (n - 1).leadingZeroBitCount)
}

/// A high-performance, cache-coherent hash map backed by a freestanding 16-byte SIMD SwissTable engine.
/// Supports both standard procedural allocation and custom `Arena` allocation.
public struct HashMap<Key: Hashable, Value>: ~Copyable {
    @usableFromInline
    internal var _ctrl: UnsafeMutablePointer<UInt8>

    @usableFromInline
    internal var _keys: UnsafeMutablePointer<Key>

    @usableFromInline
    internal var _values: UnsafeMutablePointer<Value>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _tombstones: Int

    @usableFromInline
    internal var _capacity: Int

    @usableFromInline
    internal var allocator: Allocator

    /// Computes the layout and total bytes for a single contiguous table allocation.
    @inlinable
    internal static func bufferLayout(capacity: Int) -> (
        totalBytes: Int, keyOffset: Int, valOffset: Int, alignment: Int
    ) {
        let ctrlBytes = capacity
        let keyAlign = MemoryLayout<Key>.alignment
        let keyOffset = (ctrlBytes + keyAlign - 1) & ~(keyAlign - 1)
        let keyBytes = capacity * MemoryLayout<Key>.stride
        let valAlign = MemoryLayout<Value>.alignment
        let valOffset = (keyOffset + keyBytes + valAlign - 1) & ~(valAlign - 1)
        let valBytes = capacity * MemoryLayout<Value>.stride
        let totalBytes = valOffset + valBytes
        let maxAlign = max(16, max(keyAlign, valAlign))
        return (totalBytes, keyOffset, valOffset, maxAlign)
    }

    /// Initializes an empty HashMap with the active default allocator.
    /// Explicit so `HashMap()` is not ambiguous between the defaulted
    /// `initialCapacity:` and `minimumCapacity:` initializers.
    @inlinable
    public init() {
        self.init(allocator: .default, initialCapacity: 16)
    }

    /// Initializes an empty HashMap with the active default allocator.
    @inlinable
    public init(initialCapacity: Int = 16) {
        self.init(allocator: .default, initialCapacity: initialCapacity)
    }

    /// Initializes an empty HashMap with at least the given minimum capacity.
    @inlinable
    public init(minimumCapacity: Int = 16) {
        let cap = max(16, nextPowerOfTwo((minimumCapacity * 16 + 13) / 14))
        self.init(allocator: .default, initialCapacity: cap)
    }

    /// Initializes an empty HashMap using a specified procedural Allocator.
    @inlinable
    public init(allocator: Allocator = .default, initialCapacity: Int = 16) {
        let cap = max(16, nextPowerOfTwo(initialCapacity))
        self.allocator = allocator
        self._capacity = cap
        self._count = 0
        self._tombstones = 0

        let (totalBytes, keyOffset, valOffset, maxAlign) = Self.bufferLayout(capacity: cap)
        guard let rawBuffer = allocator.allocate(bytes: totalBytes, alignment: maxAlign) else {
            panic("Failed to allocate single storage buffer for HashMap")
        }
        self._ctrl = rawBuffer.bindMemory(to: UInt8.self, capacity: cap)
        core_table_ctrl_init(self._ctrl, usize(cap))

        self._keys = (rawBuffer + keyOffset).bindMemory(to: Key.self, capacity: cap)
        self._values = (rawBuffer + valOffset).bindMemory(to: Value.self, capacity: cap)
    }

    /// Initializes an empty HashMap allocated directly within an Arena.
    @inlinable
    public init(in arena: inout Arena, initialCapacity: Int = 16) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(allocator: alloc, initialCapacity: initialCapacity)
    }

    /// Creates a new dictionary with the given key-value pairs.
    @inlinable
    public init<S: Sequence>(
        uniqueKeysWithValues elements: S, allocator: Allocator = .default
    ) where S.Element == (Key, Value) {
        self.init(allocator: allocator, initialCapacity: elements.underestimatedCount)
        for (k, v) in elements {
            self[k] = v
        }
    }

    deinit {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                _keys.advanced(by: i).deinitialize(count: 1)
                _values.advanced(by: i).deinitialize(count: 1)
            }
        }
        let (totalBytes, _, _, maxAlign) = Self.bufferLayout(capacity: _capacity)
        allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: totalBytes, alignment: maxAlign)
    }

    /// Number of active key-value pairs in the map.
    @inlinable
    public var count: Int {
        _count
    }

    /// Total capacity currently allocated in the table.
    @inlinable
    public var capacity: Int {
        _capacity
    }

    /// Whether the map contains zero key-value pairs.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Reserves enough space to store the specified number of key-value pairs .
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        let required = (minimumCapacity * 16 + 13) / 14
        if required > _capacity {
            rehash(to: required)
        }
    }

    /// Fast read-only lookup: ignores tombstones and returns as soon as the key or an empty slot is reached.
    @inlinable
    internal func findReadSlot(forKey key: Key) -> Int {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
        var seq = core_probe_init(usize(_capacity), u64(hash))
        let hasTombstones = _tombstones > 0

        while true {
            let groupStart = Int(seq.group_idx) &* 16
            let res = core_probe_group_fast(&seq, _ctrl, hasTombstones)

            var matchMask = res.match_mask
            while matchMask != 0 {
                let bit = Int(matchMask.trailingZeroBitCount)
                let slot = groupStart &+ bit
                if _keys[slot] == key {
                    return slot
                }
                matchMask &= (matchMask &- 1)
            }

            if res.empty_mask != 0 || seq.step >= seq.num_groups {
                return -1
            }
        }
    }

    /// Finds the slot index for a given key, and optionally the slot for insertion.
    @inlinable
    internal func findInsertSlot(forKey key: Key, hash: UInt64) -> (slot: Int, insertSlot: Int) {
        var seq = core_probe_init(usize(_capacity), u64(hash))
        let hasTombstones = _tombstones > 0
        var firstTombstone: Int = -1

        while true {
            let groupStart = Int(seq.group_idx) &* 16
            let res = core_probe_group_fast(&seq, _ctrl, hasTombstones)

            var matchMask = res.match_mask
            while matchMask != 0 {
                let bit = Int(matchMask.trailingZeroBitCount)
                let slot = groupStart &+ bit
                if _keys[slot] == key {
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

    /// Rehashes the table to a new capacity, purging tombstones.
    @usableFromInline
    internal mutating func rehash(to newCapacity: Int) {
        let newCap = max(16, nextPowerOfTwo(newCapacity))
        let (newTotal, newKeyOffset, newValOffset, newAlign) = Self.bufferLayout(capacity: newCap)
        guard let newRaw = allocator.allocate(bytes: newTotal, alignment: newAlign) else {
            panic("Failed to allocate new buffer during HashMap rehash")
        }
        let newCtrl = newRaw.bindMemory(to: UInt8.self, capacity: newCap)
        core_table_ctrl_init(newCtrl, usize(newCap))
        let newKeys = (newRaw + newKeyOffset).bindMemory(to: Key.self, capacity: newCap)
        let newValues = (newRaw + newValOffset).bindMemory(to: Value.self, capacity: newCap)

        // Transfer active items using move
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                let k = _keys.advanced(by: i).move()
                let v = _values.advanced(by: i).move()
                let hash = UInt64(bitPattern: Int64(k.hashValue))
                var seq = core_probe_init(usize(newCap), u64(hash))
                var inserted = false

                while !inserted {
                    let groupStart = Int(seq.group_idx) &* 16
                    let res = core_probe_group_fast(&seq, newCtrl, false)
                    if res.empty_mask != 0 {
                        let emptySlot = groupStart &+ Int(res.empty_mask.trailingZeroBitCount)
                        let h2 = UInt8(hash & 0x7F)
                        newCtrl[emptySlot] = h2
                        newKeys.advanced(by: emptySlot).initialize(to: k)
                        newValues.advanced(by: emptySlot).initialize(to: v)
                        inserted = true
                    }
                }
            }
        }

        let (oldTotal, _, _, oldAlign) = Self.bufferLayout(capacity: _capacity)
        allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: oldTotal, alignment: oldAlign)

        self._ctrl = newCtrl
        self._keys = newKeys
        self._values = newValues
        self._capacity = newCap
        self._tombstones = 0
    }

    /// Accesses the value associated with the given key .
    @inlinable
    public subscript(key: Key) -> Value? {
        get {
            let slot = findReadSlot(forKey: key)
            guard slot >= 0 else { return nil }
            return _values[slot]
        }
        set {
            if let newValue {
                _ = insert(key: key, value: newValue)
            } else {
                _ = removeValue(forKey: key)
            }
        }
    }

    /// Accesses the value with the given key, or the specified default value if the key isn't found .
    @inlinable
    public subscript(key: Key, default defaultValue: @autoclosure () -> Value) -> Value {
        get {
            self[key] ?? defaultValue()
        }
        _modify {
            if core_table_rehash_needed(usize(_count), usize(_tombstones), usize(_capacity)) {
                let newCap = (_tombstones > _count) ? _capacity : (_capacity * 2)
                rehash(to: newCap)
            }

            let hash = UInt64(bitPattern: Int64(key.hashValue))
            let (slot, insertSlot) = findInsertSlot(forKey: key, hash: hash)
            if slot >= 0 {
                yield &_values[slot]
            } else {
                guard insertSlot >= 0 else {
                    panic("HashMap capacity exceeded")
                }
                if _ctrl[insertSlot] == CORE_CTRL_DELETED {
                    _tombstones -= 1
                }
                _count += 1
                let h2 = UInt8(hash & 0x7F)
                _ctrl[insertSlot] = h2
                _keys.advanced(by: insertSlot).initialize(to: key)
                _values.advanced(by: insertSlot).initialize(to: defaultValue())
                yield &_values[insertSlot]
            }
        }
    }

    /// Updates the value stored in the dictionary for the given key, or adds a new key-value pair if the key doesn't exist.
    /// Returns the value that was replaced, or nil if a new key-value pair was added .
    @inlinable
    @discardableResult
    public mutating func updateValue(_ value: Value, forKey key: Key) -> Value? {
        let (_, old) = insert(key: key, value: value)
        return old
    }

    /// Inserts the given key-value pair, or updates the existing value.
    /// Automatically grows and rehashes when load factor exceeds 87.5%.
    @inlinable
    @discardableResult
    public mutating func insert(key: Key, value: Value) -> (inserted: Bool, oldValue: Value?) {
        if core_table_rehash_needed(usize(_count), usize(_tombstones), usize(_capacity)) {
            let newCap = (_tombstones > _count) ? _capacity : (_capacity * 2)
            rehash(to: newCap)
        }

        let hash = UInt64(bitPattern: Int64(key.hashValue))
        let (slot, insertSlot) = findInsertSlot(forKey: key, hash: hash)
        if slot >= 0 {
            let old = _values[slot]
            _values[slot] = value
            return (false, old)
        }

        guard insertSlot >= 0 else {
            panic("No insertion slot available even after rehash")
        }

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _keys.advanced(by: insertSlot).initialize(to: key)
        _values.advanced(by: insertSlot).initialize(to: value)

        return (true, nil)
    }

    /// Removes the key and its associated value from the map .
    @inlinable
    @discardableResult
    public mutating func removeValue(forKey key: Key) -> Value? {
        // Read probe suffices: removal needs the live slot, never an insert slot,
        // so tombstone tracking and deleted-mask work are skipped.
        let slot = findReadSlot(forKey: key)
        guard slot >= 0 else { return nil }

        let old = _values.advanced(by: slot).move()
        _keys.advanced(by: slot).deinitialize(count: 1)
        _ctrl[slot] = 0xFF
        _count -= 1
        _tombstones += 1
        return old
    }

    /// Returns `true` if the map contains the given key.
    @inlinable
    public func contains(key: Key) -> Bool {
        findReadSlot(forKey: key) >= 0
    }

    /// Removes all elements from the map .
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                _keys.advanced(by: i).deinitialize(count: 1)
                _values.advanced(by: i).deinitialize(count: 1)
            }
        }
        if keepingCapacity {
            core_table_ctrl_init(_ctrl, usize(_capacity))
            _count = 0
            _tombstones = 0
        } else {
            let (oldTotal, _, _, oldAlign) = Self.bufferLayout(capacity: _capacity)
            allocator.deallocate(pointer: UnsafeMutableRawPointer(_ctrl), bytes: oldTotal, alignment: oldAlign)
            self._capacity = 16
            self._count = 0
            self._tombstones = 0
            let (newTotal, keyOffset, valOffset, maxAlign) = Self.bufferLayout(capacity: 16)
            guard let raw = allocator.allocate(bytes: newTotal, alignment: maxAlign) else {
                panic("Failed to allocate buffer for HashMap.removeAll")
            }
            self._ctrl = raw.bindMemory(to: UInt8.self, capacity: 16)
            core_table_ctrl_init(self._ctrl, 16)
            self._keys = (raw + keyOffset).bindMemory(to: Key.self, capacity: 16)
            self._values = (raw + valOffset).bindMemory(to: Value.self, capacity: 16)
        }
    }

    /// An array containing all keys in this map .
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var keys: [Key] {
        var result: [Key] = []
        result.reserveCapacity(_count)
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                result.append(_keys[i])
            }
        }
        return result
    }

    /// An array containing all values in this map .
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var values: [Value] {
        var result: [Value] = []
        result.reserveCapacity(_count)
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                result.append(_values[i])
            }
        }
        return result
    }

    /// Returns an array of all key-value pairs stored in the table.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public func elements() -> [(key: Key, value: Value)] {
        var result: [(key: Key, value: Value)] = []
        result.reserveCapacity(_count)
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                result.append((key: _keys[i], value: _values[i]))
            }
        }
        return result
    }

    /// Iterates over all active key-value pairs in the map .
    @inlinable
    public func forEach<E: Error>(_ body: (Key, Value) throws(E) -> Void) rethrows {
        for i in 0..<_capacity {
            if _ctrl[i] < 0x80 {
                try body(_keys[i], _values[i])
            }
        }
    }
}
