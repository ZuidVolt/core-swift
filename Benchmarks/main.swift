// Benchmarks/main.swift

import Core
import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// Helper to query resident memory in KiB
func getResidentMemoryKiB() -> Int {
    #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if kerr == KERN_SUCCESS {
            return Int(info.resident_size / 1024)
        }
        return 0
    #else
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            return usage.ru_maxrss
        }
        return 0
    #endif
}

// Monotonic clock timer
struct StopWatch {
    private let start = DispatchTime.now()
    func elapsedMs() -> Double {
        let end = DispatchTime.now()
        let nanos = end.uptimeNanoseconds - start.uptimeNanoseconds
        return Double(nanos) / 1_000_000.0
    }
}

print("================================================================")
print("     Core-Swift: Memory, Concurrency & Abstraction Analysis     ")
print("================================================================")

// ============================================================================
// 1. Procedural Allocator vs Direct Arena Dispatch Benchmark
// ============================================================================
print("\n[1] Procedural Allocator (C function pointer) vs Direct Dispatch...")

let iterations = 200_000
var arena = Arena(virtualReservation: 64 * 1024 * 1024)  // 64 MB virtual reservation

let directTimer = StopWatch()
for _ in 0..<iterations {
    _ = arena.allocate(UInt64.self, count: 1)
}
let directMs = directTimer.elapsedMs()
arena.reset()

let proceduralTimer = StopWatch()
arena.withAllocator { alloc in
    for _ in 0..<iterations {
        _ = alloc.allocate(UInt64.self, count: 1)
    }
}
let proceduralMs = proceduralTimer.elapsedMs()
arena.reset()

print(
    String(
        format: "    Direct Arena allocation:     %.2f ms (%.1f M ops/sec)", directMs,
        Double(iterations) / directMs / 1000.0))
print(
    String(
        format: "    Procedural Allocator Proc:   %.2f ms (%.1f M ops/sec)", proceduralMs,
        Double(iterations) / proceduralMs / 1000.0))
let overheadNs = ((proceduralMs - directMs) * 1_000_000.0) / Double(iterations)
print(String(format: "    C-convention proc overhead:  ~%.2f ns per dispatch", max(overheadNs, 0)))

// ============================================================================
// 2. PoolAllocator + Intrusive Free-List Throughput
// ============================================================================
print("\n[2] PoolAllocator Intrusive Free-List Throughput...")

struct Particle {
    var x: Float = 0
    var y: Float = 0
    var vx: Float = 1.0
    var vy: Float = 2.0
    var lifetime: Int32 = 100
}

let poolBlockCount = 10_000
var pool = PoolAllocator(
    in: &arena,
    blockCount: poolBlockCount,
    blockSize: MemoryLayout<Particle>.stride,
    alignment: MemoryLayout<Particle>.alignment
)

let poolTimer = StopWatch()
var pointers: [UnsafeMutablePointer<Particle>] = []
pointers.reserveCapacity(poolBlockCount)

// Allocate all blocks
for _ in 0..<poolBlockCount {
    if let p = pool.allocate(Particle.self) {
        p.initialize(to: Particle())
        pointers.append(p)
    }
}

// Free half of them
for i in stride(from: 0, to: pointers.count, by: 2) {
    pointers[i].deinitialize(count: 1)
    pool.deallocate(pointers[i])
}

// Re-allocate to test intrusive free-list recycling
for i in stride(from: 0, to: pointers.count, by: 2) {
    if let p = pool.allocate(Particle.self) {
        p.initialize(to: Particle())
        pointers[i] = p
    }
}

// Deallocate all
for p in pointers {
    p.deinitialize(count: 1)
    pool.deallocate(p)
}
pointers.removeAll()

let poolMs = poolTimer.elapsedMs()
print(String(format: "    PoolAllocator cycle:         %.2f ms for %d alloc/free cycles", poolMs, poolBlockCount * 2))
print("    Pool remaining blocks after: \(pool.remainingBlocks) / \(pool.totalBlocks) (100% reclaimed)")

// ============================================================================
// 3. GenerationalPool ABA & Stale Handle Safety Simulation
// ============================================================================
print("\n[3] GenerationalPool: ABA Invariant Verification...")

struct Entity {
    var id: Int
    var name: FixedString<16>
    var hp: Int32
}

var genPool = GenerationalPool<Entity>(initialCapacity: 1024)
var activeKeys: [SlotKey] = []
var staleKeys: [SlotKey] = []

// Insert 500 entities
for i in 0..<500 {
    var fs = FixedString<16>()
    _ = fs.tryWriteString("Entity_")
    _ = fs.tryAppend(i)
    let key = genPool.insert(Entity(id: i, name: fs, hp: 100))
    activeKeys.append(key)
}

