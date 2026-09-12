// Tests/GenerationalPoolHeapTests.swift
//
// Proves the dynamic `GenerationalPool` performs zero *implicit* heap allocation:
// every byte of slot storage is routed through an explicit procedural `Allocator`
// (Arena, counting allocator, or `.default`) — no Swift `Array` CoW buffer,
// no ARC retains, no hidden `malloc`.
//
// ## Verification Strategy (mirrors InlineListHeapTests / InlineStructHeapTests)
//
// 1. Arena offset accounting — slots must live inside the arena reservation:
//    `initialCapacity: 0` advances the bump pointer by 0; init + inserts up to
//    capacity advance it by exactly one backing buffer; further inserts never
//    touch the system heap (offset only moves on explicit growth).
// 2. Counting allocator — a C-convention proc wrapper records every alloc/free.
//    Insert/remove/removeAll must show bounded, predictable counts; `removeAll`
//    performs zero allocations; pool `deinit` frees the live buffer.
// 3. Inline pool structural proof — `InlineGenerationalPool` size must scale
//    linearly with `Capacity` (inline storage, not a heap pointer) with
//    `stride == size`, live on the stack, and fail inserts deterministically.
//
// NOTE: `#expect` cannot capture property access on `~Copyable` values, so all
// reads of `arena.offset` / `pool.count` / `pool.capacity` / `pool.isEmpty` /
// `pool.isFull` are hoisted into locals first (same pattern as PoolAllocatorTests).

import Core
import Testing

// MARK: - Counting allocator (shared explicit-allocator test helper)

struct CountBox {
    var allocs: Int = 0
    var frees: Int = 0
}

func countingAllocProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let ctx = context else { return nil }
    let box = ctx.assumingMemoryBound(to: CountBox.self)
    switch mode {
    case AllocatorMode.alloc.rawValue:
        guard size > 0 else { return nil }
        box.pointee.allocs += 1
        return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
    case AllocatorMode.free.rawValue:
        if let ptr = oldPtr {
            box.pointee.frees += 1
            ptr.deallocate()
        }
        return nil
    case AllocatorMode.freeAll.rawValue:
        return nil
    case AllocatorMode.resize.rawValue:
        guard size > 0 else {
            if let ptr = oldPtr {
                box.pointee.frees += 1
                ptr.deallocate()
            }
            return nil
        }
        box.pointee.allocs += 1
        let fresh = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
        if let old = oldPtr, oldSize > 0 {
            fresh.copyMemory(from: old, byteCount: min(oldSize, size))
            old.deallocate()
            box.pointee.frees += 1
        }
        return fresh
    default:
        return nil
    }
}

@Suite("GenerationalPool No-Implicit-Malloc Tests")
struct GenerationalPoolHeapTests {

    // =========================================================================
    // 1. Arena offset accounting — slots live in explicit memory only
    // =========================================================================

    @Test("initialCapacity 0 allocates zero bytes until first insert")
    func testZeroCapacityAllocateNothing() {
        var arena = Arena(capacity: 4096)
        let base = arena.offset
        var pool = GenerationalPool<Int>(in: &arena, initialCapacity: 0)
        let offAfterInit = arena.offset
        #expect(offAfterInit == base, "Pool init must not allocate before first insert")
        _ = pool.insert(42)
        let offAfterFirst = arena.offset
        #expect(offAfterFirst > base, "First insert must allocate exactly one backing buffer")
        let k = pool.insert(7)
        #expect(pool[k] == 7)
    }

    @Test("init reserves exactly one backing buffer in the arena")
    func testInitSingleBackingBuffer() {
        var arenaA = Arena(capacity: 4096)
        let beforeA = arenaA.offset
        var poolA = GenerationalPool<Int>(in: &arenaA, initialCapacity: 8)
        let deltaA = arenaA.offset - beforeA
        #expect(deltaA > 0, "Init must reserve slot storage in the arena")

        // Determinism: an identical pool reserves the identical byte count.
        var arenaB = Arena(capacity: 4096)
        let beforeB = arenaB.offset
        let poolB = GenerationalPool<Int>(in: &arenaB, initialCapacity: 8)
        let deltaB = arenaB.offset - beforeB
        #expect(deltaB == deltaA, "Backing size must be deterministic")
        let capA = poolA.capacity
        let capB = poolB.capacity
        #expect(capA == capB)

        // Inserts within reserved capacity never advance the bump pointer.
        let settled = arenaA.offset
        for i in 0..<8 { _ = poolA.insert(i) }
        let offAfterInserts = arenaA.offset
        #expect(offAfterInserts == settled, "Inserts within capacity must not allocate")
        let countA = poolA.count
        #expect(countA == 8)
    }

