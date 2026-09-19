// Tests/Concurrency/MutexCalculatorTests.swift
//
// Synchronization.Mutex under async load: a shared calculator fed by
// concurrent tasks. Every test asserts bit-exactness against a serial
// reference — the only thing that varies is merge granularity, which the
// wall-time metadata reports. (Mutex is ~Copyable, so shared instances live
// in final-class holders.)
//
// Pattern demonstrated: per-task scratch computation, rare merges under lock.

import Core
import PropertyBased
import Synchronization
import Testing

private struct CalcState: Sendable {
    var total: Int64 = 0
    var samples: Int = 0
    var acquisitions: Int = 0

    mutating func merge(partial: Int64, samples n: Int) {
        total &+= partial
        samples += n
        acquisitions += 1
    }
}

private final class CalcHolder: Sendable {
    let calc = Mutex(CalcState())
}

// Closed-form serial reference for sum over tasks/items of (i ^ task).
private func serialReference(tasks: Int, items: Int) -> Int64 {
    var total: Int64 = 0
    for t in 0..<tasks {
        for i in 0..<items {
            total &+= Int64(i ^ t)
        }
    }
    return total
}

@Suite("Mutex Calculator Concurrency Tests")
struct MutexCalculatorTests {

    @Test("Coarse merges are bit-exact vs serial reference")
    func testCoarseMergeExactness() async {
        let tasks = 8
        let items = 10_000
        let expected = serialReference(tasks: tasks, items: items)
        let holder = CalcHolder()
        // let clock = ContinuousClock()
        // let start = clock.now

        await withTaskGroup(of: Void.self) { group in
            for t in 0..<tasks {
                group.addTask {
                    var local: Int64 = 0
                    for i in 0..<items {
                        local &+= Int64(i ^ t)
                    }
                    holder.calc.withLock { $0.merge(partial: local, samples: items) }
                }
            }
        }

        // let elapsed = clock.now - start
        let final = holder.calc.withLock { $0 }
        #expect(final.total == expected, "Coarse-merge total diverged from serial reference")
        #expect(final.samples == tasks * items)
        #expect(final.acquisitions == tasks, "Expected exactly one acquisition per task")
        // print("Coarse: \(tasks * items) items, \(final.acquisitions) acquisitions, \(elapsed)")
    }

    @Test("Per-item merges stay exact under high contention, with cost metadata")
    func testFineMergeExactnessAndCost() async {
        let tasks = 8
        let items = 10_000
        let expected = serialReference(tasks: tasks, items: items)
        let holder = CalcHolder()
        // let clock = ContinuousClock()

        // Coarse baseline for the cost comparison.
        // let coarseStart = clock.now
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<tasks {
                group.addTask {
                    var local: Int64 = 0
                    for i in 0..<items {
                        local &+= Int64(i ^ t)
                    }
                    holder.calc.withLock { $0.merge(partial: local, samples: items) }
                }
            }
        }
        // let coarseElapsed = clock.now - coarseStart
        let afterCoarse = holder.calc.withLock { $0 }
        #expect(afterCoarse.total == expected)

        // Fine-grained: every item takes the lock.
        // let fineStart = clock.now
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<tasks {
                group.addTask {
                    for i in 0..<items {
                        holder.calc.withLock { $0.merge(partial: Int64(i ^ t), samples: 1) }
                    }
                }
            }
        }
        // let fineElapsed = clock.now - fineStart
        let final = holder.calc.withLock { $0 }
        // Total = coarse reference + fine reference (same double loop twice).
        #expect(final.total == expected &+ expected, "Fine-merge total diverged")
        #expect(final.samples == 2 * tasks * items)
        #expect(final.acquisitions == tasks + tasks * items)
        // print("Fine: coarse \(coarseElapsed) vs per-item (\(tasks * items) acquisitions) \(fineElapsed)")
    }

    @Test("Random merge chunkings stay bit-exact regardless of partitioning")
    func testRandomChunkMergesExact() async {
        let tasksGen = Gen.int(in: 1...6)
        let itemsGen = Gen.int(in: 1...400)
        let chunksGen = Gen.int(in: 1...8)

        await propertyCheck(input: tasksGen, itemsGen, chunksGen) { tasks, items, chunksPerTask in
            let holder = CalcHolder()
            let expected = serialReference(tasks: tasks, items: items)

            // Deterministic contiguous partition of [0, items) into chunksPerTask
            // ranges, materialized eagerly so task closures capture only values.
            let base = items / chunksPerTask
            let remainder = items % chunksPerTask
            var ranges: [Range<Int>] = []
            ranges.reserveCapacity(chunksPerTask)
            for c in 0..<chunksPerTask {
                let lo = c * base + min(c, remainder)
                let hi = lo + base + (c < remainder ? 1 : 0)
                ranges.append(lo..<hi)
            }

            await withTaskGroup(of: Void.self) { group in
                for t in 0..<tasks {
                    for range in ranges {
                        group.addTask {
                            var local: Int64 = 0
                            for i in range {
                                local &+= Int64(i ^ t)
                            }
                            holder.calc.withLock { $0.merge(partial: local, samples: range.count) }
                        }
                    }
                }
            }

            let final = holder.calc.withLock { $0 }
            #expect(
                final.total == expected,
                "Chunked merges diverged for tasks=\(tasks) items=\(items) chunks=\(chunksPerTask)")
            #expect(final.samples == tasks * items)
            #expect(final.acquisitions == tasks * chunksPerTask)
        }
    }
}
