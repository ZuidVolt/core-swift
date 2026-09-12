import PropertyBased
import Testing

@testable import Core

@Test
func testAdditionIsCommutative() async {
    // propertyCheck runs the closure multiple times with different inputs
    await propertyCheck(input: Gen.int()) { n in
        #expect(n + 1 == 1 + n)
    }
}

@Test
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

@Suite("Arena Allocator Tests")
struct ArenaTests {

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
}

@Suite("InlineVector Tests")
struct InlineVectorTests {

    @Test("Basic inline array initialization and properties")
    func testBasicProperties() {
        var array = InlineList<Int, 8>()
        let emptyInitially = array.isEmpty
        let fullInitially = array.isFull
        #expect(emptyInitially)
        #expect(!fullInitially)
        #expect(array.count == 0)
        #expect(array.capacity == 8)

        array.append(10)
        array.append(20)
        let emptyAfterAppend = array.isEmpty
        #expect(!emptyAfterAppend)
        #expect(array.count == 2)
        #expect(array[0] == 10)
        #expect(array[1] == 20)

        array[0] = 99
        #expect(array[0] == 99)
    }

    @Test("tryAppend handles capacity exhaustion without crashing")
    func testTryAppend() {
        var array = InlineList<Int, 3>()
        let r1 = array.tryAppend(1)
        let r2 = array.tryAppend(2)
        let r3 = array.tryAppend(3)
        #expect(r1)
        #expect(r2)
        #expect(r3)

        let isFull = array.isFull
        #expect(isFull)

        let r4 = array.tryAppend(4)
        #expect(!r4)
        #expect(array.count == 3)
    }

    @Test("popLast removes elements in reverse order")
    func testPopLast() {
        var array = InlineList<Int, 4>()
        array.append(100)
        array.append(200)

        let p1 = array.popLast()
        let p2 = array.popLast()
        let p3 = array.popLast()
        #expect(p1 == 200)
        #expect(p2 == 100)
        #expect(p3 == nil)

        let isEmpty = array.isEmpty
        #expect(isEmpty)
    }

    @Test("Span and MutableSpan views over active elements")
    func testSpanViews() {
        var array = InlineList<Int, 8>()
        array.append(1)
        array.append(2)
        array.append(3)

        // Read-only view
        array.withSpan { span in
            #expect(span.count == 3)
            #expect(span[0] == 1)
            #expect(span[1] == 2)
            #expect(span[2] == 3)
        }

        // Mutable view
        array.withMutableSpan { span in
            span[1] = 42
        }
        #expect(array[1] == 42)

        // Lifetime-dependent asSpan()
        let s = array.asSpan()
        #expect(s.count == 3)
        #expect(s[1] == 42)
    }

    @Test("Property-based test: push and pop sequence invariants")
    func testPushPopProperty() async {
        let valuesGen = Gen.int(in: 1...100)
        await propertyCheck(input: valuesGen, valuesGen) { v1, v2 in
            var array = InlineList<Int, 4>()
            array.append(v1)
            array.append(v2)
            #expect(array.count == 2)
            let p1 = array.popLast()
            let p2 = array.popLast()
            #expect(p1 == v2)
            #expect(p2 == v1)
            let empty = array.isEmpty
            #expect(empty)
        }
    }

    @Test("Model-based state machine property against shadow array")
    func testInlineVectorStateMachineProperty() async {
        let opsGen = Gen<[InlineListOp]>.inlineListOps(count: 10...50, maxIndex: 16, valueRange: -500...500)
        await propertyCheck(input: opsGen) { ops in
            var array = InlineList<Int, 16>()
            var shadow: [Int] = []

            for op in ops {
                switch op {
                case .append(let val):
                    if shadow.count < 16 {
                        array.append(val)
                        shadow.append(val)
                    }
                case .tryAppend(let val):
                    let didAppend = array.tryAppend(val)
                    if shadow.count < 16 {
                        #expect(didAppend)
                        shadow.append(val)
                    } else {
                        #expect(!didAppend)
                    }
                case .popLast:
                    let popped = array.popLast()
                    let expected = shadow.popLast()
                    #expect(popped == expected)
                case .update(let idx, let val):
                    if !shadow.isEmpty {
                        let validIdx = idx % shadow.count
                        array[validIdx] = val
                        shadow[validIdx] = val
                    }
                case .removeAll:
                    array.removeAll()
                    shadow.removeAll()
                }

                let count = array.count
                let isEmpty = array.isEmpty
                let isFull = array.isFull

                #expect(count == shadow.count)
                #expect(isEmpty == shadow.isEmpty)
                #expect(isFull == (shadow.count == 16))

                for i in 0..<shadow.count {
                    #expect(array[i] == shadow[i])
                }

                array.withSpan { span in
                    #expect(span.count == shadow.count)
                    for i in 0..<shadow.count {
                        #expect(span[i] == shadow[i])
                    }
                }

                let s = array.asSpan()
                #expect(s.count == shadow.count)
            }
        }
    }
}

@Suite("FixedList Tests")
struct FixedListTests {

    @Test("Fixed capacity, deterministic OOM, and indexing")
    func testFixedCapacityAndIndexing() {
        var arena = Arena(capacity: 8192)
        var array = FixedList<Int, 2>(in: &arena)

        let count0 = array.count
        let cap0 = array.capacity
        #expect(count0 == 0)
        #expect(cap0 == 2)

        array.append(1)
        array.append(2)
        let count2 = array.count
        #expect(count2 == 2)
        let full = array.isFull
        #expect(full)

        // At capacity: tryAppend fails deterministically with zero state change.
        let rejected = array.tryAppend(3)
        #expect(!rejected)
        let countStill = array.count
        #expect(countStill == 2)
        let capStill = array.capacity
        #expect(capStill == 2)

        let v0 = array[0]
        let v1 = array[1]
        #expect(v0 == 1)
        #expect(v1 == 2)
    }