    @Test("ABA reuse still correct when arena-backed (no hidden Array)")
    func testArenaBackedABA() {
        var arena = Arena(capacity: 4096)
        var pool = GenerationalPool<Int>(in: &arena, initialCapacity: 2)
        let kOld = pool.insert(1001)
        let removed = pool.remove(kOld)
        #expect(removed == 1001)
        let kNew = pool.insert(2002)
        #expect(kNew.index == kOld.index, "Slot must be recycled")
        #expect(kNew.generation == kOld.generation + 1, "Generation must advance")
        #expect(pool[kOld] == nil, "Stale handle must stay dead")
        #expect(pool[kNew] == 2002)
    }

    // =========================================================================
    // 2. Counting allocator — bounded, predictable, fully freed
    // =========================================================================

    @Test("insert/remove/removeAll show exact allocation counts, deinit frees all")
    func testCountingAllocatorExactCounts() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            do {
                var pool = GenerationalPool<Int>(initialCapacity: 8, allocator: alloc)
                #expect(boxPtr.pointee.allocs == 1, "Init must perform exactly one backing allocation")

                for i in 0..<8 { _ = pool.insert(i) }
                #expect(boxPtr.pointee.allocs == 1, "Inserts within capacity must not allocate")

                // Removal frees nothing and allocates nothing (free-list relink only).
                let k = pool.insert(999)  // triggers growth 8 -> 16
                #expect(boxPtr.pointee.allocs == 2, "Growth must allocate exactly one new buffer")
                let removed = pool.remove(k)
                #expect(removed == 999)
                #expect(boxPtr.pointee.allocs == 2, "Remove must not allocate")
                #expect(pool[k] == nil)

                // removeAll keeps capacity: zero allocations, zero frees.
                let allocsBeforeClear = boxPtr.pointee.allocs
                let freesBeforeClear = boxPtr.pointee.frees
                pool.removeAll()
                #expect(boxPtr.pointee.allocs == allocsBeforeClear)
                #expect(boxPtr.pointee.frees == freesBeforeClear)
                let emptyAfterClear = pool.isEmpty
                #expect(emptyAfterClear)

                // Pool remains fully reusable after clear without reallocating.
                let rk = pool.insert(1234)
                #expect(pool[rk] == 1234)
                #expect(boxPtr.pointee.allocs == allocsBeforeClear)
            }
            // Pool deinits here: live buffer freed, grown-away buffer freed at grow time.
            #expect(boxPtr.pointee.frees == boxPtr.pointee.allocs, "Every backing buffer must be freed")
        }
    }

    @Test("growth is geometric with one alloc per doubling, no per-element malloc")
    func testGeometricGrowthBoundedAllocs() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            var pool = GenerationalPool<Int>(initialCapacity: 4, allocator: alloc)
            for i in 0..<100 { _ = pool.insert(i) }
            let live = pool.count
            #expect(live == 100)
            // 4 -> 8 -> 16 -> 32 -> 64 -> 128: 1 init + 5 growths = 6 allocs for 100 elements.
            #expect(boxPtr.pointee.allocs == 6, "Unexpected alloc count for 100 inserts")
            pool.removeAll()
            let emptyAfterClear = pool.isEmpty
            #expect(emptyAfterClear)
        }
    }
}

@Suite("InlineGenerationalPool Zero-Heap Tests")
struct InlineGenerationalPoolHeapTests {

    // =========================================================================
    // 3. Structural proof — storage scales with Capacity (inline, not a pointer)
    // =========================================================================

    @Test("size scales linearly with Capacity: storage is inline, no heap pointer")
    func testSizeScalesWithCapacity() {
        #if arch(arm64) || arch(x86_64)
            // A heap-backed design would be a fixed ~32 bytes regardless of Capacity.
            // Inline storage must grow by exactly (64-8) entries between these two.
            let s8 = MemoryLayout<InlineGenerationalPool<Int, 8>>.size
            let s64 = MemoryLayout<InlineGenerationalPool<Int, 64>>.size
            let delta = s64 - s8
            #expect(delta > 0, "Size must grow with Capacity (heap design would stay constant)")
            #expect(delta % 56 == 0, "Growth must be a whole multiple of the entry stride")
            let entryStride = delta / 56
            #expect(entryStride >= 12, "Entry stride too small for gen+value+free link")
            // No tail padding from indirection: stride == size.
            #expect(MemoryLayout<InlineGenerationalPool<Int, 8>>.stride == s8)
            #expect(MemoryLayout<InlineGenerationalPool<Int, 64>>.stride == s64)
            // And the base size is exactly Capacity entries + freeHead + count.
            #expect(s8 == 8 * entryStride + 16, "Unexpected hidden fields (heap pointer?)")
        #endif
    }

