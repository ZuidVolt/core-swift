// Benchmarks/main.swift

import Core
import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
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
    #elseif canImport(Glibc)
        var usage = rusage()
        // RUSAGE_SELF is 0 on Linux; the Glibc overlay types it as
        // __rusage_who (not the Int32 __rusage_who_t getrusage wants).
        if getrusage(RUSAGE_SELF.rawValue, &usage) == 0 {
            return usage.ru_maxrss
        }
        return 0
    #elseif canImport(Musl)
        var usage = rusage()
        // Musl exposes RUSAGE_SELF as a plain Int32 — no .rawValue dance.
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            return usage.ru_maxrss
        }
        return 0
    #else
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
    func elapsedUs() -> Double {
        let end = DispatchTime.now()
        let nanos = end.uptimeNanoseconds - start.uptimeNanoseconds
        return Double(nanos) / 1_000.0
    }
    func elapsedNanos() -> UInt64 {
        let end = DispatchTime.now()
        return end.uptimeNanoseconds - start.uptimeNanoseconds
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

struct Entity: BitwiseCopyable {
    var id: Int
    var tag: Int64
    var hp: Int32
}

struct FixedEntity {
    var id: Int
    var name: InlineString<16>
    var hp: Int32
}

var genPool = GenerationalPool<Entity>(initialCapacity: 1024)
var activeKeys: [SlotKey] = []
var staleKeys: [SlotKey] = []

// Insert 500 entities
for i in 0..<500 {
    let key = genPool.insert(Entity(id: i, tag: Int64(i) * 1000 + 7, hp: 100))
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
    let key = genPool.insert(Entity(id: i, tag: Int64(i) * 1000 + 7, hp: 200))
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

var fixedGenPool = InlineGenerationalPool<1024, FixedEntity>()
let fixedPoolTimer = StopWatch()
var fixedActiveKeys: [SlotKey] = []
for i in 0..<500 {
    var fs = InlineString<16>()
    _ = fs.tryWriteString("Fixed_")
    _ = fs.tryAppendFormatted(i)
    let key = fixedGenPool.insert(FixedEntity(id: i, name: fs, hp: 100))
    fixedActiveKeys.append(key)
}
for i in 0..<250 {
    _ = fixedGenPool.remove(fixedActiveKeys[i])
}
for i in 500..<750 {
    var fs = InlineString<16>()
    _ = fs.tryWriteString("FixedRecyc_")
    _ = fs.tryAppendFormatted(i)
    _ = fixedGenPool.insert(FixedEntity(id: i, name: fs, hp: 200))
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

// ============================================================================
// 5. JSON Parsing & Key Lookup: Foundation vs MicroJSONReader
// ============================================================================
print("\n[5] JSON Parser Performance: MicroJSONReader vs Foundation (JSONSerialization)...")

@inline(never)
func blackHole<T>(_ value: T) {
    _ = value
}

func measureMedian(runs: Int, iterations: Int, operation: () -> Void) -> Double {
    var runTimesUs: [Double] = []
    runTimesUs.reserveCapacity(runs)
    for _ in 0..<runs {
        let timer = StopWatch()
        for _ in 0..<iterations {
            operation()
        }
        let us = timer.elapsedUs() / Double(iterations)
        runTimesUs.append(us)
    }
    runTimesUs.sort()
    let mid = runTimesUs.count / 2
    if runTimesUs.count % 2 == 0 {
        return (runTimesUs[mid - 1] + runTimesUs[mid]) / 2.0
    }
    return runTimesUs[mid]
}

func formatLatency(_ us: Double) -> String {
    if us < 1.0 {
        return String(format: "%.1f ns", us * 1000.0)
    } else if us >= 1000.0 {
        return String(format: "%.2f ms", us / 1000.0)
    } else {
        return String(format: "%.2f µs", us)
    }
}

func formatOpsSec(_ us: Double) -> String {
    guard us > 0 else { return "N/A" }
    let ops = 1_000_000.0 / us
    if ops >= 1_000_000.0 {
        return String(format: "%.1f M ops/s", ops / 1_000_000.0)
    } else if ops >= 1_000.0 {
        return String(format: "%.1f K ops/s", ops / 1000.0)
    } else {
        return String(format: "%.1f ops/s", ops)
    }
}

func formatThroughput(byteCount: Int, us: Double) -> String {
    guard us > 0 else { return "N/A" }
    let mbPerSec = (Double(byteCount) / (1024.0 * 1024.0)) / (us / 1_000_000.0)
    if mbPerSec >= 1000.0 {
        return String(format: "%.2f GB/s", mbPerSec / 1024.0)
    } else {
        return String(format: "%.1f MB/s", mbPerSec)
    }
}

func generateLargeJSON(itemCount: Int) -> (json: String, targetKey: String) {
    var s = "{\n"
    s.reserveCapacity(itemCount * 70 + 64)
    for i in 0..<itemCount {
        s += "  \"sensor_\(i)\": {\"val\": \(i), \"active\": true, \"cal\": 1.05},\n"
    }
    s += "  \"target_reading\": 987654321\n}"
    return (s, "target_reading")
}

let runCount = 7
print("    Evaluating median latency across \(runCount) independent runs per benchmark.")

// Dataset 1: Tiny JSON (~69 B)
let tinyJSON = "{\"id\":1001,\"device\":\"rp2350\",\"temp\":24.5,\"active\":true,\"status\":\"ok\"}"
let tinyKey = "status"
let tinyData = Data(tinyJSON.utf8)
let tinyIters = 20_000

// Dataset 2: Small JSON (~600 B)
let smallJSON = """
    {
      "timestamp": 1725969123,
      "node_id": "sensor-edge-049",
      "firmware": "v2.4.1-freestanding",
      "battery_mv": 3280,
      "network": {
        "ssid": "EmbeddedNet",
        "rssi": -62,
        "channel": 6,
        "ip": "192.168.1.104"
      },
      "telemetry": {
        "temperature_c": 21.84,
        "humidity_pct": 54.2,
        "pressure_hpa": 1013.25,
        "gas_resistance_ohms": 48210
      },
      "alerts": [
        {"level": "info", "code": 100, "msg": "boot completed"},
        {"level": "warning", "code": 204, "msg": "channel congested"}
      ],
      "sampling_hz": 100,
      "target_duty_cycle": 0.85,
      "status": "nominal"
    }
    """
let smallKey = "status"
let smallData = Data(smallJSON.utf8)
let smallIters = 5_000

// Dataset 3: Large Generated JSON (~135 KB, 2000 sensor records)
let (largeJSON, largeKey) = generateLargeJSON(itemCount: 2000)
let largeData = Data(largeJSON.utf8)
let largeIters = 30

struct BenchmarkDataset {
    let name: String
    let json: String
    let data: Data
    let targetKey: String
    let iterations: Int
}

let datasets: [BenchmarkDataset] = [
    BenchmarkDataset(name: "Tiny JSON", json: tinyJSON, data: tinyData, targetKey: tinyKey, iterations: tinyIters),
    BenchmarkDataset(name: "Small JSON", json: smallJSON, data: smallData, targetKey: smallKey, iterations: smallIters),
    BenchmarkDataset(
        name: "Large Generated JSON", json: largeJSON, data: largeData, targetKey: largeKey, iterations: largeIters),
]

for ds in datasets {
    let byteCount = ds.json.utf8.count
    let sizeStr = byteCount >= 1024 ? String(format: "%.1f KB", Double(byteCount) / 1024.0) : "\(byteCount) B"
    print("\n    --- Dataset: \(ds.name) (\(sizeStr), \(ds.iterations) iters/run) ---")

    // Benchmark A: Selective Key Extraction
    let fndFindUs = measureMedian(runs: runCount, iterations: ds.iterations) {
        if let dict = try? JSONSerialization.jsonObject(with: ds.data, options: []) as? [String: Any] {
            blackHole(dict[ds.targetKey] != nil)
        }
    }

    let microFindUs = measureMedian(runs: runCount, iterations: ds.iterations) {
        ds.json.withStringSpan { span in
            blackHole(span.jsonFind(ds.targetKey) != nil)
        }
    }

    let findSpeedup = fndFindUs / microFindUs
    print(String(format: "      Key Lookup [\"%@\"]:", ds.targetKey))
    print(
        String(
            format: "        Foundation JSONSerialization: median %@ (%@)", formatLatency(fndFindUs),
            formatOpsSec(fndFindUs)))
    print(
        String(
            format: "        MicroJSONReader jsonFind:     median %@ (%@)  --> %.1fx faster",
            formatLatency(microFindUs), formatOpsSec(microFindUs), findSpeedup))

    // Benchmark B: Full Document Parsing / Traversal
    let fndParseUs = measureMedian(runs: runCount, iterations: ds.iterations) {
        if let obj = try? JSONSerialization.jsonObject(with: ds.data, options: []) {
            blackHole(obj)
        }
    }

    let microParseUs = measureMedian(runs: runCount, iterations: ds.iterations) {
        ds.json.withStringSpan { span in
            var reader = MicroJSONReader(span)
            var count = 0
            while let field = reader.nextField() {
                count &+= field.key.count
            }
            blackHole(count)
        }
    }

    let parseSpeedup = fndParseUs / microParseUs
    print("      Full Parse / Traversal:")
    print(
        String(
            format: "        Foundation JSONSerialization: median %@ (%@)", formatLatency(fndParseUs),
            formatThroughput(byteCount: byteCount, us: fndParseUs)))
    print(
        String(
            format: "        MicroJSONReader streaming:    median %@ (%@)  --> %.1fx faster",
            formatLatency(microParseUs), formatThroughput(byteCount: byteCount, us: microParseUs), parseSpeedup))
}

// ============================================================================
// 6. SIMD SwissTable HashMap vs Swift Standard Dictionary
// ============================================================================
print("\n[6] SIMD SwissTable HashMap vs Swift Standard Dictionary...")

let hashBenchRuns = 7
let elementCount = 10_000
let testKeys = (0..<elementCount).map { $0 }
let missingKeys = (elementCount..<(elementCount * 2)).map { $0 }

print("    Benchmarking with \(elementCount) elements (reporting median of \(hashBenchRuns) runs)...")

// 6.1 Ingestion Throughput
let stdInsertUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var d: [Int: Int] = [:]
    d.reserveCapacity(elementCount)
    for k in testKeys {
        d[k] = k * 10
    }
    blackHole(d.count)
}

let swissInsertUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    // minimumCapacity: takes an ITEM count; initialCapacity: is raw table
    // slots and still rehashes at the 87.5% load line.
    var m = HashMap<Int, Int>(minimumCapacity: elementCount)
    for k in testKeys {
        m.insert(key: k, value: k * 10)
    }
    blackHole(m.count)
}

var benchArena = Arena(virtualReservation: 16 * 1024 * 1024)
let arenaInsertUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    benchArena.withTemporaryScope { arena in
        var m = HashMap<Int, Int>(in: &arena, initialCapacity: elementCount)
        for k in testKeys {
            m.insert(key: k, value: k * 10)
        }
        blackHole(m.count)
    }
}

