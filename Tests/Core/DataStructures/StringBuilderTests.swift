import Core
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("StringBuilder Unit Tests")
struct StringBuilderUnitTests {

    @Test("Arena-backed string construction and growth")
    func testBuilderConstruction() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 8)

        builder.writeString("Ginger")
        builder.writeByte(UInt8(ascii: " "))
        builder.writeString("Bill")
        builder.write(" - Odin")

        #expect(builder.count == 18)
        #expect(builder.toString() == "Ginger Bill - Odin")
    }

    @Test("Formatting primitives in StringBuilder")
    func testBuilderFormatters() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeInt(-42)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeUInt(100)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeHex(0xDEAD, prefix: true, uppercase: true)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeBool(true)

        #expect(builder.toString() == "-42,100,0XDEAD,true")
    }

    @Test("C-string null-termination via toNullTerminatedCString")
    func testBuilderCString() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeString("Hello from Arena")
        let countBefore = builder.count

        let cstr = builder.toNullTerminatedCString()
        #expect(builder.count == countBefore)
        #expect(strlen(cstr) == countBefore)
        #expect(strcmp(cstr, "Hello from Arena") == 0)
    }

    @Test("Consuming finish() returns valid buffer")
    func testBuilderFinish() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeString("Persistent Arena Payload")
        let buf = builder.finish()

        #expect(buf.count == 24)
        let span = StringSpan(Span(_unsafeElements: buf))
        #expect(span.toString() == "Persistent Arena Payload")
    }

    @Test("Default-allocator builder needs no arena")
    func testBuilderDefaultAllocator() {
        var builder = StringBuilder()
        builder.writeString("Ginger")
        builder.writeByte(UInt8(ascii: " "))
        builder.writeInt(-42)
        let count = builder.count
        #expect(count == 10)
        #expect(builder.toString() == "Ginger -42")
    }

    @Test("Arena-pointer init matches inout init")
    func testBuilderArenaPointerInit() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)
        builder.writeString("ptr")
        #expect(builder.toString() == "ptr")
        let count = builder.count
        #expect(count == 3)
    }
}

@Suite("StringBuilder Allocation Control Tests")
struct StringBuilderAllocatorTests {

    @Test("counting allocator shows exact costs, deinit frees all")
    func testCountingAllocatorExactCosts() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            do {
                var builder = StringBuilder(capacity: 8, allocator: alloc)
                #expect(boxPtr.pointee.allocs == 1, "Init must perform exactly one backing allocation")

                builder.writeString("12345678")
                #expect(boxPtr.pointee.allocs == 1, "Writes within capacity must not allocate")
                let count = builder.count
                #expect(count == 8)

                builder.writeByte(UInt8(ascii: "!"))  // triggers growth 8 -> 16
                #expect(boxPtr.pointee.allocs == 2, "Growth must allocate exactly one new buffer")
                #expect(builder.toString() == "12345678!")

                // clear() keeps capacity: zero allocations, zero frees.
                let allocsBeforeClear = boxPtr.pointee.allocs
                let freesBeforeClear = boxPtr.pointee.frees
                builder.clear()
                #expect(boxPtr.pointee.allocs == allocsBeforeClear)
                #expect(boxPtr.pointee.frees == freesBeforeClear)
                let emptyAfterClear = builder.isEmpty
                #expect(emptyAfterClear)

                // Reusable after clear without reallocating.
                builder.writeString("re")
                #expect(builder.toString() == "re")
                #expect(boxPtr.pointee.allocs == allocsBeforeClear)
            }
            #expect(boxPtr.pointee.frees == boxPtr.pointee.allocs, "Every backing buffer must be freed")
        }
    }

    @Test("tryAppend is fallible without trapping")
    func testTryAppendFallible() {
        // Fixed 8-byte pool blocks: builder growth beyond 8 bytes cannot be served.
        var arena = Arena(capacity: 4096)
        var pool = PoolAllocator(in: &arena, blockCount: 4, blockSize: 8, alignment: 8)
        pool.withAllocator { alloc in
            var builder = StringBuilder(capacity: 8, allocator: alloc)
            for b in "12345678".utf8 { _ = builder.tryAppend(b) }
            let count = builder.count
            #expect(count == 8)
            // Growth needs 16 bytes > 8-byte blocks: must fail, not trap.
            let ok = builder.tryAppend(UInt8(ascii: "!"))
            #expect(!ok, "tryAppend must return false when the allocator is exhausted")
            let countAfter = builder.count
            #expect(countAfter == 8, "Count changed after rejected append")
            #expect(builder.toString() == "12345678")
        }
    }

    @Test("arena bump pointer frozen during steady-state writes")
    func testArenaFrozenSteadyState() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)
        let afterInit = arena.offset
        builder.writeString("0123456789ABCDEF")
        let afterFill = arena.offset
        #expect(afterFill == afterInit, "Writes within capacity must not advance the bump pointer")
        #expect(builder.toString() == "0123456789ABCDEF")
    }
}