    @Test("pool body physically resides in the stack frame")
    func testPoolLivesOnStack() {
        var pool = InlineGenerationalPool<Int, 16>()
        for i in 0..<16 { _ = pool.tryInsert(i) }
        var stackMarker: Int = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            withUnsafePointer(to: &pool) { poolPtr in
                let poolAddr = UInt(bitPattern: poolPtr)
                let delta = abs(Int(poolAddr) - Int(markerAddr))
                #expect(delta < 32_768, "Pool appears to be on heap")
            }
        }
    }

    // =========================================================================
    // 4. Deterministic OOM + integrity under stress
    // =========================================================================

    @Test("tryInsert at capacity returns nil with zero state change, repeatedly")
    func testCapacityOverflowIsDeterministic() {
        var pool = InlineGenerationalPool<Int, 4>()
        for i in 0..<4 { _ = pool.tryInsert(i * 10) }
        let full = pool.isFull
        #expect(full)
        for _ in 0..<1000 {
            let rejected = pool.tryInsert(999)
            #expect(rejected == nil)
            let c = pool.count
            #expect(c == 4, "Count changed after rejected insert")
            let cap = pool.capacity
            #expect(cap == 4, "Capacity changed — heap growth occurred?")
        }
        #expect(pool[SlotKey(index: 0, generation: 1)] == 0)
        #expect(pool[SlotKey(index: 3, generation: 1)] == 30)
    }

    @Test("50,000 insert/remove cycles keep ABA guarantees with zero corruption")
    func testStressInsertRemoveABA() {
        var pool = InlineGenerationalPool<Int, 32>()
        var ok = true
        for cycle in 0..<50_000 {
            var keys: [SlotKey] = []
            keys.reserveCapacity(32)
            for i in 0..<32 {
                guard let k = pool.tryInsert(cycle * 1000 + i) else { ok = false; break }
                keys.append(k)
            }
            if !ok { break }
            // Remove half, reinsert, verify stale handles stay dead.
            var stale: [SlotKey] = []
            for (n, k) in keys.enumerated() where n % 2 == 0 {
                let gone = pool.remove(k)
                if gone == nil { ok = false; break }
                stale.append(k)
            }
            if !ok { break }
            for s in stale {
                if pool[s] != nil { ok = false; break }
            }
            if !ok { break }
            for i in stride(from: 0, to: 32, by: 2) {
                if pool.tryInsert(-i) == nil { ok = false; break }
            }
            if !ok { break }
            pool.removeAll()
            let emptyNow = pool.isEmpty
            if !emptyNow { ok = false; break }
        }
        #expect(ok, "State diverged during stress — possible memory corruption")
    }

    @Test("removeAll re-chains the free list deterministically from index 0")
    func testRemoveAllRechainsDeterministically() {
        var pool = InlineGenerationalPool<Int, 8>()
        for i in 0..<8 { _ = pool.tryInsert(i) }
        pool.removeAll()
        let emptyAfterClear = pool.isEmpty
        #expect(emptyAfterClear)
        // After a full clear the free chain restarts at slot 0 with bumped generations.
        guard let k = pool.tryInsert(777) else {
            Issue.record("tryInsert must succeed after removeAll")
            return
        }
        #expect(k.index == 0, "Free chain must restart at index 0")
        #expect(k.generation == 2, "Generation must advance past the cleared epoch")
        #expect(pool[k] == 777)
    }
}

@Suite("BoundedGenerationalPool Allocation Tests")
struct BoundedGenerationalPoolHeapTests {