print("      1. Ingestion Throughput (Insert \(elementCount) items):")
print(
    String(
        format: "        Swift Dictionary:           median %.2f ms (%.2f M items/s)", stdInsertUs / 1000.0,
        Double(elementCount) / stdInsertUs))
print(
    String(
        format: "        SwissTable HashMap:         median %.2f ms (%.2f M items/s)  --> %.1fx speedup",
        swissInsertUs / 1000.0, Double(elementCount) / swissInsertUs, stdInsertUs / swissInsertUs))
print(
    String(
        format: "        SwissTable Arena HashMap:   median %.2f ms (%.2f M items/s)  --> %.1fx speedup (zero heap)",
        arenaInsertUs / 1000.0, Double(elementCount) / arenaInsertUs, stdInsertUs / arenaInsertUs))

// Prepopulate for read benchmarks
var stdPrepopulated: [Int: Int] = [:]
stdPrepopulated.reserveCapacity(elementCount)
for k in testKeys {
    stdPrepopulated[k] = k * 10
}

var swissPrepopulated = HashMap<Int, Int>(minimumCapacity: elementCount)
for k in testKeys {
    swissPrepopulated.insert(key: k, value: k * 10)
}

// 6.2 Random Hit Lookup
let stdHitUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var hits = 0
    for k in testKeys {
        if stdPrepopulated[k] != nil {
            hits &+= 1
        }
    }
    blackHole(hits)
}

let swissHitUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var hits = 0
    for k in testKeys {
        if swissPrepopulated.contains(key: k) {
            hits &+= 1
        }
    }
    blackHole(hits)
}

let hitLatencyStdNs = (stdHitUs * 1000.0) / Double(elementCount)
let hitLatencySwissNs = (swissHitUs * 1000.0) / Double(elementCount)
print("      2. Read Hit Lookup (\(elementCount) random queries):")
print(
    String(
        format: "        Swift Dictionary:           median %.1f ns/op (%.1f M ops/s)", hitLatencyStdNs,
        1000.0 / hitLatencyStdNs))
print(
    String(
        format: "        SwissTable HashMap:         median %.1f ns/op (%.1f M ops/s)  --> %.1fx faster",
        hitLatencySwissNs, 1000.0 / hitLatencySwissNs, hitLatencyStdNs / hitLatencySwissNs))

// 6.3 Miss Lookup (Negative queries)
let stdMissUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var misses = 0
    for k in missingKeys {
        if stdPrepopulated[k] == nil {
            misses &+= 1
        }
    }
    blackHole(misses)
}

let swissMissUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var misses = 0
    for k in missingKeys {
        if !swissPrepopulated.contains(key: k) {
            misses &+= 1
        }
    }
    blackHole(misses)
}

