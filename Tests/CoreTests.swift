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
}