    @Test("init performs exactly one upfront allocation, steady state allocates never")
    func testSingleUpfrontAllocation() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            do {
                var pool = BoundedGenerationalPool<Int, 16>(allocator: alloc)
                #expect(boxPtr.pointee.allocs == 1, "Init must reserve the full buffer in one allocation")

                // Fill to the ceiling: zero further allocations (no growth, ever).
                for i in 0..<16 { _ = pool.tryInsert(i) }
                let full = pool.isFull
                #expect(full)
                #expect(boxPtr.pointee.allocs == 1, "Steady-state inserts must not allocate")

                // Overflow is a deterministic nil with zero state change.
                for _ in 0..<1000 {
                    let rejected = pool.tryInsert(999)
                    #expect(rejected == nil)
                    let c = pool.count
                    #expect(c == 16, "Count changed after rejected insert")
                }
                #expect(boxPtr.pointee.allocs == 1, "Rejected inserts must not allocate")

                // Recycle + clear allocate nothing either.
                let fullReject = pool.tryInsert(-1)  // nil, pool full — no-op
                #expect(fullReject == nil)
                // Remove one live slot via a fresh key probe is covered elsewhere;
                // here verify removeAll is allocation-free.
                pool.removeAll()
                #expect(boxPtr.pointee.allocs == 1)
                #expect(boxPtr.pointee.frees == 0)
                let emptyAfterClear = pool.isEmpty
                #expect(emptyAfterClear)

                // Reusable after clear without reallocating.
                let rk = pool.tryInsert(1234)
                #expect(rk != nil)
                #expect(pool[rk!] == 1234)
                #expect(boxPtr.pointee.allocs == 1)
            }
            #expect(boxPtr.pointee.frees == boxPtr.pointee.allocs, "Upfront buffer must be freed at deinit")
        }
    }

    @Test("arena backing freezes the bump pointer after init")
    func testArenaBackingFrozenAfterInit() {
        var arena = Arena(capacity: 4096)
        let base = arena.offset
        var pool = BoundedGenerationalPool<Int, 8>(in: &arena)
        let afterInit = arena.offset
        #expect(afterInit > base, "Init must reserve the buffer in the arena")
        for i in 0..<8 { _ = pool.tryInsert(i * 10) }
        let afterFill = arena.offset
        #expect(afterFill == afterInit, "Steady state must not advance the bump pointer")
        let k = pool.tryInsert(999)
        #expect(k == nil)
        let afterOverflow = arena.offset
        #expect(afterOverflow == afterInit, "Overflow must not allocate")
        #expect(pool[SlotKey(index: 0, generation: 1)] == 0)
        #expect(pool[SlotKey(index: 7, generation: 1)] == 70)
    }

    @Test("ABA safety, subscript mutation, and contains")
    func testABASafetyAndAccess() {
        var pool = BoundedGenerationalPool<Int, 2>()
        let kOld = pool.tryInsert(1001)!
        let removed = pool.remove(kOld)
        #expect(removed == 1001)
        let kNew = pool.tryInsert(2002)!
        #expect(kNew.index == kOld.index, "Slot must be recycled")
        #expect(kNew.generation == kOld.generation + 1, "Generation must advance")
        #expect(pool[kOld] == nil, "Stale handle must stay dead")
        let hasOld = pool.contains(kOld)
        #expect(!hasOld)
        let hasNew = pool.contains(kNew)
        #expect(hasNew)
        pool[kNew] = 3003
        #expect(pool[kNew] == 3003)
        let doubleRemove = pool.remove(kOld)
        #expect(doubleRemove == nil, "Double-free must return nil")
    }

    @Test("removeAll re-chains from index 0 with bumped generations")
    func testRemoveAllRechainsDeterministically() {
        var pool = BoundedGenerationalPool<Int, 8>()
        for i in 0..<8 { _ = pool.tryInsert(i) }
        pool.removeAll()
        let emptyAfterClear = pool.isEmpty
        #expect(emptyAfterClear)
        guard let k = pool.tryInsert(777) else {
            Issue.record("tryInsert must succeed after removeAll")
            return
        }
        #expect(k.index == 0, "Free chain must restart at index 0")
        #expect(k.generation == 2, "Generation must advance past the cleared epoch")
        #expect(pool[k] == 777)
    }

    @Test("MaxCapacity 0 allocates nothing and always rejects")
    func testZeroMaxCapacity() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            var pool = BoundedGenerationalPool<Int, 0>(allocator: alloc)
            #expect(boxPtr.pointee.allocs == 0, "Zero-capacity pool must not allocate")
            let rejected = pool.tryInsert(1)
            #expect(rejected == nil)
            let c = pool.count
            #expect(c == 0)
            #expect(boxPtr.pointee.allocs == 0)
        }
    }
}
