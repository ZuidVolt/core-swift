// Sources/Core/DataStructures/InlineHashMap.swift
public import CoreCxx

/// A fixed-capacity, cache-friendly hash map backed by a freestanding 16-byte SIMD SwissTable engine.
/// Storage is allocated 100% inline on the stack or enclosing struct via SE-0452 `InlineArray`; zero heap allocation.
///
/// ### Optional-slot overhead
/// `InlineArray` must be fully initialized, so inactive slots carry a
/// discriminator. A single shared tag per slot keeps it to one per slot:
/// measured `InlineHashMap<64, Int, Int>` occupies 1616 bytes of stack
/// (~24% less than the earlier per-field `Optional` layout's 2128) vs
/// ~1088 bytes of heap for an equivalent `HashMap`. Prefer narrow
/// key/value types (`Int32`) when stack budget matters; reach for
/// `HashMap` when occupancy is low or capacity is large.
public struct InlineHashMap<let Capacity: Int, Key: Hashable, Value>: ~Copyable {
    /// One shared discriminator per slot instead of one per key and one per value.
    @usableFromInline
    internal enum Slot {
        case empty
        case tombstone
        case occupied(Key, Value)
    }

    @usableFromInline
    internal var _ctrl: InlineArray<Capacity, UInt8>

    @usableFromInline
    internal var _slots: InlineArray<Capacity, Slot>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _tombstones: Int

    /// Initializes an empty FixedHashMap with compile-time capacity.
    /// `Capacity` must be a power of two greater than or equal to 16.
    @inlinable
    public init() {
        precondition(
            Capacity >= 16 && (Capacity & (Capacity - 1)) == 0,
            "FixedHashMap Capacity must be a power of two >= 16"
        )
        self._ctrl = InlineArray(repeating: 0x80)
        self._slots = InlineArray(repeating: .empty)
        self._count = 0
        self._tombstones = 0
    }

    /// Creates a new fixed dictionary with the given key-value pairs.
    @inlinable
    public init<S: Sequence>(uniqueKeysWithValues elements: S) where S.Element == (Key, Value) {
        self.init()
        var loaded = 0
        for (k, v) in elements {
            loaded += 1
            precondition(
                loaded <= (Capacity * 14) / 16,
                "Initial elements exceed FixedHashMap maximum 87.5% load factor"
            )
            self[k] = v
        }
    }

    /// Number of active key-value pairs currently stored in the map.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of slots in the map.
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the map contains zero key-value pairs.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the table has reached the 87.5% maximum load factor threshold.
    @inlinable
    public var isFull: Bool {
        core_table_rehash_needed(usize(_count), usize(_tombstones), usize(Capacity))
    }

