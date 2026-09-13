// Tests/IO/FileDescriptorHeapTests.swift
//
// Structural zero-heap proofs for FileDescriptor, BorrowedFileDescriptor, Pipe, and FileLock.

import Core
import Foundation
import Testing

@Suite("FileDescriptor Structural Zero-Heap Tests")
struct FileDescriptorHeapTests {

    @Test("FileDescriptor: exactly 4 bytes (zero overhead over raw CInt descriptor)")
    func testFileDescriptorSize() {
        // CInt is 4 bytes. FileDescriptor holds rawFd and nothing else.
        // A heap reference (such as an ARC reference counter or box) would require 8 or 16 additional bytes.
        #expect(MemoryLayout<FileDescriptor>.size == 4)
        #expect(MemoryLayout<FileDescriptor>.stride == 4)
        #expect(MemoryLayout<FileDescriptor>.alignment == 4)
    }

    @Test("BorrowedFileDescriptor: exactly 4 bytes (zero overhead over raw CInt descriptor)")
    func testBorrowedFileDescriptorSize() {
        #expect(MemoryLayout<BorrowedFileDescriptor>.size == 4)
        #expect(MemoryLayout<BorrowedFileDescriptor>.stride == 4)
        #expect(MemoryLayout<BorrowedFileDescriptor>.alignment == 4)
    }

    @Test("Pipe: exactly 8 bytes (two 4-byte FileDescriptors, zero heap allocation)")
    func testPipeSize() {
        #expect(MemoryLayout<Core.Pipe>.size == 8)
        #expect(MemoryLayout<Core.Pipe>.stride == 8)
        #expect(MemoryLayout<Core.Pipe>.alignment == 4)
    }

    @Test("FileLock: exactly 4 bytes (one 4-byte CInt fd, zero heap allocation)")
    func testFileLockSize() {
        #expect(MemoryLayout<FileLock>.size == 4)
        #expect(MemoryLayout<FileLock>.stride == 4)
        #expect(MemoryLayout<FileLock>.alignment == 4)
    }

    @Test("FilePermissions and OpenFlags: pure value types without heap allocations")
    func testFlagsSizes() {
        #expect(MemoryLayout<FilePermissions>.size == 4)
        #expect(MemoryLayout<OpenFlags>.size == 4)
        #expect(MemoryLayout<LockOperation>.size == 4)
    }
}
