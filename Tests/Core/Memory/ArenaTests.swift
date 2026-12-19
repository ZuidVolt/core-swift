import PropertyBased
import Testing
import CoreCxx

@testable import Core

@Suite("Arena Allocator Tests")
struct ArenaTests {

    @Test("Allocation, deterministic OOM, and reset")
    func testArenaAllocationAndReset() {
        var arena = Arena(capacity: 1024)
        #expect(arena.remainingBytes == 1024)

        // Allocate 64 bytes
        let ptr1 = arena.allocateRaw(bytes: 64, alignment: 16)
        #expect(ptr1 != nil)
        #expect(arena.remainingBytes <= 1024 - 64)

        // Allocate beyond capacity should fail deterministically without throwing
        let ptrOOM = arena.allocateRaw(bytes: 2048, alignment: 8)
        #expect(ptrOOM == nil)

        // Reset restores full initial capacity
        arena.reset()
        #expect(arena.remainingBytes == 1024)
    }

    @Test("Hostile sizes fail closed without corrupting the arena (overflow regression)")
    func testArenaOverflowTotality() {
        var arena = Arena(capacity: 1024)
        // Near-SIZE_MAX requests must return nil with offset untouched —
        // unchecked offset+padding+size wraps and would otherwise hand out
        // a wild pointer (CRArena::alloc __builtin_add_overflow fix).
        #expect(arena.allocateRaw(bytes: Int.max, alignment: 8) == nil)
        #expect(arena.allocateRaw(bytes: Int.max - 100, alignment: 16) == nil)
        #expect(arena.offset == 0)
        #expect(arena.remainingBytes == 1024)
        // Arena is fully usable afterwards.
        #expect(arena.allocateRaw(bytes: 16, alignment: 8) != nil)
        #expect(arena.offset == 16)
    }

    @Test("Allocations satisfy power-of-two alignment invariants")
    func testAlignmentInvariant() async {
        // Test alignments: 1, 2, 4, 8, 16, 32, 64
        let alignmentGen = Gen.int(in: 0...6).map { 1 << $0 }
        let sizeGen = Gen.int(in: 1...128)

        await propertyCheck(input: sizeGen, alignmentGen) { size, align in
            var arena = Arena(capacity: 4096)

            // Perform 3 sequential allocations to verify internal bump alignment
            for _ in 0..<3 {
                if let ptr = arena.allocateRaw(bytes: size, alignment: align) {
                    let address = UInt(bitPattern: ptr)
                    #expect(address % UInt(align) == 0, "Address \(address) is not aligned to \(align)")
                }
            }
        }
    }

    @Test("Sequential allocations never overlap")
    func testNoOverlapInvariant() async {
        let sizeGen = Gen.int(in: 8...64)
        let alignmentGen = Gen.int(in: 0...4).map { 1 << $0 }

        await propertyCheck(input: sizeGen, sizeGen, alignmentGen) { s1, s2, align in
            var arena = Arena(capacity: 1024)

            guard let ptr1 = arena.allocateRaw(bytes: s1, alignment: align),
                let ptr2 = arena.allocateRaw(bytes: s2, alignment: align)
            else {
                return
            }

            let addr1 = UInt(bitPattern: ptr1)
            let addr2 = UInt(bitPattern: ptr2)

            #expect(addr1 + UInt(s1) <= addr2, "Memory regions overlap: [\(addr1)...\(addr1 + UInt(s1))] and \(addr2)")
        }
    }

    @Test("Reset restores initial capacity idempotently")
    func testResetIdempotence() async {
        let sizeGen = Gen.int(in: 16...128)

        await propertyCheck(input: sizeGen) { size in
            var arena = Arena(capacity: 512)
            #expect(arena.remainingBytes == 512)

            let ptr1 = arena.allocateRaw(bytes: size, alignment: 8)
            #expect(ptr1 != nil)
            #expect(arena.remainingBytes < 512)

            arena.reset()
            #expect(arena.remainingBytes == 512)

            let ptr2 = arena.allocateRaw(bytes: size, alignment: 8)
            #expect(ptr2 != nil)
        }
    }

    @Test("Allocation batch satisfies non-overlapping and alignment invariants")
    func testAllocationBatchProperty() async {
        let batchGen = Gen<[AllocationRequest]>.allocationBatch(count: 5...25, maxSize: 128, maxPowerOfTwoAlign: 5)
        await propertyCheck(input: batchGen) { batch in
            var arena = Arena(capacity: 64 * 1024)
            var allocatedRegions: [(start: UInt, end: UInt)] = []

            for req in batch {
                if let ptr = arena.allocateRaw(bytes: req.size, alignment: req.alignment) {
                    let addr = UInt(bitPattern: ptr)
                    #expect(
                        addr % UInt(req.alignment) == 0,
                        "Unaligned allocation at \(addr) for alignment \(req.alignment)")

                    for region in allocatedRegions {
                        let noOverlap = (addr + UInt(req.size) <= region.start) || (addr >= region.end)
                        #expect(
                            noOverlap,
                            "Regions overlap: [\(addr)...\(addr + UInt(req.size))] and [\(region.start)...\(region.end)]"
                        )
                    }
                    allocatedRegions.append((start: addr, end: addr + UInt(req.size)))
                }
            }

            arena.reset()
            let recovered = arena.remainingBytes
            #expect(recovered == 64 * 1024)
        }
    }
}

@Suite("Arena Advanced & Virtual Memory Tests")
struct ArenaAdvancedTests {

    @Test("Virtual memory reservation and allocation")
    func testVirtualMemoryReservation() {
        var arena = Arena(virtualReservation: 64 * 1024)
        #expect(arena.capacity == 64 * 1024)
        #expect(arena.remainingBytes == 64 * 1024)

        let buffer = arena.allocate(UInt64.self, count: 128)
        #expect(buffer != nil)
        #expect(buffer?.count == 128)
        #expect(arena.offset >= 128 * MemoryLayout<UInt64>.stride)
    }

