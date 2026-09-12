import Core
import Testing

@Suite("PoolAllocator Unit Tests")
struct PoolAllocatorUnitTests {

    @Test("Basic allocation, remaining capacity, and exhaustion")
    func testAllocationAndExhaustion() {
        var arena = Arena(capacity: 4096)
        var pool = PoolAllocator(in: &arena, blockCount: 4, blockSize: 32, alignment: 16)

        let total = pool.totalBlocks
        #expect(total == 4)
        let allocCount0 = pool.allocatedBlocks
        #expect(allocCount0 == 0)
        let rem0 = pool.remainingBlocks
        #expect(rem0 == 4)
        let empty0 = pool.isEmpty
        #expect(empty0)
        let full0 = pool.isFull
        #expect(!full0)
        let sz = pool.blockSize
        #expect(sz >= 32)

        let p1 = pool.allocate()
        let p2 = pool.allocate()
        let p3 = pool.allocate()
        let p4 = pool.allocate()

        #expect(p1 != nil)
        #expect(p2 != nil)
        #expect(p3 != nil)
        #expect(p4 != nil)
        let full1 = pool.isFull
        #expect(full1)
        let rem1 = pool.remainingBlocks
        #expect(rem1 == 0)
        let allocCount1 = pool.allocatedBlocks
        #expect(allocCount1 == 4)

        // Exhaustion: Next allocation must return nil deterministically
        let p5 = pool.allocate()
        #expect(p5 == nil)

        // Deallocate p2, then allocate should reuse p2 (LIFO free-list)
        pool.deallocate(p2!)
        let rem2 = pool.remainingBlocks
        #expect(rem2 == 1)
        let full2 = pool.isFull
        #expect(!full2)

        let p2Reused = pool.allocate()
        #expect(p2Reused == p2)
        let full3 = pool.isFull
        #expect(full3)

        // Reset reclaims all blocks instantly
        pool.reset()
        let empty1 = pool.isEmpty
        #expect(empty1)
        let rem3 = pool.remainingBlocks
        #expect(rem3 == 4)
    }

    @Test("Pointer ownership and boundary validation")
    func testOwnershipValidation() {
        var arena = Arena(capacity: 4096)
        var pool = PoolAllocator(in: &arena, blockCount: 4, blockSize: 64, alignment: 16)

        let p1 = pool.allocate()
        #expect(p1 != nil)
        let ownsP1 = pool.owns(p1!)
        #expect(ownsP1)

        // Foreign pointer outside pool memory
        var foreignValue: Int = 1234
        withUnsafePointer(to: &foreignValue) { foreignPtr in
            let ownsForeign = pool.owns(foreignPtr)
            #expect(!ownsForeign)
        }

        // Misaligned pointer inside pool memory range
        let misalignedPtr = UnsafeRawPointer(p1!).advanced(by: 1)
        let ownsMis = pool.owns(misalignedPtr)
        #expect(!ownsMis)

        pool.deallocate(p1!)
    }

    @Test("Typed block allocation and deallocation")
    func testTypedAllocation() {
        var arena = Arena(capacity: 4096)
        var pool = PoolAllocator(in: &arena, blockCount: 8, blockSize: 32, alignment: 8)

        struct Packet: BitwiseCopyable, Equatable {
            var id: UInt32
            var length: UInt16
            var checksum: UInt16
        }

        let packetPtr = pool.allocate(Packet.self)
        #expect(packetPtr != nil)

        packetPtr!.pointee = Packet(id: 42, length: 128, checksum: 0xABCD)
        #expect(packetPtr!.pointee.id == 42)
        #expect(packetPtr!.pointee.checksum == 0xABCD)

        pool.deallocate(packetPtr!)
        let empty = pool.isEmpty
        #expect(empty)
    }

    @Test("Procedural Allocator handle integration")
    func testProceduralAllocatorHandle() {
        var arena = Arena(capacity: 4096)
        var pool = PoolAllocator(in: &arena, blockCount: 4, blockSize: 64, alignment: 16)

        pool.withAllocator { alloc in
            let raw = alloc.allocate(bytes: 32, alignment: 16)
            #expect(raw != nil)

            // Block that exceeds pool blockSize must fail gracefully
            let oversized = alloc.allocate(bytes: 128, alignment: 16)
            #expect(oversized == nil)

            alloc.deallocate(pointer: raw!, bytes: 32, alignment: 16)
        }
    }
}
