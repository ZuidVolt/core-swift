// Allocation accounting under concurrency: every test ends with exact
// operation AND byte totals. Task-local meters need no synchronization;
// the shared meter proves Mutex-guarded accounting is lossless. Sustained
// rounds plus a fuzzed invariant property pin the behavior under stress.

import Core
import PropertyBased
import Synchronization
import Testing

@Suite("Concurrent Allocation Accounting Tests")
struct ConcurrentAllocationTests {

    @Test("Task-local metered allocators stay exact under concurrency")
    func testTaskLocalMeteredAllocation() async {
        struct TaskResult: Sendable {
            let checksum: Int64
            let allocs: Int
            let frees: Int
        }

        let tasks = 8
        let items = 1_000
        // capacity 4 → 8 → … → 1024: 1 init + 8 growths = 9 allocs; 8 grown-away + 1 deinit = 9 frees.
        let expectedAllocs = 9

        await withTaskGroup(of: TaskResult.self) { group in
            for t in 0..<tasks {
                group.addTask {
                    var box = CountBox()
                    var checksum: Int64 = 0
                    var allocs = 0
                    var frees = 0
                    withUnsafeMutablePointer(to: &box) { boxPtr in
                        let alloc = Allocator(
                            proc: countingAllocProc,
                            context: UnsafeMutableRawPointer(boxPtr)
                        )
                        do {
                            var list = List<Int>(capacity: 4, allocator: alloc)
                            for i in 0..<items {
                                list.append(i ^ t)
                            }
                            for i in 0..<items {
                                checksum &+= Int64(list[i])
                            }
                        }
                        // List deinits at scope exit above: live buffer freed.
                        allocs = boxPtr.pointee.allocs
                        frees = boxPtr.pointee.frees
                    }
                    return TaskResult(checksum: checksum, allocs: allocs, frees: frees)
                }
            }

            var totalChecksum: Int64 = 0
            var taskCount = 0
            for await result in group {
                #expect(result.allocs == expectedAllocs, "Per-task allocs diverged from geometric formula")
                #expect(result.frees == result.allocs, "Every backing buffer must be freed")
                totalChecksum &+= result.checksum
                taskCount += 1
            }
            #expect(taskCount == tasks)

            var expected: Int64 = 0
            for t in 0..<tasks {
                for i in 0..<items {
                    expected &+= Int64(i ^ t)
                }
            }
            #expect(totalChecksum == expected, "Concurrent checksums diverged from serial reference")
        }
    }