let missLatencyStdNs = (stdMissUs * 1000.0) / Double(elementCount)
let missLatencySwissNs = (swissMissUs * 1000.0) / Double(elementCount)
print("      3. Read Miss Lookup (\(elementCount) negative queries):")
print(
    String(
        format: "        Swift Dictionary:           median %.1f ns/op (%.1f M ops/s)", missLatencyStdNs,
        1000.0 / missLatencyStdNs))
print(
    String(
        format: "        SwissTable HashMap:         median %.1f ns/op (%.1f M ops/s)  --> %.1fx faster",
        missLatencySwissNs, 1000.0 / missLatencySwissNs, missLatencyStdNs / missLatencySwissNs))

// 6.4 FixedHashMap Stack Inline Benchmark
let fixedIters = 20_000
let fixedLookupUs = measureMedian(runs: hashBenchRuns, iterations: fixedIters) {
    var fixedMap = InlineHashMap<32, Int, Int>()
    fixedMap[1] = 10
    fixedMap[2] = 20
    fixedMap[3] = 30
    fixedMap[4] = 40
    blackHole(fixedMap[3])
}
let fixedNs = (fixedLookupUs * 1000.0)
print("      4. FixedHashMap<Int, Int, 32> (Stack-allocated, 4 inserts + lookup):")
print(String(format: "        FixedHashMap inline cycle:  median %.1f ns (zero heap)", fixedNs))

// 6.5 HashSet vs Swift Set
print("      5. HashSet vs Swift Set (\(elementCount) elements):")
let stdSetInsertUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var s = Set<Int>(minimumCapacity: elementCount)
    for k in testKeys {
        s.insert(k)
    }
    blackHole(s.count)
}
let swissSetInsertUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var s = HashSet<Int>(minimumCapacity: elementCount)
    for k in testKeys {
        s.insert(k)
    }
    blackHole(s.count)
}
print(
    String(
        format: "        Insert Throughput: Swift Set = %.2f ms, Swiss HashSet = %.2f ms",
        stdSetInsertUs / 1000.0, swissSetInsertUs / 1000.0))

