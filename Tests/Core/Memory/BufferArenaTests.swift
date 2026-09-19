import Testing
@testable import Core

@Suite("BufferArena Tests")
struct BufferArenaTests {
    @Test("Allocation, alignment, and reset on stack buffer")
    func testBufferArenaBasicAllocation() {
        var storage = [UInt8](repeating: 0, count: 512)
        storage.withUnsafeMutableBytes { rawBuf in
            var arena = BufferArena(buffer: rawBuf)
            #expect(arena.capacity == 512)
            #expect(arena.offset == 0)
            #expect(arena.remainingBytes == 512)

            // Allocate 32 bytes aligned to 16
            let ptr1 = arena.allocate(bytes: 32, alignment: 16)
            #expect(ptr1 != nil)
            #expect(UInt(bitPattern: ptr1!) % 16 == 0)
            #expect(arena.offset >= 32)

            // Allocate 64 bytes aligned to 8
            let ptr2 = arena.allocate(bytes: 64, alignment: 8)
            #expect(ptr2 != nil)
            #expect(UInt(bitPattern: ptr2!) % 8 == 0)

            // Typed allocation
            let typedBuf: UnsafeMutableBufferPointer<UInt32>? = arena.allocate(UInt32.self, count: 4)
            #expect(typedBuf != nil)
            #expect(typedBuf?.count == 4)
            typedBuf?[0] = 0xDEADBEEF
            #expect(typedBuf?[0] == 0xDEADBEEF)

            // OOM handling
            let tooLarge = arena.allocate(bytes: 1024, alignment: 8)
            #expect(tooLarge == nil)

            // Reset
            arena.reset()
            #expect(arena.offset == 0)
            #expect(arena.remainingBytes == 512)

            // Can allocate again after reset
            let ptrAfterReset = arena.allocate(bytes: 128, alignment: 8)
            #expect(ptrAfterReset != nil)
            #expect(arena.offset == 128)
        }
    }

    @Test("BufferArena withAllocator provides functional procedural Allocator")
    func testBufferArenaProceduralAllocator() {
        var storage = [UInt8](repeating: 0, count: 1024)
        storage.withUnsafeMutableBytes { rawBuf in
            var arena = BufferArena(buffer: rawBuf)

            arena.withAllocator { alloc in
                var list = List<Int>(allocator: alloc)
                list.append(10)
                list.append(20)
                list.append(30)
                #expect(list.count == 3)
                #expect(list[0] == 10)
                #expect(list[1] == 20)
                #expect(list[2] == 30)

                // Verify ByteBuffer also allocates cleanly from BufferArena
                var byteBuf = ByteBuffer(capacity: 64, allocator: alloc)
                byteBuf.append(1)
                byteBuf.append(2)
                #expect(byteBuf.count == 2)
            }
        }
    }

    @Test("BufferArena with pointer allocator property")
    func testBufferArenaPointerAllocator() {
        var storage = [UInt8](repeating: 0, count: 512)
        storage.withUnsafeMutableBytes { rawBuf in
            var arena = BufferArena(buffer: rawBuf)
            withUnsafeMutablePointer(to: &arena) { arenaPtr in
                let alloc = arenaPtr.allocator
                let raw = alloc.allocate(bytes: 64, alignment: 8)
                #expect(raw != nil)
                #expect(arenaPtr.pointee.offset >= 64)
            }
        }
    }
}
