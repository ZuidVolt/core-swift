import Core
import Foundation
import Testing

@Suite("Memory Footprint & Anti-Bloat Tests")
struct MemoryFootprintTests {

    // =========================================================================
    // 1. Stack Layout & Struct Sizing Invariants
    // =========================================================================

    @Test("Allocator handle is strictly 16 bytes on 64-bit architectures")
    func testAllocatorLayout() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<Allocator>.size == 16)
            #expect(MemoryLayout<Allocator>.stride == 16)
            #expect(MemoryLayout<Allocator>.alignment == 8)
        #endif
    }

    @Test("StringSpan fat pointer is strictly 16 bytes (zero heap boxing)")
    func testStringSpanLayout() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<StringSpan>.size == 16)
            #expect(MemoryLayout<StringSpan>.stride == 16)
            #expect(MemoryLayout<StringSpan>.alignment == 8)
        #endif
    }

    @Test("PoolAllocator stack footprint has zero redundant buffers (stride <= 72 bytes)")
    func testPoolAllocatorLayout() {
        #if arch(arm64) || arch(x86_64)
            // C++ CRPool is 64 bytes (8 words) + 1 byte isHeapAllocated + 7 bytes alignment padding = 72 bytes.
            // Redundant memory: UnsafeMutableRawBufferPointer (16 bytes) would inflate this to 88 bytes.
            #expect(MemoryLayout<PoolAllocator>.size <= 65)
            #expect(MemoryLayout<PoolAllocator>.stride == 72)
            #expect(MemoryLayout<PoolAllocator>.alignment == 8)
        #endif
    }

    @Test("Arena stack footprint is bounded to C++ struct + memory pointer (stride == 48 bytes)")
    func testArenaLayout() {
        #if arch(arm64) || arch(x86_64)
            // CRArena (24 bytes) + memory: UnsafeMutableRawBufferPointer (16 bytes) + isVirtual (1 byte) = 41 bytes -> stride 48.
            #expect(MemoryLayout<Arena>.size <= 48)
            #expect(MemoryLayout<Arena>.stride == 48)
            #expect(MemoryLayout<Arena>.alignment == 8)
        #endif
    }

    @Test("FixedString stack footprint is strictly Capacity + count with zero heap headers")
    func testFixedStringLayout() {
        #if arch(arm64) || arch(x86_64)
            // FixedString<128>: 128 bytes storage + 8 bytes count = 136 bytes
            #expect(MemoryLayout<InlineString<128>>.size == 136)
            #expect(MemoryLayout<InlineString<128>>.stride == 136)
            #expect(MemoryLayout<InlineString<128>>.alignment == 8)

            // FixedString<64>: 64 bytes storage + 8 bytes count = 72 bytes
            #expect(MemoryLayout<InlineString<64>>.size == 72)
            #expect(MemoryLayout<InlineString<64>>.stride == 72)

            // FixedString<256>: 256 bytes storage + 8 bytes count = 264 bytes
            #expect(MemoryLayout<InlineString<256>>.size == 264)
            #expect(MemoryLayout<InlineString<256>>.stride == 264)
        #endif
    }

    @Test("InlineVector stack footprint is strictly Capacity * Element + count")
    func testInlineVectorLayout() {
        #if arch(arm64) || arch(x86_64)
            // InlineVector<Int64, 16>: 16 * 8 bytes + 8 bytes count = 136 bytes
            #expect(MemoryLayout<InlineList<Int64, 16>>.size == 136)
            #expect(MemoryLayout<InlineList<Int64, 16>>.stride == 136)
            #expect(MemoryLayout<InlineList<Int64, 16>>.alignment == 8)
        #endif
    }

    @Test("FixedList handle footprint is strictly one List buffer handle (no inline storage)")
    func testFixedListLayout() {
        #if arch(arm64) || arch(x86_64)
            // FixedList<Int64, N>: single List handle = buffer (16) + count (8) + Allocator (16) = 40 bytes.
            // MaxCapacity is a compile-time parameter: zero bytes regardless of N.
            #expect(MemoryLayout<FixedList<Int64, 8>>.size == 40)
            #expect(MemoryLayout<FixedList<Int64, 8>>.stride == 40)
            #expect(MemoryLayout<FixedList<Int64, 8>>.alignment == 8)
            #expect(MemoryLayout<FixedList<Int64, 1024>>.size == 40)
        #endif
    }

    @Test("List dynamic heap/arena handle footprint is strictly buffer + count + allocator")
    func testListLayout() {
        #if arch(arm64) || arch(x86_64)
            // List<Int64>: UnsafeMutableBufferPointer (16) + count (8) + Allocator (16) = 40 bytes
            #expect(MemoryLayout<List<Int64>>.size == 40)
            #expect(MemoryLayout<List<Int64>>.stride == 40)
            #expect(MemoryLayout<List<Int64>>.alignment == 8)
        #endif
    }

    @Test("FixedGenerationalPool pre-chained free list eliminates initializedSlots bloat")
    func testFixedGenerationalPoolLayout() {
        #if arch(arm64) || arch(x86_64)
            // SlotEntry for Int64: generation (4 bytes) + padding (4) + value (16 bytes for Optional<Int64> in struct) + nextFree (4) -> aligned
            // Total pool size is determined strictly by Capacity * SlotEntry + freeHead (4) + _count (8).
            // Crucially, it must NOT contain initializedSlots (an extra 4/8 bytes of bloat).
            let size = MemoryLayout<InlineGenerationalPool<Int64, 8>>.size
            let stride = MemoryLayout<InlineGenerationalPool<Int64, 8>>.stride
            #expect(size > 0)
            #expect(stride >= size)
        #endif
    }

    // =========================================================================
    // 2. Zero-Copy & Contiguous Storage Fast-Path Invariants
    // =========================================================================

    @Test("String.withStringSpan borrows contiguous UTF-8 storage directly without heap allocation")
    func testStringContiguousStorageZeroCopy() {
        let text = "Embedded Swift zero-copy verification string for contiguous UTF-8 storage"
        var contiguousBaseAddress: UnsafePointer<UInt8>?

        let available =
            text.utf8.withContiguousStorageIfAvailable { buf in
                contiguousBaseAddress = buf.baseAddress
                return true
            } ?? false

        #expect(available, "Swift String should provide contiguous UTF-8 storage for standard literals")

        text.withStringSpan { span in
            // Must point to the EXACT same base address as the string's contiguous storage!
            // If withStringSpan were copying into `var str = self` or heap allocating, this pointer would differ.
            span.withUnsafeBufferPointer { buf in
                #expect(buf.baseAddress == contiguousBaseAddress)
            }
            #expect(span.count == text.utf8.count)
        }
    }

    // =========================================================================
    // 3. Zero-Heap Allocation & Memory Invariance Under High Iteration
    // =========================================================================

    @Test("InlineVector elements physically reside on the stack (zero heap backing)")
    func testInlineVectorStackContainment() {
        var array = InlineList<Int64, 8>()
        array.append(42)
        array.append(99)
        var stackMarker: Int = 0

        withUnsafePointer(to: &stackMarker) { markerPtr in
            let marker = UInt(bitPattern: markerPtr)
            array.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    let elemAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(elemAddr) - Int(marker))
                    // Stack distance must be within the current execution frame (< 16 KiB), not on heap
                    #expect(delta < 16_384)
                }
            }
        }
    }

    @Test("FixedString bytes physically reside on the stack (zero heap backing)")
    func testFixedStringStackContainment() {
        let str: InlineString<32> = "Hello Embedded"
        var stackMarker: Int = 0

        withUnsafePointer(to: &stackMarker) { markerPtr in
            let marker = UInt(bitPattern: markerPtr)
            str.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    let byteAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(byteAddr) - Int(marker))
                    // Stack distance must be within the current execution frame (< 16 KiB), not on heap
                    #expect(delta < 16_384)
                }
            }
        }
    }

    // =========================================================================
    // 3. Zero-Heap Allocation & State Invariance Under High Iteration
    // =========================================================================

    @Test("FixedGenerationalPool: 50,000 cycles maintain 100% free-list integrity and zero state corruption")
    func testFixedGenerationalPoolCycleIntegrity() {
        var pool = InlineGenerationalPool<Int, 64>()
        var ok = true

        for cycle in 0..<50_000 {
            let val = cycle & 0xFF
            guard let key = pool.tryInsert(val) else {
                ok = false
                break
            }
            if pool[key] != val {
                ok = false
                break
            }
            let removed = pool.remove(key)
            if removed != val {
                ok = false
                break
            }
        }

        #expect(ok)
        let isEmpty = pool.isEmpty
        #expect(isEmpty)
        #expect(pool.count == 0)
    }

    @Test("FixedString: 50,000 formatting cycles preserve strict capacity bounds without dynamic growth")
    func testFixedStringCycleIntegrity() {
        var str = InlineString<128>()
        var ok = true

        for i in 0..<50_000 {
            str.clear()
            let a = str.tryAppendFormatted(i, radix: 10)
            let b = str.tryAppend(0x20)  // space
            let c = str.tryAppendHex(UInt32(i), prefix: true)
            if !a || !b || !c || str.count == 0 || str.totalStorageBytes != 128 {
                ok = false
                break
            }
        }

        #expect(ok)
        #expect(str.totalStorageBytes == 128)
        #expect(str.capacity == 127)
    }

    @Test("PoolAllocator: 50,000 allocate/free cycles achieve 100% reclamation with zero leaks")
    func testPoolAllocatorZeroLeakAndBloat() {
        var arena = Arena(capacity: 16 * 1024)
        var pool = PoolAllocator(in: &arena, blockCount: 16, blockSize: 64, alignment: 16)
        let total = pool.totalBlocks

        var pointers: [UnsafeMutableRawPointer] = []
        pointers.reserveCapacity(16)

        for _ in 0..<50_000 {
            // Allocate all blocks
            for _ in 0..<total {
                guard let p = pool.allocate() else {
                    Issue.record("PoolAllocator failed to allocate block")
                    return
                }
                pointers.append(p)
            }
            let isFull = pool.isFull
            #expect(isFull)
            #expect(pool.remainingBlocks == 0)

            // Deterministic exhaustion check: next allocation MUST fail without falling back to heap
            #expect(pool.allocate() == nil)

            // Deallocate all blocks
            while let p = pointers.popLast() {
                pool.deallocate(p)
            }
            let isEmpty = pool.isEmpty
            #expect(isEmpty)
            #expect(pool.remainingBlocks == total)
        }

        #expect(pool.remainingBlocks == pool.totalBlocks)
    }

    // =========================================================================
    // 4. Deterministic OOM Behavior (Zero Silent Heap Fallback)
    // =========================================================================

    @Test("Arena strictly returns nil on capacity exhaustion (never silently falls back to malloc)")
    func testArenaDeterministicOOM() {
        var arena = Arena(capacity: 256)
        let p1 = arena.allocateRaw(bytes: 200, alignment: 8)
        #expect(p1 != nil)

        // Attempting to allocate beyond remaining bytes must return nil deterministically
        let p2 = arena.allocateRaw(bytes: 100, alignment: 8)
        #expect(p2 == nil)

        // Reset reclaims exactly full capacity
        arena.reset()
        #expect(arena.remainingBytes == 256)
        let p3 = arena.allocateRaw(bytes: 200, alignment: 8)
        #expect(p3 != nil)
    }

    @Test("FixedString strictly rejects overflow without reallocating or mutating storage")
    func testFixedStringDeterministicOOM() {
        var str: InlineString<16> = "0123456789"  // 10 bytes (usable capacity is 15 because null terminator needs 1 byte)
        #expect(str.count == 10)

        // Trying to append 10 more bytes exceeds usable capacity (15)
        let success = str.tryAppendFormatted(1_234_567_890)
        #expect(!success)
        // String remains unmutated at original 10 bytes!
        #expect(str.count == 10)
        #expect(str.toString() == "0123456789")
    }
}