    @Test("FixedList span views and in-place mutation")
    func testSpanViews() {
        var arena = Arena(capacity: 4096)
        var array = FixedList<Int, 4>(in: &arena)
        array.append(10)
        array.append(20)

        array.withMutableSpan { s in
            s[0] = 999
        }
        let v0 = array[0]
        #expect(v0 == 999)

        array.withSpan { s in
            #expect(s.count == 2)
            #expect(s[0] == 999)
            #expect(s[1] == 20)
        }
    }

    @Test("Model-based bounded operations property against shadow array")
    func testFixedListStateMachineProperty() async {
        let opsGen = Gen<[FixedListOp]>.fixedListOps(count: 15...60, maxIndex: 32, valueRange: -1000...1000)
        await propertyCheck(input: opsGen) { ops in
            var arena = Arena(capacity: 64 * 1024)
            var array = FixedList<Int, 128>(in: &arena)
            var shadow: [Int] = []

            for op in ops {
                switch op {
                case .append(let val):
                    // At most 60 ops: ceiling of 128 never reached, trapping append safe.
                    array.append(val)
                    shadow.append(val)
                case .tryAppend(let val):
                    if array.tryAppend(val) {
                        shadow.append(val)
                    }
                case .popLast:
                    let popped = array.popLast()
                    let expected = shadow.popLast()
                    #expect(popped == expected)
                case .update(let idx, let val):
                    if !shadow.isEmpty {
                        let validIdx = idx % shadow.count
                        array[validIdx] = val
                        shadow[validIdx] = val
                    }
                case .removeAll:
                    array.removeAll()
                    shadow.removeAll()
                }

                let count = array.count
                let isEmpty = array.isEmpty
                let capacity = array.capacity

                #expect(count == shadow.count)
                #expect(isEmpty == shadow.isEmpty)
                #expect(capacity == 128)

                for i in 0..<shadow.count {
                    let elem = array[i]
                    #expect(elem == shadow[i])
                }

                array.withSpan { span in
                    #expect(span.count == shadow.count)
                    for i in 0..<shadow.count {
                        #expect(span[i] == shadow[i])
                    }
                }
            }
        }
    }

    #if !Embedded
        @Test("FixedList with default system allocator")
        func testFixedListSystemAllocator() {
            var array = FixedList<Int, 8>()
            array.append(100)
            array.append(200)
            let count = array.count
            let v0 = array[0]
            let v1 = array[1]
            #expect(count == 2)
            #expect(v0 == 100)
            #expect(v1 == 200)
        }
    #endif

    @Test("Single upfront allocation, zero steady-state allocation")
    func testFixedListSingleAllocation() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            do {
                var array = FixedList<Int, 16>(allocator: alloc)
                #expect(boxPtr.pointee.allocs == 1, "Init must reserve the full buffer in one allocation")

                for i in 0..<16 {
                    let ok = array.tryAppend(i)
                    #expect(ok)
                }
                let full = array.isFull
                #expect(full)
                #expect(boxPtr.pointee.allocs == 1, "Steady-state inserts must not allocate")

                let rejected = array.tryAppend(999)
                #expect(!rejected)
                #expect(boxPtr.pointee.allocs == 1, "Rejected inserts must not allocate")

                array.removeAll()
                #expect(boxPtr.pointee.allocs == 1)
                #expect(boxPtr.pointee.frees == 0)
                let emptyAfterClear = array.isEmpty
                #expect(emptyAfterClear)

                let rk = array.tryAppend(1234)
                #expect(rk)
                #expect(boxPtr.pointee.allocs == 1)
            }
            #expect(boxPtr.pointee.frees == boxPtr.pointee.allocs, "Upfront buffer must be freed at deinit")
        }
    }

    @Test("Arena bump pointer frozen after init")
    func testFixedListArenaFrozen() {
        var arena = Arena(capacity: 4096)
        var array = FixedList<Int, 8>(in: &arena)
        let afterInit = arena.offset
        for i in 0..<8 {
            array.append(i * 10)
        }
        let afterFill = arena.offset
        #expect(afterFill == afterInit, "Steady state must not advance the bump pointer")
        let rejected = array.tryAppend(999)
        #expect(!rejected)
        let afterOverflow = arena.offset
        #expect(afterOverflow == afterInit, "Overflow must not allocate")
    }
}

@Suite("Array & ContiguousArray Span Bridge Tests")
struct ArraySpanTests {

    @Test("Standard Swift Array lends Span and MutableSpan")
    func testArrayBridges() {
        var standard = [1, 2, 3, 4]
        standard.withMutableSpan { s in
            s[0] = 77
        }
        #expect(standard[0] == 77)

        standard.withSpan { s in
            #expect(s.count == 4)
            #expect(s[0] == 77)
        }
    }

    @Test("ContiguousArray lends Span and MutableSpan")
    func testContiguousArrayBridges() {
        var contiguous: ContiguousArray<Int> = [5, 6, 7]
        contiguous.withMutableSpan { s in
            s[2] = 99
        }
        #expect(contiguous[2] == 99)

        contiguous.withSpan { s in
            #expect(s.count == 3)
            #expect(s[2] == 99)
        }
    }
}
