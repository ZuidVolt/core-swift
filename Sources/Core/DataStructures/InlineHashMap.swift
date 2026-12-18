// Sources/Core/DataStructures/InlineHashMap.swift
public import CoreCxx

/// A fixed-capacity, cache-friendly hash map backed by a freestanding 16-byte SIMD SwissTable engine.
/// Storage is allocated 100% inline on the stack or enclosing struct via SE-0452 `InlineArray`; zero heap allocation.
///
/// ### Optional-slot overhead
/// `InlineArray` must be fully initialized, so inactive slots are `Optional`
/// (`Key?`/`Value?`) rather than uninitialized memory like `HashMap`'s heap
/// buffer. The discriminator pads each slot to its type's stride: `Int?`
/// costs 16 bytes, not 8. Measured: `InlineHashMap<64, Int, Int>` occupies
/// 2128 bytes of stack vs ~1088 bytes of heap for an equivalent `HashMap`
/// (~2x). Prefer narrow key/value types (`Int32`) when stack budget matters;
/// reach for `HashMap` when occupancy is low or capacity is large.
public struct InlineHashMap<let Capacity: Int, Key: Hashable, Value>: ~Copyable {
    @usableFromInline
    internal var _ctrl: InlineArray<Capacity, UInt8>

    @usableFromInline
    internal var _keys: InlineArray<Capacity, Key?>

    @usableFromInline
    internal var _values: InlineArray<Capacity, Value?>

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
        self._keys = InlineArray(repeating: nil)
        self._values = InlineArray(repeating: nil)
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

    /// Fast read-only lookup: ignores tombstones and returns as soon as the key or an empty slot is reached.
    @inlinable
    internal func findReadSlot(forKey key: Key) -> Int {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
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
                    if let k = _keys[slot], k == key {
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

    /// Finds the slot index for a given key, and optionally the slot for insertion.
    @inlinable
    internal func findInsertSlot(forKey key: Key, hash: UInt64) -> (slot: Int, insertSlot: Int) {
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
                    if let k = _keys[slot], k == key {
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

    /// Finds the slot index for a given key, and optionally the slot for insertion.
    @inlinable
    internal func findSlot(forKey key: Key) -> (slot: Int, insertSlot: Int) {
        let hash = UInt64(bitPattern: Int64(key.hashValue))
        return findInsertSlot(forKey: key, hash: hash)
    }

    /// Accesses the value associated with the given key.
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

    /// Accesses the value with the given key, or the specified default value if the key isn't found.
    @inlinable
    public subscript(key: Key, default defaultValue: @autoclosure () -> Value) -> Value {
        get {
            self[key] ?? defaultValue()
        }
        _modify {
            let hash = UInt64(bitPattern: Int64(key.hashValue))
            let (slot, insertSlot) = findInsertSlot(forKey: key, hash: hash)
            if slot >= 0 {
                var val = _values[slot]!
                yield &val
                _values[slot] = val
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
                _keys[insertSlot] = key
                _values[insertSlot] = val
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
        let (slot, insertSlot) = findInsertSlot(forKey: key, hash: hash)
        if slot >= 0 {
            let old = _values[slot]
            _values[slot] = value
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
        _keys[insertSlot] = key
        _values[insertSlot] = value

        return (true, nil)
    }

    /// Removes the key and its associated value from the map.
    @inlinable
    @discardableResult
    public mutating func removeValue(forKey key: Key) -> Value? {
        let (slot, _) = findSlot(forKey: key)
        guard slot >= 0 else { return nil }

        let old = _values[slot]
        _ctrl[slot] = 0xFF
        _keys[slot] = nil
        _values[slot] = nil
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
        self._keys = InlineArray(repeating: nil)
        self._values = InlineArray(repeating: nil)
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
            if _ctrl[i] < 0x80, let k = _keys[i] {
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
            if _ctrl[i] < 0x80, let v = _values[i] {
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
            if _ctrl[i] < 0x80, let k = _keys[i], let v = _values[i] {
                result.append((key: k, value: v))
            }
        }
        return result
    }

    /// Iterates over all active key-value pairs in the map.
    @inlinable
    public func forEach<E: Error>(_ body: (Key, Value) throws(E) -> Void) rethrows {
        for i in 0..<Capacity {
            if _ctrl[i] < 0x80 {
                if let k = _keys[i], let v = _values[i] {
                    try body(k, v)
                }
            }
        }
    }
}