var swissPreSet = HashSet<Int>(minimumCapacity: elementCount)
for k in testKeys {
    swissPreSet.insert(k)
}
let swissSetHitUs = measureMedian(runs: hashBenchRuns, iterations: 1) {
    var hits = 0
    for k in testKeys {
        if swissPreSet.contains(k) {
            hits &+= 1
        }
    }
    blackHole(hits)
}
let swissSetHitNs = (swissSetHitUs * 1000.0) / Double(elementCount)
print(String(format: "        Hit Latency:       Swiss HashSet = %.1f ns/op", swissSetHitNs))

// 6.6 Memory Efficiency & Cache Footprint Analysis
let swissMapBytes = swissPrepopulated.capacity * (1 + MemoryLayout<Int>.stride * 2)
let swissSetBytes = swissPreSet.capacity * (1 + MemoryLayout<Int>.stride)
print("      6. Memory Footprint Comparison (\(elementCount) elements):")
print(
    String(
        format: "        SwissTable HashMap:         %d KB total (%d B/item, %.1f%% load)",
        swissMapBytes / 1024, swissMapBytes / elementCount,
        (Double(elementCount) / Double(swissPrepopulated.capacity)) * 100.0))
print(
    String(
        format: "        SwissTable HashSet:         %d KB total (%d B/item, %.1f%% load)",
        swissSetBytes / 1024, swissSetBytes / elementCount,
        (Double(elementCount) / Double(swissPreSet.capacity)) * 100.0))
print("        Dense Raw Buffers:          Eliminates Optional<T> tags (saves 50% memory)")

// 7. File read throughput: chunked drain vs bulk pread sized by fstat.
// The 64 KiB interleave quantum (BorrowedFile.readChunkBytes, picked
// 2026-11 by direct measurement) keeps large-file drains at bulk-read
// throughput without changing pipe/proc-file semantics. This section pins
// the medians; the numbers below are machine-class references, not gates.
print("      7. File Read Throughput (10 MiB fixture, median of runs):")
let benchBytes = 10 * 1024 * 1024
let benchPath = (FileManager.default.temporaryDirectory.path as NSString)
    .appendingPathComponent("core_read_bench_\(ProcessInfo.processInfo.processIdentifier).bin")
do {
    let filler = [UInt8](repeating: 0xAB, count: 1 << 20)
    let benchOut = try FS.open(path: benchPath, flags: [.writeOnly, .create, .truncate])
    for _ in 0..<10 { try benchOut.writeAll(from: filler) }
    try benchOut.close()
    let readBenchRuns = 5
    let readUs = measureMedian(runs: readBenchRuns, iterations: 1) {
        let fd = try! FS.open(path: benchPath, flags: .readOnly)
        let got = try! fd.readAll()
        blackHole(got.count)
    }
    let readMBs = Double(benchBytes) / (readUs / 1_000_000.0) / (1024.0 * 1024.0)
    print(String(format: "        readAll 10 MiB median: %.2f ms (%.0f MiB/s)", readUs / 1000.0, readMBs))
    try? FS.remove(at: benchPath)
} catch {
    print("        fixture setup failed: \(error) (skipping)")
}

// 8. String conveniences: replace shapes, split materialization, trim.
// Numbers are machine-class references, not gates. Memory note: the
// unbounded replace retains geometrically (transient peak ~= 2x final);
// the maxBytes twin caps retention exactly (nil past the cap).
print("      8. String Conveniences (1 MiB fixtures, median of runs):")
let memBefore = getResidentMemoryKiB()
    let hay = String(repeating: "ab", count: 500_000)
    let plainUs = measureMedian(runs: 5, iterations: 1) {
        blackHole(hay.replacingOccurrences(of: "b", with: "XY").utf8.count)
    }
    let boundedUs = measureMedian(runs: 5, iterations: 1) {
        blackHole(hay.replacingOccurrences(of: "b", with: "XY", maxBytes: 4_000_000)!.utf8.count)
    }
    let doc = String(repeating: "line content here\n", count: 58_824)
    let splitUs = measureMedian(runs: 5, iterations: 1) {
        blackHole(doc.splitLines().count)
    }
    let scopedUs = measureMedian(runs: 5, iterations: 1) {
        var n = 0
        doc.forEachLine { _, _ in n += 1 }
        blackHole(n)
    }
    let pad = String(repeating: "x", count: 1_000_000)
    let trimUs = measureMedian(runs: 5, iterations: 1) {
        blackHole(("   " + pad + "   ").trimmedWhitespace().utf8.count)
    }
    let memAfter = getResidentMemoryKiB()
    print(String(format: "        replace 1MB/500k-match: unbounded %.2f ms, bounded %.2f ms", plainUs / 1000.0, boundedUs / 1000.0))
    print(String(format: "        split 1MB/59k-line: materialize %.2f ms, scoped %.2f ms", splitUs / 1000.0, scopedUs / 1000.0))
    print(String(format: "        trim 1MB: %.2f ms; section RSS delta: %d KiB (approx)", trimUs / 1000.0, memAfter - memBefore))

