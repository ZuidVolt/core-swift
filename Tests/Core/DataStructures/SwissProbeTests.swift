// Tests/Core/DataStructures/SwissProbeTests.swift
@testable import Core
import Testing

/// Pins the invariants of the shared `SwissProbe` engine directly, once,
/// instead of indirectly through four container suites.
@Suite("SwissProbe shared engine invariants")
struct SwissProbeTests {
    /// Empty control table of `capacity` bytes.
    private static func emptyCtrl(_ capacity: Int) -> [UInt8] {
        [UInt8](repeating: 0x80, count: capacity)
    }

    @Test("empty table: miss, and insert at first empty slot of the initial group")
    func emptyTable() {
        let ctrl = Self.emptyCtrl(16)
        let keys = [Int](repeating: -1, count: 16)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let ctrlPtr = c.baseAddress!
                let hash = UInt64(0x05)
                let read = swissFindReadSlot(
                    capacity: 16, hash: hash, ctrl: ctrlPtr, hasTombstones: false,
                    payload: k.baseAddress!
                ) { $0 == 99 }
                #expect(read == -1)

                let (slot, insertSlot) = swissFindInsertSlot(
                    capacity: 16, hash: hash, ctrl: ctrlPtr, hasTombstones: false,
                    payload: k.baseAddress!
                ) { $0 == 99 }
                #expect(slot == -1)
                #expect(insertSlot == 0)
            }
        }
    }

    @Test("match mask visits every H2-matching slot exactly once")
    func matchMaskVisitsEachSlotOnce() {
        // Every slot is occupied with a non-matching tag except the three
        // H2-matching slots, so no empty slot stops the probe early.
        var ctrl = [UInt8](repeating: 0x01, count: 32)
        ctrl[3] = 0x00
        ctrl[19] = 0x00
        ctrl[30] = 0x00
        let keys = Array(0..<32)
        keys.withUnsafeBufferPointer { k in
            ctrl.withUnsafeBufferPointer { c in
                var visited: [Int] = []
                let read = swissFindReadSlot(
                    capacity: 32, hash: UInt64(0x00), ctrl: c.baseAddress!, hasTombstones: false,
                    payload: k.baseAddress!
                ) { element in
                    visited.append(element)
                    return element == 7
                }
                #expect(read == -1)
                #expect(visited == [3, 19, 30])
            }
        }
    }

    @Test("probe sequence covers every group exactly once before terminating on a full table")
    func probeCoversEveryGroupOnce() {
        for capacity in [16, 32, 64, 128] {
            let ctrl = [UInt8](repeating: 0x42, count: capacity)  // every slot H2-matches
            let keys = [Int](repeating: 0, count: capacity)
            keys.withUnsafeBufferPointer { k in
                ctrl.withUnsafeBufferPointer { c in
                    var visited = 0
                    _ = swissFindReadSlot(
                        capacity: capacity, hash: UInt64(0x42), ctrl: c.baseAddress!,
                        hasTombstones: false, payload: k.baseAddress!
                    ) { _ in
                        visited += 1
                        return false
                    }
                    #expect(visited == capacity, "capacity \(capacity): each slot must be visited once")
                }
            }
        }
    }

    @Test("full table with no tombstone: miss terminates with no insert slot")
    func fullTableNoTombstone() {
        let ctrl = [UInt8](repeating: 0x00, count: 16)
        let keys = [Int](repeating: 0, count: 16)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let (slot, insertSlot) = swissFindInsertSlot(
                    capacity: 16, hash: UInt64(0x11), ctrl: c.baseAddress!, hasTombstones: false,
                    payload: k.baseAddress!
                ) { $0 == 5 }
                #expect(slot == -1)
                #expect(insertSlot == -1)
            }
        }
    }

    @Test("full table with a tombstone: miss terminates and recycles the tombstone")
    func fullTableRecyclesTombstone() {
        var ctrl = [UInt8](repeating: 0x00, count: 16)
        ctrl[9] = 0xFF
        let keys = [Int](repeating: 0, count: 16)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let (slot, insertSlot) = swissFindInsertSlot(
                    capacity: 16, hash: UInt64(0x11), ctrl: c.baseAddress!, hasTombstones: true,
                    payload: k.baseAddress!
                ) { $0 == 5 }
                #expect(slot == -1)
                #expect(insertSlot == 9)
            }
        }
    }

    @Test("tombstone from an earlier group wins over an empty slot in a later group")
    func tombstoneFromEarlierGroupPreferred() {
        var ctrl = Self.emptyCtrl(32)
        // Group 0 is full: one tombstone at 5, occupied elsewhere (tag 0x01, no match).
        for slot in 0..<16 where slot != 5 {
            ctrl[slot] = 0x01
        }
        ctrl[5] = 0xFF
        // Group 1 has an empty slot and no match.
        ctrl[16] = 0x01
        // hash >> 7 & 1 == 0 so group 0 is probed first.
        let hash = UInt64(0x05)
        let keys = [Int](repeating: 0, count: 32)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let (slot, insertSlot) = swissFindInsertSlot(
                    capacity: 32, hash: hash, ctrl: c.baseAddress!, hasTombstones: true,
                    payload: k.baseAddress!
                ) { $0 == 5 }
                #expect(slot == -1)
                #expect(insertSlot == 5)
            }
        }
    }

    @Test("read skipping a tombstone keeps probing and finds a key in a later group")
    func readSkipsTombstoneGroup() {
        var ctrl = Self.emptyCtrl(32)
        for slot in 0..<16 where slot != 5 {
            ctrl[slot] = 0x01
        }
        ctrl[5] = 0xFF
        ctrl[20] = 0x05  // matching H2 for hash 0x05, key 42
        var keys = [Int](repeating: 0, count: 32)
        keys[20] = 42
        let hash = UInt64(0x05)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let read = swissFindReadSlot(
                    capacity: 32, hash: hash, ctrl: c.baseAddress!, hasTombstones: true,
                    payload: k.baseAddress!
                ) { $0 == 42 }
                #expect(read == 20)
            }
        }
    }

    @Test("read stops at the first empty slot even when a match exists later")
    func readStopsAtEmpty() {
        var ctrl = Self.emptyCtrl(32)
        ctrl[0] = 0x05  // H2 matches, key does not
        // slot 1 stays empty: the read probe must stop here.
        ctrl[20] = 0x05  // the key we search for, unreachable past the empty slot
        var keys = [Int](repeating: 0, count: 32)
        keys[0] = 1
        keys[20] = 42
        let hash = UInt64(0x05)
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let read = swissFindReadSlot(
                    capacity: 32, hash: hash, ctrl: c.baseAddress!, hasTombstones: false,
                    payload: k.baseAddress!
                ) { $0 == 42 }
                #expect(read == -1)
            }
        }
    }

    @Test("probe sequence is triangular quadratic: group deltas step 1, 2, 3, ... mod groups")
    func probeSequenceIsTriangular() {
        // Pinning the probe *shape* is deliberate: the engine documents
        // triangular quadratic probing (Boost FOA).  Every slot H2-matches so
        // the equals callback observes every group, in visit order.
        let capacity = 128  // 8 groups
        let ctrl = [UInt8](repeating: 0x42, count: capacity)
        let keys = Array(0..<capacity)
        keys.withUnsafeBufferPointer { k in
            ctrl.withUnsafeBufferPointer { c in
                var groups: [Int] = []
                _ = swissFindReadSlot(
                    capacity: capacity, hash: UInt64(0x42), ctrl: c.baseAddress!,
                    hasTombstones: false, payload: k.baseAddress!
                ) { element in
                    let group = element / 16
                    if groups.last != group { groups.append(group) }
                    return false
                }
                let numGroups = capacity / 16
                #expect(groups.count == numGroups)
                // group_idx starts at (hash >> 7) & (numGroups - 1) == 0 here,
                // then advances by step = 1, 2, 3, ...
                var expected = 0
                for (i, group) in groups.enumerated() {
                    #expect(group == expected, "visit \(i)")
                    expected = (expected + i + 1) & (numGroups - 1)
                }
            }
        }
    }

    @Test("insert prefers an existing match over any tombstone or empty slot")
    func insertPrefersExistingMatch() {
        var ctrl = Self.emptyCtrl(32)
        // Group 0 is full (one tombstone, no match) so the probe must reach group 1.
        for slot in 0..<16 where slot != 5 {
            ctrl[slot] = 0x01
        }
        ctrl[5] = 0xFF
        ctrl[20] = 0x05
        var keys = [Int](repeating: 0, count: 32)
        keys[20] = 42
        ctrl.withUnsafeBufferPointer { c in
            keys.withUnsafeBufferPointer { k in
                let (slot, insertSlot) = swissFindInsertSlot(
                    capacity: 32, hash: UInt64(0x05), ctrl: c.baseAddress!, hasTombstones: true,
                    payload: k.baseAddress!
                ) { $0 == 42 }
                #expect(slot == 20)
                #expect(insertSlot == -1)
            }
        }
    }
}
