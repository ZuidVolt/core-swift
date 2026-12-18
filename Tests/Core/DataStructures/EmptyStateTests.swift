// Tests/Core/DataStructures/EmptyStateTests.swift
import Core
import Testing

// Empty-state lifecycle coverage for the dynamically allocated containers.
//
// Motivation: these suites historically never construct a container with
// capacity 0, so a laziness change that stores a null/sentinel buffer without
// guarding every probe or deallocation path would still pass the suite and only
// crash in real use. Every test here passes against the eager implementation and
// must keep passing once storage becomes lazy.
//
// The `Allocator.probing` assertions are the leak half: a container may allocate
// lazily or eagerly, but by the time it is destroyed every byte it took must be
// returned. That is what catches a broken deinit/removeAll guard without
// relying on a segfault.
//
// Style note: Swift Testing's #expect macro requires Copyable receivers for
// bare property reads and calls, so results from the ~Copyable containers are
// bound to locals first, matching HashMapTests/HashSetTests.

@Suite("Empty-state container lifecycles")
struct EmptyStateTests {

    // MARK: - HashMap

    @Test("HashMap at capacity 0 survives a full lifecycle")
    func hashMapZeroCapacityLifecycle() {
        Allocator.probing(over: .system) { allocator, probe in
            do {
                var map = HashMap<Int, Int>(allocator: allocator, initialCapacity: 0)
                let count0 = map.count
                let isEmpty0 = map.isEmpty
                let missing = map[42]
                let containsMissing = map.contains(key: 42)
                let removedMissing = map.removeValue(forKey: 42)
                let keys0 = map.keys
                let values0 = map.values
                let elements0 = map.elements()
                #expect(count0 == 0)
                #expect(isEmpty0)
                #expect(missing == nil)
                #expect(!containsMissing)
                #expect(removedMissing == nil)
                #expect(keys0.isEmpty)
                #expect(values0.isEmpty)
                #expect(elements0.isEmpty)
                map.forEach { _, _ in
                    Issue.record("forEach visited a key in an empty map")
                }

                // Clearing an already-empty map must not corrupt it.
                map.removeAll(keepingCapacity: true)
                let countAfterKeep = map.count
                #expect(countAfterKeep == 0)
                map.removeAll(keepingCapacity: false)
                let countAfterRelease = map.count
                #expect(countAfterRelease == 0)

                // First write on an empty map must acquire storage itself.
                let inserted = map.insert(key: 7, value: 70)
                #expect(inserted.inserted)
                #expect(inserted.oldValue == nil)
                let count1 = map.count
                let capacity1 = map.capacity
                let value7 = map[7]
                #expect(count1 == 1)
                #expect(capacity1 >= count1)
                #expect(value7 == 70)

                map[8] = 80
                let count2 = map.count
                let value8 = map[8]
                #expect(count2 == 2)
                #expect(value8 == 80)

                // `_modify` path on a map that was just reset to empty.
                map.removeAll()
                let countAfterRemoveAll = map.count
                #expect(countAfterRemoveAll == 0)
                map[9, default: 0] += 1
                let value9 = map[9]
                let countAfterModify = map.count
                #expect(value9 == 1)
                #expect(countAfterModify == 1)

                // reserveCapacity from empty, then write.
                map.removeAll()
                map.reserveCapacity(8)
                let capacityReserved = map.capacity
                let countReserved = map.count
                #expect(capacityReserved >= countReserved)
                map.insert(key: 10, value: 100)
                let value10 = map[10]
                #expect(value10 == 100)

                map.removeAll()
                let finalCount = map.count
                #expect(finalCount == 0)
                // deinit runs here at capacity 0
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            // An untouched capacity-0 map must also destroy cleanly.
            do {
                let untouched = HashMap<Int, Int>(allocator: allocator, initialCapacity: 0)
                let untouchedCount = untouched.count
                let untouchedEmpty = untouched.isEmpty
                #expect(untouchedCount == 0)
                #expect(untouchedEmpty)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            // Dropping a non-empty map must deinitialize and free everything.
            do {
                var dropped = HashMap<Int, Int>(allocator: allocator, initialCapacity: 0)
                dropped.insert(key: 3, value: 3)
                let has3 = dropped.contains(key: 3)
                #expect(has3)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)
        }

        // minimumCapacity: 0 and an empty sequence must be equally safe.
        // Uses the default allocator: the minimumCapacity init takes no allocator.
        do {
            var map = HashMap<Int, Int>(minimumCapacity: 0)
            map.insert(key: 1, value: 1)
            let value1 = map[1]
            #expect(value1 == 1)
        }
        do {
            var fromSequence = HashMap<Int, Int>(uniqueKeysWithValues: [])
            fromSequence.insert(key: 2, value: 2)
            let value2 = fromSequence[2]
            #expect(value2 == 2)
            fromSequence.removeAll()
        }
    }

    // MARK: - HashSet

    @Test("HashSet at capacity 0 survives a full lifecycle")
    func hashSetZeroCapacityLifecycle() {
        Allocator.probing(over: .system) { allocator, probe in
            do {
                var set = HashSet<Int>(allocator: allocator, initialCapacity: 0)
                let count0 = set.count
                let isEmpty0 = set.isEmpty
                let contains1 = set.contains(1)
                let removed1 = set.remove(1)
                let elements0 = set.elements
                #expect(count0 == 0)
                #expect(isEmpty0)
                #expect(!contains1)
                #expect(removed1 == nil)
                #expect(elements0.isEmpty)

                set.removeAll(keepingCapacity: true)
                let countAfterKeep = set.count
                #expect(countAfterKeep == 0)
                set.removeAll(keepingCapacity: false)
                let countAfterRelease = set.count
                #expect(countAfterRelease == 0)

                let inserted = set.insert(5)
                #expect(inserted.inserted)
                let count1 = set.count
                let capacity1 = set.capacity
                let contains5 = set.contains(5)
                #expect(count1 == 1)
                #expect(capacity1 >= count1)
                #expect(contains5)

                let updated = set.update(with: 5)
                let countAfterUpdate = set.count
                #expect(updated == 5)
                #expect(countAfterUpdate == 1)
                let removed5 = set.remove(5)
                let countAfterRemove = set.count
                #expect(removed5 == 5)
                #expect(countAfterRemove == 0)

                set.removeAll()
                let reinserted = set.insert(6)
                let contains6 = set.contains(6)
                #expect(reinserted.inserted)
                #expect(contains6)
                set.removeAll()
                // deinit runs here at capacity 0
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            do {
                let untouched = HashSet<Int>(allocator: allocator, initialCapacity: 0)
                let untouchedCount = untouched.count
                #expect(untouchedCount == 0)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            do {
                var dropped = HashSet<Int>(allocator: allocator, initialCapacity: 0)
                _ = dropped.insert(3)
                let has3 = dropped.contains(3)
                #expect(has3)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)
        }
    }

    // MARK: - ByteBuffer

    @Test("ByteBuffer at capacity 0 survives a full lifecycle")
    func byteBufferZeroCapacityLifecycle() {
        Allocator.probing(over: .system) { allocator, probe in
            do {
                var buf = ByteBuffer(capacity: 0, allocator: allocator)
                let count0 = buf.count
                let isEmpty0 = buf.isEmpty
                #expect(count0 == 0)
                #expect(isEmpty0)
                do {
                    let span0 = buf.asSpan()
                    #expect(span0.count == 0)
                }
                do {
                    let mutableSpan0 = buf.asMutableSpan()
                    #expect(mutableSpan0.count == 0)
                }

                buf.removeAll(keepingCapacity: true)
                let countAfterKeep = buf.count
                #expect(countAfterKeep == 0)
                buf.removeAll(keepingCapacity: false)
                let countAfterRelease = buf.count
                #expect(countAfterRelease == 0)

                // First append must acquire storage itself.
                buf.append(0xAB)
                let count1 = buf.count
                let capacity1 = buf.capacity
                let byte0 = buf.asSpan()[0]
                #expect(count1 == 1)
                #expect(capacity1 >= count1)
                #expect(byte0 == 0xAB)

                let payload: [UInt8] = [0xCD, 0xEF]
                payload.withSpan { span in
                    buf.append(bytes: ByteSpan(span))
                }
                let count3 = buf.count
                let byte2 = buf.asSpan()[2]
                #expect(count3 == 3)
                #expect(byte2 == 0xEF)

                buf.appendUInt16LE(0x1234)
                buf.appendUInt32BE(0x89AB_CDEF)
                buf.appendUInt64LE(0x0102_0304_0506_0708)
                let count17 = buf.count
                let capacity17 = buf.capacity
                #expect(count17 == 17)
                #expect(capacity17 >= count17)

                // Reuse after keeping capacity.
                buf.removeAll(keepingCapacity: true)
                let countKept = buf.count
                #expect(countKept == 0)
                buf.append(0x01)
                let byteAfterKeep = buf.asSpan()[0]
                #expect(byteAfterKeep == 0x01)

                // Reuse after releasing capacity.
                buf.removeAll(keepingCapacity: false)
                let countReleased = buf.count
                #expect(countReleased == 0)
                buf.append(0x02)
                let byteAfterRelease = buf.asSpan()[0]
                #expect(byteAfterRelease == 0x02)
                buf.removeAll()
                // deinit runs here at capacity 0
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            do {
                let untouched = ByteBuffer(capacity: 0, allocator: allocator)
                let untouchedCount = untouched.count
                let untouchedSpan = untouched.asSpan()
                #expect(untouchedCount == 0)
                #expect(untouchedSpan.count == 0)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)

            do {
                var dropped = ByteBuffer(capacity: 0, allocator: allocator)
                dropped.append(0xAA)
                let droppedCount = dropped.count
                #expect(droppedCount == 1)
            }
            #expect(probe.statistics.liveBytes == 0)
            #expect(probe.statistics.allocations == probe.statistics.frees)
        }
    }
}
