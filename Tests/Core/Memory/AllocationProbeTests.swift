// Tests/Core/Memory/AllocationProbeTests.swift
@testable import Core
import Testing

@Suite("Allocation probe")
struct AllocationProbeTests {
    @Test("counts allocations, frees and peak live bytes")
    func counts() {
        let value: Int = Allocator.probing(over: .system) { allocator, probe in
            let first = allocator.allocate(bytes: 32)
            let second = allocator.allocate(bytes: 64)
            #expect(first != nil)
            #expect(second != nil)
            var stats = probe.statistics
            #expect(stats.allocations == 2)
            #expect(stats.bytesAllocated == 96)
            #expect(stats.liveBytes == 96)
            #expect(stats.peakBytes == 96)
            allocator.deallocate(pointer: first!, bytes: 32)
            stats = probe.statistics
            #expect(stats.frees == 1)
            #expect(stats.liveBytes == 64)
            allocator.deallocate(pointer: second!, bytes: 64)
            stats = probe.statistics
            #expect(stats.liveBytes == 0)
            return 7
        }
        #expect(value == 7)
    }

    @Test("direct statistics read sees every allocation at -O")
    func directReadAfterAllocations() {
        // Regression: the allocator writes through a raw context pointer, so an
        // optimized build may forward an earlier load of `statistics` past the
        // allocator calls and report a stale count. This must hold in release.
        Allocator.probing(over: .system) { allocator, probe in
            let first = allocator.allocate(bytes: 32)
            let second = allocator.allocate(bytes: 64)
            let third = allocator.allocate(bytes: 128)
            // An intermediate read is what the optimizer forwards from.
            _ = probe.statistics
            allocator.deallocate(pointer: first!, bytes: 32)
            let stats = probe.statistics
            #expect(stats.allocations == 3)
            #expect(stats.bytesAllocated == 224)
            #expect(stats.peakBytes == 224)
            #expect(stats.frees == 1)
            #expect(stats.liveBytes == 192)
            allocator.deallocate(pointer: second!, bytes: 64)
            allocator.deallocate(pointer: third!, bytes: 128)
            #expect(probe.statistics.liveBytes == 0)
        }
    }

    @Test("sealed probe denies allocation but still frees")
    func sealed() {
        Allocator.probing(over: .system) { allocator, probe in
            let pointer = allocator.allocate(bytes: 16)
            #expect(pointer != nil)
            probe.seal()
            let sealedNow = probe.isSealed
            #expect(sealedNow)
            #expect(allocator.allocate(bytes: 16) == nil)
            var stats = probe.statistics
            #expect(stats.deniedAfterSeal == 1)
            allocator.deallocate(pointer: pointer!, bytes: 16)
            stats = probe.statistics
            #expect(stats.frees == 1)
        }
    }

    @Test("arena-backed probe runs the same workload")
    func arenaWorkload() {
        func workload(_ allocator: Allocator, _ n: Int) -> Int {
            var list = List<Int>(capacity: 16, allocator: allocator)
            for i in 0..<n { list.append(i) }
            var total = 0
            for i in 0..<list.count { total &+= list[i] }
            return total
        }
        var systemPeak = 0
        let expected = Allocator.probing(over: .system) { allocator, probe in
            let result = workload(allocator, 1_000)
            systemPeak = probe.statistics.peakBytes
            return result
        }
        var arena = Arena(capacity: 1 << 16)
        var arenaPeak = 0
        let got = withUnsafeMutablePointer(to: &arena) { arenaPtr in
            Allocator.probing(over: arenaPtr.allocator) { allocator, probe in
                let result = workload(allocator, 1_000)
                arenaPeak = probe.statistics.peakBytes
                return result
            }
        }
        #expect(got == expected)
        #expect(systemPeak > 0)
        #expect(arenaPeak > 0)
    }

    @Test("freeAll resets live bytes and keeps the peak")
    func freeAllResetsLiveBytes() {
        var arena = Arena(capacity: 256)
        withUnsafeMutablePointer(to: &arena) { arenaPtr in
            Allocator.probing(over: arenaPtr.allocator) { allocator, probe in
                let first = allocator.allocate(bytes: 64, alignment: 8)
                #expect(first != nil)
                let offsetAfterAlloc = arenaPtr.pointee.offset
                let allocated = probe.statistics
                #expect(offsetAfterAlloc >= 64)
                #expect(allocated.liveBytes == 64)
                #expect(allocated.peakBytes == 64)

                allocator.freeAll()
                let offsetAfterReset = arenaPtr.pointee.offset
                let reset = probe.statistics
                #expect(offsetAfterReset == 0)
                #expect(reset.liveBytes == 0)
                #expect(reset.peakBytes == 64)

                // Accounting resumes from zero after the bulk release.
                let second = allocator.allocate(bytes: 32, alignment: 8)
                #expect(second != nil)
                let reused = probe.statistics
                #expect(reused.liveBytes == 32)
                #expect(reused.peakBytes == 64)
            }
        }
    }

    @Test("resize updates live and peak bytes")
    func resizeTracked() {
        Allocator.probing(over: .system) { allocator, probe in
            let pointer = allocator.allocate(bytes: 16)
            #expect(pointer != nil)
            let grown = allocator.resize(pointer: pointer!, oldBytes: 16, newBytes: 128)
            #expect(grown != nil)
            var stats = probe.statistics
            #expect(stats.resizes == 1)
            #expect(stats.liveBytes == 128)
            #expect(stats.peakBytes == 128)
            allocator.deallocate(pointer: grown!, bytes: 128)
            stats = probe.statistics
            #expect(stats.liveBytes == 0)
        }
    }
}