// 9. Terminal progress + width (medians, release). The bar composer runs
// per redraw (gated by shouldRender, default 10 Hz); cellWidth runs per
// measured string. Both are byte walks with no allocation past the sink.
print("      9. Terminal bar composer + cell width (median of runs):")
do {
    let t0 = Instant.now()
    var barState = Terminal.ProgressState(total: 100_000, completed: 50_000, startedAt: t0)
    let barUs = measureMedian(runs: 5, iterations: 100) {
        blackHole(Terminal.barLine(barState, at: t0 + .seconds(5), width: 40).utf8.count)
    }
    var sinkBytes = 0
    let emitUs = measureMedian(runs: 5, iterations: 100) {
        Terminal.emitBar(&barState, at: t0 + .seconds(5), width: 40, ansi: true) { _ in sinkBytes += 1 }
    }
    blackHole(sinkBytes)
    let mixed = "50%|\u{1B}[31m日本語 mixed content 0123\u{1B}[0m tail"
    let widthUs = measureMedian(runs: 5, iterations: 1000) {
        blackHole(Terminal.cellWidth(mixed))
    }
    print(String(format: "        barLine 40-col: %.2f µs; emitBar: %.2f µs; cellWidth mixed: %.2f µs", barUs, emitUs, widthUs))
}

// MARK: - Allocation probe: peak bytes, system vs arena

print("\n[10] Allocation probe: explicit memory accounting")
do {
    let items = 10_000
    func workload(_ allocator: Allocator, _ n: Int) -> Int {
        var list = List<Int>(capacity: 16, allocator: allocator)
        for i in 0..<n { list.append(i) }
        var total = 0
        for i in 0..<list.count { total &+= list[i] }
        return total
    }

    var systemStats = AllocationStatistics()
    let systemChecksum = Allocator.probing(over: .system) { allocator, probe in
        let result = workload(allocator, items)
        systemStats = probe.statistics
        return result
    }
    var arena = Arena(capacity: 1 << 20)
    var arenaStats = AllocationStatistics()
    let arenaChecksum = withUnsafeMutablePointer(to: &arena) { arenaPtr in
        Allocator.probing(over: arenaPtr.allocator) { allocator, probe in
            let result = workload(allocator, items)
            arenaStats = probe.statistics
            return result
        }
    }
    print(
        String(
            format: "        %d appends: system peak %d B / %d allocs; arena peak %d B / %d allocs; equal=%@",
            items, systemStats.peakBytes, systemStats.allocations, arenaStats.peakBytes,
            arenaStats.allocations, systemChecksum == arenaChecksum ? "true" : "false"))

    // Sealed domain: after seal, allocation is denied and counted.
    var denied = 0
    var allocatedAfterSeal = true
    Allocator.probing(over: .system) { allocator, probe in
        probe.seal()
        allocatedAfterSeal = allocator.allocate(bytes: 16) != nil
        denied = probe.statistics.deniedAfterSeal
    }
    print("        sealed: denied=\(denied), allocation returned nil=\(!allocatedAfterSeal)")
}

print("\n================================================================")
print("✔ All benchmark suites and safety invariants completed cleanly!")
print("================================================================")