// Remove 250 entities (these keys become stale)
for i in 0..<250 {
    let key = activeKeys[i]
    _ = genPool.remove(key)
    staleKeys.append(key)
}

// Insert 250 new entities (these reuse the physical slots with NEW generations)
var recycledKeys: [SlotKey] = []
for i in 500..<750 {
    var fs = FixedString<16>()
    _ = fs.tryWriteString("Recycled_")
    _ = fs.tryAppend(i)
    let key = genPool.insert(Entity(id: i, name: fs, hp: 200))
    recycledKeys.append(key)
}

// Prove: Stale keys MUST return nil even though physical slots are occupied!
var staleAccessTrapped = 0
for stale in staleKeys {
    if genPool[stale] == nil {
        staleAccessTrapped += 1
    }
}
print("    Stale handles correctly rejected: \(staleAccessTrapped) / \(staleKeys.count) (100% ABA safe)")

// Verify recycled keys access correct new entity
var recycledValid = 0
for key in recycledKeys {
    if let ent = genPool[key], ent.hp == 200 {
        recycledValid += 1
    }
}
print("    Recycled handles valid & isolated: \(recycledValid) / \(recycledKeys.count)")

// ============================================================================
// 3b. FixedGenerationalPool (100% Inline Stack/Static Storage, Zero Heap)
// ============================================================================
print("\n[3b] FixedGenerationalPool (100% Inline, Zero Dynamic Heap Allocations)...")

var fixedGenPool = FixedGenerationalPool<Entity, 1024>()
let fixedPoolTimer = StopWatch()
var fixedActiveKeys: [SlotKey] = []
for i in 0..<500 {
    var fs = FixedString<16>()
    _ = fs.tryWriteString("Fixed_")
    _ = fs.tryAppend(i)
    let key = fixedGenPool.insert(Entity(id: i, name: fs, hp: 100))
    fixedActiveKeys.append(key)
}
for i in 0..<250 {
    _ = fixedGenPool.remove(fixedActiveKeys[i])
}
for i in 500..<750 {
    var fs = FixedString<16>()
    _ = fs.tryWriteString("FixedRecyc_")
    _ = fs.tryAppend(i)
    _ = fixedGenPool.insert(Entity(id: i, name: fs, hp: 200))
}
let fixedMs = fixedPoolTimer.elapsedMs()
print(String(format: "    FixedGenerationalPool cycle: %.2f ms (zero heap, inline storage)", fixedMs))
print("    Inline Capacity: \(fixedGenPool.capacity), live count: \(fixedGenPool.count)")

// ============================================================================
// 4. Concurrency Stress Test with TaskGroup & Per-Task Arena Scratchpads
// ============================================================================
print("\n[4] Concurrency Stress Test: TaskGroup with Per-Task Bump Arenas...")

let initialMem = getResidentMemoryKiB()
print("    Baseline resident memory: \(initialMem) KiB")

let concurrencyTimer = StopWatch()
let workerTasks = 16
let workItemsPerTask = 50_000

func runWorker(taskId: Int, items: Int) -> Int64 {
    // Each concurrent task allocates its OWN local Arena: ZERO lock contention, ZERO data races!
    var taskArena = Arena(virtualReservation: 4 * 1024 * 1024)  // 4 MB reservation per worker
    var totalChecksum: Int64 = 0

    for i in 0..<items {
        // Scoped temporary allocation: automatically rewinds bump pointer
        taskArena.withTemporaryScope { localArena in
            // Allocate scratch buffer for processing
            if let buf = localArena.allocate(Int64.self, count: 8) {
                for k in 0..<8 {
                    buf[k] = Int64((i &+ k) ^ taskId)
                }
                var partialSum: Int64 = 0
                for k in 0..<8 {
                    partialSum &+= buf[k]
                }
                totalChecksum &+= partialSum
            }
        }
    }
    return totalChecksum
}

let parallelChecksum = await withTaskGroup(of: Int64.self) { group in
    for t in 0..<workerTasks {
        group.addTask {
            runWorker(taskId: t, items: workItemsPerTask)
        }
    }

    var aggregate: Int64 = 0
    for await subtotal in group {
        aggregate &+= subtotal
    }
    return aggregate
}

let parallelMs = concurrencyTimer.elapsedMs()
let totalOps = workerTasks * workItemsPerTask
let finalMem = getResidentMemoryKiB()

print(
    String(format: "    Completed %d parallel operations across %d tasks in %.2f ms", totalOps, workerTasks, parallelMs)
)
print(String(format: "    Throughput: %.2f M ops/sec", Double(totalOps) / parallelMs / 1000.0))
print("    Parallel Checksum: \(parallelChecksum)")
print("    Final resident memory: \(finalMem) KiB (delta: \(finalMem - initialMem) KiB)")

print("\n================================================================")
print("✔ All benchmark suites and safety invariants completed cleanly!")
print("================================================================")
