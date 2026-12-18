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

    @Test("resize updates live and peak bytes")
    func resizeTracked() {
        Allocator.probing(over: .system) { allocator, probe in
            let pointer = allocator.allocate(bytes: 16)
            #expect(pointer != nil)
            let grown = allocator.resize(pointer: pointer!, oldBytes: 16, newBytes: 128)
            #expect(grown != nil)
            var stats = probe.statistics
            #expect(stats.liveBytes == 128)
            #expect(stats.peakBytes == 128)
            allocator.deallocate(pointer: grown!, bytes: 128)
            stats = probe.statistics
            #expect(stats.liveBytes == 0)
        }
    }
}