    #if !Embedded && !CORE_FREESTANDING
        @Test("Failed virtual reservation uses owned heap storage", arguments: [Int.min, -1, 0, 1, 256])
        func testHeapFallbackRelease(bytes: Int) throws {
            var arena = Arena(virtualReservation: bytes, resolvedReservation: nil)
            let capacity = arena.capacity
            #expect(capacity == max(bytes, 1))
            let allocated = arena.allocateRaw(bytes: capacity, alignment: 16)
            let pointer = try #require(allocated)
            #expect(UInt(bitPattern: pointer).isMultiple(of: 16))
            pointer.storeBytes(of: UInt8(42), as: UInt8.self)
            #expect(arena.allocateRaw(bytes: 1, alignment: 1) == nil)
            #if ARENA_ASAN_TESTS
                #expect(arenaAddressIsPoisoned(UnsafeRawPointer(pointer)) == 0)
            #endif
            _ = consume arena
            #if ARENA_ASAN_TESTS
                #expect(arenaAddressIsPoisoned(UnsafeRawPointer(pointer)) != 0)
            #endif
        }
    #endif

    @Test("Borrowed storage remains usable after arena destruction")
    func testBorrowedStorageNotFreed() throws {
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 16)
        defer { pointer.deallocate() }
        var arena = Arena(buffer: UnsafeMutableRawBufferPointer(start: pointer, count: 256))
        let allocated = arena.allocateRaw(bytes: 256, alignment: 16)
        let allocation = try #require(allocated)
        #expect(allocation == pointer)
        allocation.storeBytes(of: UInt8(42), as: UInt8.self)
        _ = consume arena
        #if ARENA_ASAN_TESTS
            #expect(arenaAddressIsPoisoned(UnsafeRawPointer(pointer)) == 0)
        #endif
        #expect(pointer.load(as: UInt8.self) == 42)
        pointer.storeBytes(of: UInt8(84), as: UInt8.self)
        #expect(pointer.load(as: UInt8.self) == 84)
    }

    @Test("Static buffer backing for bare-metal targets")
    func testStaticBufferBacking() {
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: 16)
        defer { rawBuffer.deallocate() }
        let memory = UnsafeMutableRawBufferPointer(start: rawBuffer, count: 2048)

        var arena = Arena(buffer: memory)
        #expect(arena.capacity == 2048)

        let ptr = arena.allocateRaw(bytes: 128, alignment: 16)
        #expect(ptr != nil)
        #expect(arena.remainingBytes <= 2048 - 128)
    }

    @Test("Temporary scope automatically rewinds arena offset")
    func testTemporaryScope() {
        var arena = Arena(capacity: 4096)
        let initialOffset = arena.offset

        let result = arena.withTemporaryScope { scratch in
            let buf = scratch.allocate(Int.self, count: 10)
            #expect(buf != nil)
            #expect(scratch.offset > initialOffset)
            buf?[0] = 123
            return (buf?[0])! * 2
        }

        #expect(result == 246)
        #expect(arena.offset == initialOffset)
    }

    @Test("Metamorphic property: nested temporary scopes strictly rewind offsets")
    func testNestedTemporaryScopesMetamorphicProperty() async {
        let sizeGen = Gen.int(in: 16...256)
        await propertyCheck(input: sizeGen, sizeGen, sizeGen) { s1, s2, s3 in
            var arena = Arena(capacity: 16 * 1024)
            let baseOffset = arena.offset

            _ = arena.allocateRaw(bytes: s1, alignment: 8)
            let outerOffset = arena.offset
            #expect(outerOffset >= baseOffset + s1)

            arena.withTemporaryScope { scope1 in
                _ = scope1.allocateRaw(bytes: s2, alignment: 16)
                let scope1Offset = scope1.offset
                #expect(scope1Offset >= outerOffset + s2)

                scope1.withTemporaryScope { scope2 in
                    _ = scope2.allocateRaw(bytes: s3, alignment: 32)
                    let scope2Offset = scope2.offset
                    #expect(scope2Offset >= scope1Offset + s3)
                }

                let restoredScope1 = scope1.offset
                #expect(restoredScope1 == scope1Offset)
            }

            let finalOffset = arena.offset
            #expect(finalOffset == outerOffset)
        }
    }

    @Test("Allocator context is the bump state, not the Arena wrapper")
    func testAllocatorContextIsBumpState() {
        var arena = Arena(capacity: 1024)
        var contextCapacity = 0
        var contextOffsetAfterAlloc = 0
        withUnsafeMutablePointer(to: &arena) { arenaPtr in
            let allocator = arenaPtr.allocator
            guard let context = allocator.context else {
                Issue.record("Arena allocator context must not be nil")
                return
            }
            // The proc contract: context is a CRArena*, so this cast is valid
            // regardless of Arena's ownership representation or field order.
            let bump = context.assumingMemoryBound(to: CRArena.self)
            contextCapacity = Int(bump.pointee.capacity)
            let ptr = allocator.allocate(bytes: 64, alignment: 16)
            #expect(ptr != nil)
            contextOffsetAfterAlloc = Int(bump.pointee.offset)
            allocator.freeAll()
            #expect(bump.pointee.offset == 0)
        }
        #expect(contextCapacity == 1024)
        #expect(contextOffsetAfterAlloc >= 64)
        #expect(arena.offset == 0)
    }
}

#if ARENA_ASAN_TESTS
    @_silgen_name("__asan_address_is_poisoned")
    private func arenaAddressIsPoisoned(_ address: UnsafeRawPointer) -> Int32
#endif
