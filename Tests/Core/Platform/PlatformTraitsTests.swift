// Tests/Core/Platform/PlatformTraitsTests.swift

import Core
import Testing

@Suite("Platform Capability Traits Tests")
struct PlatformTraitsTests {

    @Test("PlatformTraits reflect active hosted environment")
    func testPlatformTraitsHostEnvironment() {
        #if canImport(Darwin) || os(Linux) || os(Windows)
            #expect(PlatformTraits.hasHostOS == true)
            #expect(PlatformTraits.hasVirtualMemory == true)
            #expect(PlatformTraits.hasThreads == true)
        #else
            #expect(PlatformTraits.hasHostOS == false)
            #expect(PlatformTraits.hasVirtualMemory == false)
            #expect(PlatformTraits.hasThreads == false)
        #endif
    }

    @Test("Allocator default resolves to system allocator on host")
    func testAllocatorDefaultOnHost() {
        if PlatformTraits.hasHostOS {
            let ptr = Allocator.default.allocate(bytes: 64, alignment: 16)
            #expect(ptr != nil)
            if let ptr {
                Allocator.default.deallocate(pointer: ptr, bytes: 64, alignment: 16)
            }
        }
    }

    @Test("Arena virtual reservation matches PlatformTraits capability")
    func testArenaVirtualReservationTrait() {
        if PlatformTraits.hasVirtualMemory {
            var arena = Arena(virtualReservation: 4096)
            #expect(arena.capacity >= 4096)
            let allocated = arena.allocateRaw(bytes: 128, alignment: 8)
            #expect(allocated != nil)
            #expect(arena.offset >= 128)
        }
    }
}
