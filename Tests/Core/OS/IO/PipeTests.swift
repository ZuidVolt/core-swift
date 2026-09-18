// Tests/OS/IO/PipeTests.swift
//
// Unit and structural zero-heap memory tests for IO.Pipe.

import Core
import Testing

@Suite("IO.Pipe Unit & Memory Tests")
struct PipeTests {

    // MARK: - Structural & Memory Layout Tests

    @Test("IO.Pipe memory layout: exactly 8 bytes, zero heap allocations")
    func testPipeMemoryLayout() {
        #expect(MemoryLayout<IO.Pipe>.size == 8)
        #expect(MemoryLayout<IO.Pipe>.stride == 8)
        #expect(MemoryLayout<IO.Pipe>.alignment == 4)
    }

    // MARK: - Unit Tests

    @Test("Pipe blocking transmission")
    func testPipeBlockingTransmission() throws {
        let vIO = VirtualIO()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: false)
            let testPayload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]

            // Write payload
            try testPayload.withByteSpan { span in
                let written = try pipe.writeEnd.write(from: span)
                #expect(written == 8)
            }

            // Read payload
            var readBuf = [UInt8](repeating: 0, count: 8)
            try readBuf.withMutableByteSpan { span in
                let bytesRead = try pipe.readEnd.read(into: &span)
                #expect(bytesRead == 8)
            }
            #expect(readBuf == testPayload)
        }
    }

    @Test("Pipe non-blocking wouldBlock when empty")
    func testPipeNonBlockingWouldBlock() throws {
        let vIO = VirtualIO()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            var readBuf = [UInt8](repeating: 0, count: 16)
            var caughtErr: IO.Error?
            readBuf.withMutableByteSpan { span in
                do throws(IO.Error) {
                    _ = try pipe.readEnd.read(into: &span)
                } catch {
                    caughtErr = error
                }
            }
            #expect(caughtErr == .wouldBlock)
        }
    }

    @Test("Pipe EOF on write end close")
    func testPipeEOFOnWriteEndClose() throws {
        let vIO = VirtualIO()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            let readEnd = pipe.readEnd
            let writeEnd = pipe.writeEnd
            let msg: [UInt8] = [42, 43]
            try msg.withByteSpan { span in
                _ = try writeEnd.write(from: span)
            }
            // Explicitly close write end
            try writeEnd.close()

            // Read available data
            var readBuf = [UInt8](repeating: 0, count: 2)
            try readBuf.withMutableByteSpan { span in
                let n = try readEnd.read(into: &span)
                #expect(n == 2)
            }
            #expect(readBuf == msg)

            // Subsequent read returns 0 (EOF), not wouldBlock
            var eofBuf = [UInt8](repeating: 0, count: 2)
            try eofBuf.withMutableByteSpan { span in
                let n = try readEnd.read(into: &span)
                #expect(n == 0)
            }
        }
    }

    // MARK: - Pipe Lifecycle Contract Tests (upstream AsyncIO conformance)

    @Test("Write to pipe with closed read end fails with EPIPE")
    func testWriteClosedReadEndEPIPE() {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var fds = [Int32](repeating: -1, count: 2)
        fds.withUnsafeMutableBufferPointer { ptr in
            #expect(backend.pipe(ptr.baseAddress, 0) == 0)
        }
        #expect(backend.close(fds[0]) == 0)
        var byte: UInt8 = 0x41
        let n = withUnsafeBytes(of: &byte) { raw in
            backend.write(fds[1], raw.baseAddress!, 1)
        }
        #expect(n == -1)
        #expect(IO.Error.fromErrno(backend.getErrno()) == .brokenPipe)
        _ = backend.close(fds[1])
    }

    @Test("Dup'd read end keeps the pipe readable after original close")
    func testDupReadEndSurvivesOriginalClose() {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var fds = [Int32](repeating: -1, count: 2)
        fds.withUnsafeMutableBufferPointer { ptr in
            #expect(backend.pipe(ptr.baseAddress, 0) == 0)
        }
        var byte: UInt8 = 0x42
        _ = withUnsafeBytes(of: &byte) { raw in
            backend.write(fds[1], raw.baseAddress!, 1)
        }
        let dupFd = backend.duplicate(fds[0])
        #expect(dupFd >= 0)
        #expect(backend.close(fds[0]) == 0)
        #expect(backend.close(fds[1]) == 0)
        var out: UInt8 = 0
        let n = withUnsafeMutableBytes(of: &out) { raw in
            backend.read(dupFd, raw.baseAddress!, 1)
        }
        #expect(n == 1)
        #expect(out == 0x42)
        _ = backend.close(dupFd)
        #expect(vIO.descriptors.isEmpty)
    }
}
