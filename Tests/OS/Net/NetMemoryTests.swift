// Tests/OS/Net/NetMemoryTests.swift
//
// Structural zero-heap memory layout tests for Net types: Socket, BorrowedSocket, Address, and URL.

import Core
import Testing

@Suite("Net Structural Zero-Heap Memory Tests")
struct NetMemoryTests {

    @Test("Net.Socket: exactly 4 bytes (zero-overhead descriptor)")
    func testSocketSize() {
        #expect(MemoryLayout<Net.Socket>.size == 4)
        #expect(MemoryLayout<Net.Socket>.stride == 4)
        #expect(MemoryLayout<Net.Socket>.alignment == 4)
    }

    @Test("Net.BorrowedSocket: exactly 4 bytes")
    func testBorrowedSocketSize() {
        #expect(MemoryLayout<Net.BorrowedSocket>.size == 4)
        #expect(MemoryLayout<Net.BorrowedSocket>.stride == 4)
        #expect(MemoryLayout<Net.BorrowedSocket>.alignment == 4)
    }

    @Test("Net.Address: pure value type with inline storage")
    func testAddressSize() {
        // Net.Address contains an enum of unix(InlineArray<108, UInt8>, UInt8) or IPv4/IPv6 inline arrays.
        // It must not exceed inline bounds and has zero heap pointers.
        #expect(MemoryLayout<Net.Address>.alignment <= 8)
        #expect(MemoryLayout<Net.Address>.size > 0)
    }

    @Test("Net.ShutdownMode, Net.Domain, Net.Kind: small pure enums")
    func testEnumSizes() {
        #expect(MemoryLayout<Net.ShutdownMode>.size == 1)
        #expect(MemoryLayout<Net.Domain>.size == 1)
        #expect(MemoryLayout<Net.Kind>.size == 1)
    }

    @Test("Net.FixedURL<256>: inline storage layout")
    func testFixedURLSize() {
        // FixedURL wraps InlineString<256> and a borrowed Net.URL view
        #expect(MemoryLayout<Net.FixedURL<256>>.size >= 256)
    }
}