    /// Validates that the requested capacity does not exceed the compile-time bound.
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        precondition(
            minimumCapacity <= (Capacity * 14) / 16,
            "FixedHashMap cannot reserve beyond maximum capacity \(Capacity)"
        )
    }

    /// Fast read-only lookup: skips tombstones and stops at the key or an empty slot.
    @inlinable
    internal func findReadSlot(forKey key: Key) -> Int {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
        return withInlineControl(_ctrl) { rawCtrl in
            withUnsafePointer(to: _slots) { rawSlots in
                let slots = UnsafeRawPointer(rawSlots).assumingMemoryBound(to: Slot.self)
                return swissFindReadSlot(
                    capacity: Capacity, hash: hash, ctrl: rawCtrl, hasTombstones: _tombstones > 0,
                    payload: slots
                ) { entry in
                    if case .occupied(let k, _) = entry {
                        return k == key
                    }
                    return false
                }
            }
        }
    }

    /// Finds the slot index for a given key, and optionally the slot for insertion.
    @inlinable
    internal func findInsertSlot(forKey key: Key, hash: UInt64) -> (slot: Int, insertSlot: Int) {
        return withInlineControl(_ctrl) { rawCtrl in
            withUnsafePointer(to: _slots) { rawSlots in
                let slots = UnsafeRawPointer(rawSlots).assumingMemoryBound(to: Slot.self)
                return swissFindInsertSlot(
                    capacity: Capacity, hash: hash, ctrl: rawCtrl, hasTombstones: _tombstones > 0,
                    payload: slots
                ) { entry in
                    if case .occupied(let k, _) = entry {
                        return k == key
                    }
                    return false
                }
            }
        }
    }

    /// Mutating twin of ``findInsertSlot(forKey:hash:)``: borrows the payload
    /// storage in place instead of materializing a by-value copy of `self`.
    @inlinable
    internal mutating func findInsertSlotMutating(
        forKey key: Key, hash: UInt64
    ) -> (slot: Int, insertSlot: Int) {
        return withInlineControl(_ctrl) { rawCtrl in
            withUnsafeMutablePointer(to: &_slots) { rawSlots in
                let slots = UnsafeMutableRawPointer(rawSlots).assumingMemoryBound(to: Slot.self)
                return swissFindInsertSlot(
                    capacity: Capacity, hash: hash, ctrl: rawCtrl, hasTombstones: _tombstones > 0,
                    payload: slots
                ) { entry in
                    if case .occupied(let k, _) = entry {
                        return k == key
                    }
                    return false
                }
            }
        }
    }

    /// Finds the slot index for a given key, and optionally the slot for insertion.
    @inlinable
    internal func findSlot(forKey key: Key) -> (slot: Int, insertSlot: Int) {
        findInsertSlot(forKey: key, hash: UInt64(bitPattern: Int64(key.hashValue)))
    }

    /// Accesses the value associated with the given key.
    @inlinable
    public subscript(key: Key) -> Value? {
        get {
            let slot = findReadSlot(forKey: key)
            guard slot >= 0, case .occupied(_, let value) = _slots[slot] else { return nil }
            return value
        }
        set {
            if let newValue {
                _ = insert(key: key, value: newValue)
            } else {
                _ = removeValue(forKey: key)
            }
        }
    }

    /// Accesses the value with the given key, or the specified default value if the key isn't found.
    @inlinable
    public subscript(key: Key, default defaultValue: @autoclosure () -> Value) -> Value {
        get {
            self[key] ?? defaultValue()
        }
        _modify {
            let hash = UInt64(bitPattern: Int64(key.hashValue))
            let (slot, insertSlot) = findInsertSlotMutating(forKey: key, hash: hash)
            if slot >= 0, case .occupied(_, let existing) = _slots[slot] {
                var val = existing
                yield &val
                _slots[slot] = .occupied(key, val)
            } else {
                guard insertSlot >= 0 else {
                    panic("FixedHashMap capacity exceeded (all slots occupied)")
                }
                precondition(!isFull, "FixedHashMap load factor exceeded 87.5% maximum")

                var val = defaultValue()
                yield &val

                if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
                    _tombstones -= 1
                }
                _count += 1

                let h2 = UInt8(hash & 0x7F)
                _ctrl[insertSlot] = h2
                _slots[insertSlot] = .occupied(key, val)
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
    /// Returns a tuple indicating whether a new pair was inserted and any replaced old value.
    @inlinable
    @discardableResult
    public mutating func insert(key: Key, value: Value) -> (inserted: Bool, oldValue: Value?) {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
        let (slot, insertSlot) = findInsertSlotMutating(forKey: key, hash: hash)
        if slot >= 0, case .occupied(let existingKey, let old) = _slots[slot] {
            _slots[slot] = .occupied(existingKey, value)
            return (false, old)
        }

        guard insertSlot >= 0 else {
            panic("FixedHashMap capacity exceeded (all slots occupied)")
        }

        precondition(!isFull, "FixedHashMap load factor exceeded 87.5% maximum")

        if _tombstones > 0, _ctrl[insertSlot] == 0xFF {
            _tombstones -= 1
        }
        _count += 1

        let h2 = UInt8(hash & 0x7F)
        _ctrl[insertSlot] = h2
        _slots[insertSlot] = .occupied(key, value)

        return (true, nil)
    }

    /// Removes the key and its associated value from the map.
    @inlinable
    @discardableResult
    public mutating func removeValue(forKey key: Key) -> Value? {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
        let (slot, _) = findInsertSlotMutating(forKey: key, hash: hash)
        guard slot >= 0 else { return nil }

        guard case .occupied(_, let old) = _slots[slot] else { return nil }
        _ctrl[slot] = 0xFF
        _slots[slot] = .tombstone
        _count -= 1
        _tombstones += 1
        return old
    }

    /// Returns `true` if the map contains the given key.
    @inlinable
    public func contains(key: Key) -> Bool {
        findReadSlot(forKey: key) >= 0
    }

    /// Removes all elements from the map.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _ = keepingCapacity
        self._ctrl = InlineArray(repeating: 0x80)
        self._slots = InlineArray(repeating: .empty)
        self._count = 0
        self._tombstones = 0
    }

    /// An array containing all keys in this map.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var keys: [Key] {
        var result: [Key] = []
        result.reserveCapacity(_count)
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, case .occupied(let k, _) = _slots[i] {
                result.append(k)
            }
        }
        return result
    }

    /// An array containing all values in this map.
    @inlinable
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Snapshot accessor by contract; iteration twins cover hot paths")
    public var values: [Value] {
        var result: [Value] = []
        result.reserveCapacity(_count)
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, case .occupied(_, let v) = _slots[i] {
                result.append(v)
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
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, case .occupied(let k, let v) = _slots[i] {
                result.append((key: k, value: v))
            }
        }
        return result
    }

    /// Iterates over all active key-value pairs in the map.
    @inlinable
    public func forEach<E: Error>(_ body: (Key, Value) throws(E) -> Void) rethrows {
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80, case .occupied(let k, let v) = _slots[i] {
                try body(k, v)
            }
        }
    }
}
