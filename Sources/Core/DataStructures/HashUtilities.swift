// Sources/Core/DataStructures/HashUtilities.swift
//
// The shared hash-table utility layer for HashMap/HashSet and their inline
// spellings: the SwissTable probe cursor over the triangular quadratic
// sequence, slot search (read and insert), occupied-slot iteration, inline
// control-byte lending, and capacity math. Containers own storage and payload;
// everything here is storage-agnostic.
public import CoreCxx

/// One probed 16-slot group: the slot index the group starts at and the
/// H2 / empty / deleted bitmasks the SIMD engine derived for it.
@usableFromInline
internal typealias SwissGroup = (
    start: Int, match: UInt16, empty: UInt16, deleted: UInt16
)

/// The shared SwissTable probe cursor over the triangular quadratic probe
/// sequence. Storage owners hand it a pointer to their control bytes plus a
/// capacity; it yields one group at a time and advances the sequence.
///
/// This is the whole of the duplicated probe engine: `HashMap`, `HashSet`,
/// `InlineHashMap` and `InlineHashSet` all drive this cursor and differ only
/// in where their slots live and how a slot's payload compares to a key.
@usableFromInline
internal struct SwissProbe {
    @usableFromInline
    internal var seq: core_probe_seq

    @usableFromInline
    internal let ctrl: UnsafePointer<UInt8>

    @usableFromInline
    internal let hasTombstones: Bool

    @inlinable
    internal init(capacity: Int, hash: UInt64, ctrl: UnsafePointer<UInt8>, hasTombstones: Bool) {
        self.seq = core_probe_init(usize(capacity), u64(hash))
        self.ctrl = ctrl
        self.hasTombstones = hasTombstones
    }

    /// Probes the current group and advances to the next one in the sequence.
    /// Returns `nil` once every group has been visited (only reachable in a
    /// table with no empty slot).
    @inlinable
    internal mutating func next() -> SwissGroup? {
        if seq.step >= seq.num_groups {
            return nil
        }
        let groupStart = Int(seq.group_idx) &* 16
        let res = core_probe_group_fast(&seq, ctrl, hasTombstones)
        return (
            start: groupStart,
            match: res.match_mask,
            empty: res.empty_mask,
            deleted: res.deleted_mask
        )
    }
}

/// Finds the occupied slot whose payload matches `equals`, probing groups
/// until a match or an empty slot is reached. Tombstones are skipped.
@inlinable
internal func swissFindReadSlot<Payload>(
    capacity: Int,
    hash: UInt64,
    ctrl: UnsafePointer<UInt8>,
    hasTombstones: Bool,
    payload: UnsafePointer<Payload>,
    equals: (Payload) -> Bool
) -> Int {
    var probe = SwissProbe(capacity: capacity, hash: hash, ctrl: ctrl, hasTombstones: hasTombstones)
    while let group = probe.next() {
        var match = group.match
        while match != 0 {
            let slot = group.start &+ match.trailingZeroBitCount
            if equals(payload[slot]) {
                return slot
            }
            match &= match &- 1
        }
        if group.empty != 0 {
            return -1
        }
    }
    return -1
}

/// Finds the occupied slot whose payload matches `equals`, or the slot a new
/// entry should be written to (recycling the first tombstone seen, else the
/// first empty slot). Returns `(slot, -1)` when the key exists and
/// `(-1, insertSlot)` otherwise.
@inlinable
internal func swissFindInsertSlot<Payload>(
    capacity: Int,
    hash: UInt64,
    ctrl: UnsafePointer<UInt8>,
    hasTombstones: Bool,
    payload: UnsafePointer<Payload>,
    equals: (Payload) -> Bool
) -> (slot: Int, insertSlot: Int) {
    var probe = SwissProbe(capacity: capacity, hash: hash, ctrl: ctrl, hasTombstones: hasTombstones)
    var firstTombstone = -1
    while let group = probe.next() {
        var match = group.match
        while match != 0 {
            let slot = group.start &+ match.trailingZeroBitCount
            if equals(payload[slot]) {
                return (slot, -1)
            }
            match &= match &- 1
        }
        if group.empty != 0 {
            let emptySlot = group.start &+ group.empty.trailingZeroBitCount
            return (-1, firstTombstone >= 0 ? firstTombstone : emptySlot)
        }
        if hasTombstones, firstTombstone < 0, group.deleted != 0 {
            firstTombstone = group.start &+ group.deleted.trailingZeroBitCount
        }
    }
    return (-1, firstTombstone)
}

/// Visits every occupied slot index (`ctrl[slot] < 0x80`) in storage order.
@inlinable
internal func swissForEachOccupiedSlot<E: Error>(
    ctrl: UnsafePointer<UInt8>,
    capacity: Int,
    _ body: (Int) throws(E) -> Void
) rethrows {
    for slot in 0..<capacity where ctrl[slot] < 0x80 {
        try body(slot)
    }
}

/// Lends inline control bytes to `body` as a plain pointer.
@inlinable
internal func withInlineControl<let Capacity: Int, R>(
    _ ctrl: borrowing InlineArray<Capacity, UInt8>,
    _ body: (UnsafePointer<UInt8>) -> R
) -> R {
    withUnsafePointer(to: ctrl) { ptr in
        body(UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self))
    }
}

/// Capacity a SwissTable needs to hold `minimumCapacity` entries at the
/// 87.5% (14/16) maximum load factor, before rounding to a power of two.
@inlinable
internal func swissRequiredCapacity(_ minimumCapacity: Int) -> Int {
    (minimumCapacity * 16 + 13) / 14
}

/// Rounded table capacity for `minimumCapacity` entries (at least one group).
@inlinable
internal func swissCapacity(forMinimumCapacity minimumCapacity: Int) -> Int {
    max(16, nextPowerOfTwo(swissRequiredCapacity(minimumCapacity)))
}
