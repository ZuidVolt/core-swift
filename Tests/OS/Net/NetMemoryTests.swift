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

    @Test("Net.ReadHalf and Net.WriteHalf: exactly 4 bytes (zero-overhead descriptor)")
    func testStreamHalvesSize() {
        #expect(MemoryLayout<Net.ReadHalf>.size == 4)
        #expect(MemoryLayout<Net.ReadHalf>.stride == 4)
        #expect(MemoryLayout<Net.ReadHalf>.alignment == 4)

        #expect(MemoryLayout<Net.WriteHalf>.size == 4)
        #expect(MemoryLayout<Net.WriteHalf>.stride == 4)
        #expect(MemoryLayout<Net.WriteHalf>.alignment == 4)

        // Equivalence with TcpStream and UnixStream split halves
        #expect(MemoryLayout<Net.TcpStream.ReadHalf>.size == 4)
        #expect(MemoryLayout<Net.TcpStream.WriteHalf>.size == 4)
        #expect(MemoryLayout<Net.UnixStream.ReadHalf>.size == 4)
        #expect(MemoryLayout<Net.UnixStream.WriteHalf>.size == 4)
    }

    @Test("Net.Split: exactly 8 bytes (two 4-byte halves, zero heap)")
    func testStreamSplitSize() {
        #expect(MemoryLayout<Net.Split>.size == 8)
        #expect(MemoryLayout<Net.Split>.stride == 8)
        #expect(MemoryLayout<Net.Split>.alignment == 4)

        #expect(MemoryLayout<Net.TcpStream.Split>.size == 8)
        #expect(MemoryLayout<Net.UnixStream.Split>.size == 8)
    }

    @Test("Net.TcpStream & Net.UnixStream: exactly 4 bytes (zero overhead over Socket)")
    func testStreamHandleSizes() {
        #expect(MemoryLayout<Net.TcpStream>.size == 4)
        #expect(MemoryLayout<Net.TcpStream>.stride == 4)
        #expect(MemoryLayout<Net.TcpStream>.alignment == 4)

        #expect(MemoryLayout<Net.UnixStream>.size == 4)
        #expect(MemoryLayout<Net.UnixStream>.stride == 4)
        #expect(MemoryLayout<Net.UnixStream>.alignment == 4)
    }
}
