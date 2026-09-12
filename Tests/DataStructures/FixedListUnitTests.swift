import Testing

import Core

@Suite("FixedList Tests")
struct FixedListUnitTests {

    @Test("Fixed capacity, deterministic OOM, and indexing")
    func testFixedCapacityAndIndexing() {
        var arena = Arena(capacity: 8192)
        var array = FixedList<Int, 2>(in: &arena)

        let count0 = array.count
        let cap0 = array.capacity
        #expect(count0 == 0)
        #expect(cap0 == 2)

        array.append(1)
        array.append(2)
        let count2 = array.count
        #expect(count2 == 2)
        let full = array.isFull
        #expect(full)

        // At capacity: tryAppend fails deterministically with zero state change.
        let rejected = array.tryAppend(3)
        #expect(!rejected)
        let countStill = array.count
        #expect(countStill == 2)
        let capStill = array.capacity
        #expect(capStill == 2)

        let v0 = array[0]
        let v1 = array[1]
        #expect(v0 == 1)
        #expect(v1 == 2)
    }

    @Test("FixedList span views and in-place mutation")
    func testSpanViews() {
        var arena = Arena(capacity: 4096)
        var array = FixedList<Int, 4>(in: &arena)
        array.append(10)
        array.append(20)

        array.withMutableSpan { s in
            s[0] = 999
        }
        let v0 = array[0]
        #expect(v0 == 999)

        array.withSpan { s in
            #expect(s.count == 2)
            #expect(s[0] == 999)
            #expect(s[1] == 20)
        }
    }

    #if !Embedded
        @Test("FixedList with default system allocator")
        func testFixedListSystemAllocator() {
            var array = FixedList<Int, 8>()
            array.append(100)
            array.append(200)
            let count = array.count
            let v0 = array[0]
            let v1 = array[1]
            #expect(count == 2)
            #expect(v0 == 100)
            #expect(v1 == 200)
        }
    #endif

    @Test("Single upfront allocation, zero steady-state allocation")
    func testFixedListSingleAllocation() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            do {
                var array = FixedList<Int, 16>(allocator: alloc)
                #expect(boxPtr.pointee.allocs == 1, "Init must reserve the full buffer in one allocation")

                for i in 0..<16 {
                    let ok = array.tryAppend(i)
                    #expect(ok)
                }
                let full = array.isFull
                #expect(full)
                #expect(boxPtr.pointee.allocs == 1, "Steady-state inserts must not allocate")

                let rejected = array.tryAppend(999)
                #expect(!rejected)
                #expect(boxPtr.pointee.allocs == 1, "Rejected inserts must not allocate")

                array.removeAll()
                #expect(boxPtr.pointee.allocs == 1)
                #expect(boxPtr.pointee.frees == 0)
                let emptyAfterClear = array.isEmpty
                #expect(emptyAfterClear)

                let rk = array.tryAppend(1234)
                #expect(rk)
                #expect(boxPtr.pointee.allocs == 1)
            }
            #expect(boxPtr.pointee.frees == boxPtr.pointee.allocs, "Upfront buffer must be freed at deinit")
        }
    }

    @Test("Arena bump pointer frozen after init")
    func testFixedListArenaFrozen() {
        var arena = Arena(capacity: 4096)
        var array = FixedList<Int, 8>(in: &arena)
        let afterInit = arena.offset
        for i in 0..<8 {
            array.append(i * 10)
        }
        let afterFill = arena.offset
        #expect(afterFill == afterInit, "Steady state must not advance the bump pointer")
        let rejected = array.tryAppend(999)
        #expect(!rejected)
        let afterOverflow = arena.offset
        #expect(afterOverflow == afterInit, "Overflow must not allocate")
    }
}
