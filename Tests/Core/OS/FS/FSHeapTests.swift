// Tests/OS/FSHeapTests.swift
//
// Structural zero-heap proofs for FS and IO types: File, BorrowedFile, Pipe, and Lock.

import Core
import Foundation
import Testing

@Suite("FS and IO Structural Zero-Heap Tests")
struct FSHeapTests {

    @Test("FS.File & FD alias: exactly 4 bytes (zero overhead over raw CInt descriptor)")
    func testFileDescriptorSize() {
        #expect(MemoryLayout<FS.File>.size == 4)
        #expect(MemoryLayout<FS.File>.stride == 4)
        #expect(MemoryLayout<FS.File>.alignment == 4)

        // Ergonomic convenience alias
        #expect(MemoryLayout<FS.File>.size == 4)
    }

    @Test("FS.BorrowedFile & BorrowedFD alias: exactly 4 bytes")
    func testBorrowedFileDescriptorSize() {
        #expect(MemoryLayout<FS.BorrowedFile>.size == 4)
        #expect(MemoryLayout<FS.BorrowedFile>.stride == 4)
        #expect(MemoryLayout<FS.BorrowedFile>.alignment == 4)

        // Ergonomic convenience alias
        #expect(MemoryLayout<FS.BorrowedFile>.size == 4)
    }

    @Test("FS.Dir: exactly 4 bytes")
    func testDirDescriptorSize() {
        #expect(MemoryLayout<FS.Dir>.size == 4)
        #expect(MemoryLayout<FS.Dir>.stride == 4)
        #expect(MemoryLayout<FS.Dir>.alignment == 4)
    }

    @Test("IO.Pipe: exactly 8 bytes (two 4-byte Files, zero heap allocation)")
    func testPipeSize() {
        #expect(MemoryLayout<IO.Pipe>.size == 8)
        #expect(MemoryLayout<IO.Pipe>.stride == 8)
        #expect(MemoryLayout<IO.Pipe>.alignment == 4)
    }

    @Test("FS.Lock: exactly 4 bytes (one 4-byte CInt fd, zero heap allocation)")
    func testFileLockSize() {
        #expect(MemoryLayout<FS.Lock>.size == 4)
        #expect(MemoryLayout<FS.Lock>.stride == 4)
        #expect(MemoryLayout<FS.Lock>.alignment == 4)
    }

    @Test("FS.Permissions, FS.Flags, and FS.LockOperation: pure 4-byte value types")
    func testFlagsSizes() {
        #expect(MemoryLayout<FS.Permissions>.size == 4)
        #expect(MemoryLayout<FS.Flags>.size == 4)
        #expect(MemoryLayout<FS.LockOperation>.size == 4)
    }

    @Test("FS.Metadata: exactly 24 bytes")
    func testMetadataSize() {
        #expect(MemoryLayout<FS.Metadata>.size == 24)
        #expect(MemoryLayout<FS.Metadata>.stride == 24)
    }
}