    @Test("Shared Mutex-guarded meter is lossless under concurrency")
    func testSharedMeteredAllocation() async {
        final class SharedMeter: Sendable {
            let state = Mutex(CountBox())
        }
        let meter = SharedMeter()

        struct SharedBox {
            var meter: Unmanaged<SharedMeter>
        }
        // Explicit box storage: withUnsafeMutablePointer cannot span await.
        // The holder outlives the group (defer-guaranteed), and structured
        // concurrency joins every child before we return — so sharing the raw
        // context pointer across tasks is sound; the @unchecked wrapper below
        // documents exactly that reasoning.
        struct SharedMeterAlloc: @unchecked Sendable {
            let proc: Allocator.Proc
            let context: UnsafeMutableRawPointer
            func allocator() -> Allocator {
                Allocator(proc: proc, context: context)
            }
        }
        let holderPtr = UnsafeMutablePointer<SharedBox>.allocate(capacity: 1)
        holderPtr.initialize(to: SharedBox(meter: .passUnretained(meter)))
        defer {
            holderPtr.deinitialize(count: 1)
            holderPtr.deallocate()
        }

        let proc: Allocator.Proc = { context, mode, size, alignment, oldPtr, oldSize in
            guard let context else { return nil }
            let holder = context.assumingMemoryBound(to: SharedBox.self)
            let meter = holder.pointee.meter.takeUnretainedValue()
            switch mode {
            case AllocatorMode.alloc.rawValue:
                guard size > 0 else { return nil }
                meter.state.withLock {
                    $0.allocs += 1
                    $0.bytesAllocated += size
                }
                return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
            case AllocatorMode.free.rawValue:
                if let ptr = oldPtr {
                    meter.state.withLock {
                        $0.frees += 1
                        $0.bytesFreed += oldSize
                    }
                    ptr.deallocate()
                }
                return nil
            default:
                return nil
            }
        }
        let shared = SharedMeterAlloc(proc: proc, context: UnsafeMutableRawPointer(holderPtr))

        let tasks = 4
        let items = 500

        await withTaskGroup(of: Int64.self) { group in
            for t in 0..<tasks {
                group.addTask {
                    var list = List<Int>(capacity: 4, allocator: shared.allocator())
                    for i in 0..<items {
                        list.append(i ^ t)
                    }
                    var checksum: Int64 = 0
                    for i in 0..<items {
                        checksum &+= Int64(list[i])
                    }
                    return checksum
                }
            }
            var total: Int64 = 0
            for await partial in group {
                total &+= partial
            }
            var expected: Int64 = 0
            for t in 0..<tasks {
                for i in 0..<items {
                    expected &+= Int64(i ^ t)
                }
            }
            #expect(total == expected)
        }

        let counts = meter.state.withLock { $0 }
        // capacity 4 → 8 → … → 512: 1 init + 7 growths = 8 allocs per task; frees match.
        #expect(counts.allocs == tasks * 8, "Shared meter lost allocations: \(counts.allocs)")
        #expect(counts.frees == counts.allocs, "Shared meter lost frees")
        // print("Shared meter: allocs=\(counts.allocs) frees=\(counts.frees) across \(tasks) tasks")
    }

    @Test("Fuzzed shapes preserve frees == allocs, byte balance, and checksums")
    func testAllocationInvariantsProperty() async {
        struct TaskResult: Sendable {
            let allocs: Int
            let frees: Int
            let bytesAllocated: Int
            let bytesFreed: Int
            let capacity: Int
            let checksum: Int64
        }

        let tasksGen = Gen.int(in: 1...6)
        let itemsGen = Gen.int(in: 0...1500)
        let capacityGen = Gen.int(in: 0...64)

        await propertyCheck(input: tasksGen, itemsGen, capacityGen) { tasks, items, capacity in
            await withTaskGroup(of: TaskResult.self) { group in
                for t in 0..<tasks {
                    group.addTask {
                        var box = CountBox()
                        var checksum: Int64 = 0
                        var result = TaskResult(
                            allocs: 0, frees: 0, bytesAllocated: 0,
                            bytesFreed: 0, capacity: 0, checksum: 0
                        )
                        withUnsafeMutablePointer(to: &box) { boxPtr in
                            let alloc = Allocator(
                                proc: countingAllocProc,
                                context: UnsafeMutableRawPointer(boxPtr)
                            )
                            var liveCapacity = 0
                            do {
                                var list = List<Int>(capacity: capacity, allocator: alloc)
                                for i in 0..<items {
                                    list.append(i ^ t)
                                }
                                for i in 0..<items {
                                    checksum &+= Int64(list[i])
                                }
                                liveCapacity = list.capacity
                            }
                            result = TaskResult(
                                allocs: boxPtr.pointee.allocs,
                                frees: boxPtr.pointee.frees,
                                bytesAllocated: boxPtr.pointee.bytesAllocated,
                                bytesFreed: boxPtr.pointee.bytesFreed,
                                capacity: liveCapacity,
                                checksum: checksum
                            )
                        }
                        return result
                    }
                }

                var totalChecksum: Int64 = 0
                for await result in group {
                    // Implementation-independent invariants: no formula mirrored.
                    #expect(result.frees == result.allocs, "Frees diverged from allocs")
                    #expect(
                        result.bytesFreed == result.bytesAllocated,
                        "Freed bytes diverged from allocated bytes"
                    )
                    if items > 0 {
                        #expect(result.allocs >= 1, "Non-empty workload performed zero allocations")
                        #expect(result.capacity >= items, "Final buffer cannot hold its contents")
                    } else {
                        #expect(result.allocs == (capacity > 0 ? 1 : 0))
                    }
                    totalChecksum &+= result.checksum
                }

                var expected: Int64 = 0
                for t in 0..<tasks {
                    for i in 0..<items {
                        expected &+= Int64(i ^ t)
                    }
                }
                #expect(
                    totalChecksum == expected, "Checksum diverged for tasks=\(tasks) items=\(items) cap=\(capacity)")
            }
        }
    }

    @Test("Sustained rounds keep exact running totals under stress")
    func testSustainedRoundsAccounting() async {
        final class SharedMeter: Sendable {
            let state = Mutex(CountBox())
        }
        let meter = SharedMeter()

        struct SharedBox {
            var meter: Unmanaged<SharedMeter>
        }
        struct SharedMeterAlloc: @unchecked Sendable {
            let proc: Allocator.Proc
            let context: UnsafeMutableRawPointer
            func allocator() -> Allocator {
                Allocator(proc: proc, context: context)
            }
        }
        let holderPtr = UnsafeMutablePointer<SharedBox>.allocate(capacity: 1)
        holderPtr.initialize(to: SharedBox(meter: .passUnretained(meter)))
        defer {
            holderPtr.deinitialize(count: 1)
            holderPtr.deallocate()
        }

        let proc: Allocator.Proc = { context, mode, size, alignment, oldPtr, oldSize in
            guard let context else { return nil }
            let holder = context.assumingMemoryBound(to: SharedBox.self)
            let meter = holder.pointee.meter.takeUnretainedValue()
            switch mode {
            case AllocatorMode.alloc.rawValue:
                guard size > 0 else { return nil }
                meter.state.withLock {
                    $0.allocs += 1
                    $0.bytesAllocated += size
                }
                return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
            case AllocatorMode.free.rawValue:
                if let ptr = oldPtr {
                    meter.state.withLock {
                        $0.frees += 1
                        $0.bytesFreed += oldSize
                    }
                    ptr.deallocate()
                }
                return nil
            default:
                return nil
            }
        }
        let shared = SharedMeterAlloc(proc: proc, context: UnsafeMutableRawPointer(holderPtr))

        let rounds = 20
        let tasks = 4
        let items = 200
        // Per task: capacity 4 → 8 → … → 256 is 1 init + 6 growths = 7 allocs, 7 frees.
        let perTaskAllocs = 7

        var grandChecksum: Int64 = 0
        for round in 0..<rounds {
            await withTaskGroup(of: Int64.self) { group in
                for t in 0..<tasks {
                    group.addTask {
                        var list = List<Int>(capacity: 4, allocator: shared.allocator())
                        for i in 0..<items {
                            list.append((i ^ t) &+ round)
                        }
                        var checksum: Int64 = 0
                        for i in 0..<items {
                            checksum &+= Int64(list[i])
                        }
                        return checksum
                    }
                }
                for await partial in group {
                    grandChecksum &+= partial
                }
            }

            // Quiescent-point invariant after every round: nothing in flight.
            let counts = meter.state.withLock { $0 }
            let expectedOps = (round + 1) * tasks * perTaskAllocs
            #expect(counts.allocs == expectedOps, "Round \(round): allocs diverged")
            #expect(counts.frees == expectedOps, "Round \(round): frees diverged")
            #expect(
                counts.bytesFreed == counts.bytesAllocated,
                "Round \(round): byte balance diverged"
            )
        }

        var expected: Int64 = 0
        for round in 0..<rounds {
            for t in 0..<tasks {
                for i in 0..<items {
                    expected &+= Int64((i ^ t) &+ round)
                }
            }
        }
        #expect(grandChecksum == expected, "Sustained checksum diverged")
        // let final = meter.state.withLock { $0 }
        // print(
        //     "Rounds: \(rounds) × \(tasks) tasks × \(items) items — allocs=\(final.allocs) frees=\(final.frees) bytes=\(final.bytesAllocated)"
        // )
    }
}
