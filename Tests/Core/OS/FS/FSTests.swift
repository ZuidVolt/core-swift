import Core
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("FS Tests", .serialized)
struct FileDescriptorTests {

    func tempPath() -> String {
        let tempDir = NSTemporaryDirectory()
        return "\(tempDir)/core_fd_test_\(UUID().uuidString).tmp"
    }

    func cleanup(_ path: String) {
        #if canImport(Darwin)
            _ = Darwin.unlink(path)
        #elseif canImport(Glibc)
            _ = Glibc.unlink(path)
        #elseif canImport(Musl)
            _ = Musl.unlink(path)
        #endif
    }

    func withByteSpan<R>(_ array: [UInt8], _ body: (ByteSpan) throws -> R) rethrows -> R {
        try array.withUnsafeBufferPointer { buf in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    func withMutableByteSpan<R>(_ array: inout [UInt8], _ body: (inout MutableByteSpan) throws -> R) rethrows
        -> R
    {
        try array.withUnsafeMutableBufferPointer { buf in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            return try body(&span)
        }
    }

    @Test("Memory layout: exactly 4 bytes (zero overhead over raw CInt)")
    func testMemoryLayout() {
        #expect(MemoryLayout<FS.File>.size == 4)
        #expect(MemoryLayout<FS.File>.stride == 4)
        #expect(MemoryLayout<FS.BorrowedFile>.size == 4)
        #expect(MemoryLayout<FS.BorrowedFile>.stride == 4)
        #expect(MemoryLayout<IO.Pipe>.size == 8)
        #expect(MemoryLayout<IO.Pipe>.stride == 8)
        #expect(MemoryLayout<FS.Lock>.size == 4)
        #expect(MemoryLayout<FS.Lock>.stride == 4)
        #expect(MemoryLayout<FS.Metadata>.size == 24)
        #expect(MemoryLayout<FS.Metadata>.stride == 24)
    }

    @Test("Standard streams are immortal FS.BorrowedFile handles")
    func testStandardStreams() {
        let stdin = FS.File.standardInput
        let stdout = FS.File.standardOutput
        let stderr = FS.File.standardError

        #expect(stdin.rawFd == 0)
        #expect(stdout.rawFd == 1)
        #expect(stderr.rawFd == 2)
    }

    @Test("Open, create, write, seek, read roundtrip")
    func testOpenCreateWriteRead() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let rawBytes: [UInt8] = Array("Hello, Odin & Rust!".utf8)

        // Open/create file using hosted String path
        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate],
            permissions: 0o644
        )

        // Write data
        try withByteSpan(rawBytes) { writeSpan in
            let written = try fd.write(from: writeSpan)
            #expect(written == writeSpan.count)
        }

        // Seek back to start
        let offset = try fd.seek(offset: 0, whence: .start)
        #expect(offset == 0)

        // Read data back
        var readBack = [UInt8](repeating: 0, count: rawBytes.count)
        try withMutableByteSpan(&readBack) { mutSpan in
            let bytesRead = try fd.read(into: &mutSpan)
            #expect(bytesRead == rawBytes.count)
        }
        #expect(readBack == rawBytes)

        // EOF read should return strictly 0
        try withMutableByteSpan(&readBack) { mutSpan in
            let eof = try fd.read(into: &mutSpan)
            #expect(eof == 0)
        }
    }

    @Test("Fluent FS.Options builder parity")
    func testOpenOptions() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let options = FS.Options.readWrite
            .create()
            .truncate()
            .permissions(0o600)

        let fd = try FS.File.open(
            path: pathStr,
            options: options
        )

        let data: [UInt8] = [1, 2, 3, 4, 5]
        try withByteSpan(data) { span in
            let written = try fd.write(from: span)
            #expect(written == 5)
        }
    }

    @Test("tryRead returns Result<Int, IO.Error> without throwing")
    func testTryRead() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)

        let payload: [UInt8] = Array("Result Reactor".utf8)
        try withByteSpan(payload) { span in
            _ = try fd.write(from: span)
        }
        _ = try fd.seek(offset: 0)

        var readBuffer = [UInt8](repeating: 0, count: payload.count)
        withMutableByteSpan(&readBuffer) { mutSpan in
            let result = fd.tryRead(into: &mutSpan)
            switch result {
            case .success(let n):
                #expect(n == payload.count)
            case .failure(let err):
                Issue.record("Expected success, got error \(err)")
            }
        }
        #expect(readBuffer == payload)

        // EOF tryRead
        withMutableByteSpan(&readBuffer) { mutSpan in
            let eofResult = fd.tryRead(into: &mutSpan)
            switch eofResult {
            case .success(let n):
                #expect(n == 0)
            case .failure(let err):
                Issue.record("Expected EOF 0, got error \(err)")
            }
        }
    }

    @Test("Positional pread and pwrite out-of-order without moving file offset")
    func testPositionalIO() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)

        let b1: [UInt8] = Array("FIRST".utf8)
        let b2: [UInt8] = Array("SECOND".utf8)

        // Write "SECOND" at offset 10
        try withByteSpan(b2) { span in
            let w2 = try fd.pwrite(from: span, offset: 10)
            #expect(w2 == 6)
        }

        // Write "FIRST" at offset 0
        try withByteSpan(b1) { span in
            let w1 = try fd.pwrite(from: span, offset: 0)
            #expect(w1 == 5)
        }

        // Verify file offset is still 0
        let cur = try fd.seek(offset: 0, whence: .current)
        #expect(cur == 0)

        // Read "SECOND" from offset 10
        var read2 = [UInt8](repeating: 0, count: 6)
        try withMutableByteSpan(&read2) { mut2 in
            let r2 = try fd.pread(into: &mut2, offset: 10)
            #expect(r2 == 6)
        }
        #expect(read2 == b2)

        // Read "FIRST" from offset 0
        var read1 = [UInt8](repeating: 0, count: 5)
        try withMutableByteSpan(&read1) { mut1 in
            let r1 = try fd.pread(into: &mut1, offset: 0)
            #expect(r1 == 5)
        }
        #expect(read1 == b1)
    }

    @Test("Vectored writev (2, 3, 4 spans) and readv")
    func testVectoredIO() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)

        let s1: [UInt8] = Array("HEAD|".utf8)
        let s2: [UInt8] = Array("BODY|".utf8)
        let s3: [UInt8] = Array("TAIL|".utf8)
        let s4: [UInt8] = Array("END|".utf8)

        try withByteSpan(s1) { b1 in
            try withByteSpan(s2) { b2 in
                let w2 = try fd.writev(b1, b2)
                #expect(w2 == 10)
            }
        }

        try withByteSpan(s1) { b1 in
            try withByteSpan(s2) { b2 in
                try withByteSpan(s3) { b3 in
                    let w3 = try fd.writev(b1, b2, b3)
                    #expect(w3 == 15)
                }
            }
        }

        try withByteSpan(s1) { b1 in
            try withByteSpan(s2) { b2 in
                try withByteSpan(s3) { b3 in
                    try withByteSpan(s4) { b4 in
                        let w4 = try fd.writev(b1, b2, b3, b4)
                        #expect(w4 == 19)
                    }
                }
            }
        }

        // Seek to beginning
        _ = try fd.seek(offset: 0)

        // 2-span readv
        var r1 = [UInt8](repeating: 0, count: 5)
        var r2 = [UInt8](repeating: 0, count: 5)
        try withMutableByteSpan(&r1) { mr1 in
            try withMutableByteSpan(&r2) { mr2 in
                let totalRead = try fd.readv(into: &mr1, &mr2)
                #expect(totalRead == 10)
            }
        }
        #expect(r1 == s1)
        #expect(r2 == s2)
    }

    @Test("Whole-file readAll into Arena, List, and InlineByteBuffer")
    func testReadAllSuite() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)

        // Generate 5000 bytes (exceeds single 4096 chunk)
        var sourceBytes = [UInt8](repeating: 0, count: 5000)
        for i in 0..<5000 {
            sourceBytes[i] = UInt8(i & 0xFF)
        }
        try withByteSpan(sourceBytes) { span in
            try fd.writeAll(from: span)
        }

        // 1. readAll into Arena via UnsafeBufferPointer
        _ = try fd.seek(offset: 0)
        var arena = Arena(capacity: 65536)
        let arenaBuf = try fd.readAll(into: &arena)
        #expect(arenaBuf.count == 5000)
        #expect(Array(arenaBuf) == sourceBytes)

        // 2. readAll into Arena via scoped ByteSpan closure
        _ = try fd.seek(offset: 0)
        var arena2 = Arena(capacity: 65536)
        try fd.readAll(into: &arena2) { span in
            #expect(span.count == 5000)
            #expect(span[0] == 0)
            #expect(span[4999] == UInt8(4999 & 0xFF))
        }

        // 3. readAll into List<UInt8>
        _ = try fd.seek(offset: 0)
        var list = List<UInt8>()
        let listCount = try fd.readAll(into: &list)
        #expect(listCount == 5000)
        #expect(list.count == 5000)
        #expect(list[0] == 0)
        #expect(list[4999] == UInt8(4999 & 0xFF))

        // 4. readAll into InlineByteBuffer<8192>
        _ = try fd.seek(offset: 0)
        var inlineBuf = InlineByteBuffer<8192>()
        let inlineCount = try fd.readAll(into: &inlineBuf)
        #expect(inlineCount == 5000)
        #expect(inlineBuf.count == 5000)
        #expect(inlineBuf.asSpan()[0] == 0)
        #expect(inlineBuf.asSpan()[4999] == UInt8(4999 & 0xFF))
    }

    @Test("FS.Lock RAII and withLock scoping")
    func testFileLock() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd1 = try FS.File.create(path: pathStr)

        // withLock execution
        var executed = false
        try fd1.withLock(operation: .exclusive) {
            executed = true
        }
        #expect(executed)

        // Explicit RAII lock guard
        var fileLock = try fd1.lock(operation: .exclusive)
        try fileLock.unlock()
    }

    @Test("IO.Pipe.make() bidirectional interprocess/thread communication")
    func testPipeCommunication() throws {
        let pipe = try IO.Pipe.make()

        let message: [UInt8] = Array("IO.Pipe Ping Pong".utf8)
        try withByteSpan(message) { writeSpan in
            try pipe.writeEnd.writeAll(from: writeSpan)
        }

        var received = [UInt8](repeating: 0, count: message.count)
        try withMutableByteSpan(&received) { mutSpan in
            let readCount = try pipe.readEnd.read(into: &mutSpan)
            #expect(readCount == message.count)
        }
        #expect(received == message)
    }

    @Test("Deterministic mock IO.Backend testing with FS.File.withBackend")
    func testMockBackend() throws {
        mockOpenCalled = false
        mockWriteCalled = false
        mockBytesWritten = 0

        let mockBackend = IO.Backend(
            open: mockOpen,
            close: mockClose,
            read: mockRead,
            write: mockWrite,
            pread: mockPRead,
            pwrite: mockPWrite,
            seek: mockSeek,
            sync: mockSync,
            pipe: mockPipe,
            flock: mockFlock,
            stat: mockStat,
            truncate: mockTruncate,
            duplicate: mockDuplicate,
            isNonBlocking: mockIsNonBlocking,
            setNonBlocking: mockSetNonBlocking,
            writev: mockWritev,
            readv: mockReadv
        )

        try FS.File.withBackend(mockBackend) {
            let fd = try FS.File.open(path: "mock.txt", flags: .readWrite)
            #expect(fd.rawFd == 42)
            #expect(mockOpenCalled)

            let testData: [UInt8] = [10, 20, 30]
            try withByteSpan(testData) { span in
                let n = try fd.write(from: span)
                #expect(n == 3)
            }
            #expect(mockWriteCalled)
            #expect(mockBytesWritten == 3)

            let pipe = try IO.Pipe.make()
            #expect(pipe.readEnd.rawFd == 10)
            #expect(pipe.writeEnd.rawFd == 11)
        }

        // Verify backend was restored back to host POSIX backend (mock was not invoked)
        mockOpenCalled = false
        let pathStr = tempPath()
        defer { cleanup(pathStr) }
        let realFd = try FS.File.create(path: pathStr)
        #expect(!mockOpenCalled)
        #expect(realFd.rawFd != 42)
    }

    @Test("FS.Metadata query via fstat (size, fileType, permissions, timestamps)")
    func testFileMetadata() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate],
            permissions: 0o644
        )
        let payload: [UInt8] = Array("1234567890".utf8)
        try withByteSpan(payload) { span in
            _ = try fd.write(from: span)
        }

        let meta = try fd.metadata()
        #expect(meta.size == 10)
        #expect(meta.isFile)
        #expect(!meta.isDirectory)
        #expect(!meta.isPipe)
        #expect(meta.fileType == .regular)
        #expect(meta.permissions.rawValue == 0o644)
        #expect(meta.modifiedNanos > 0)
    }

    @Test("File truncation and extension via ftruncate")
    func testFileTruncate() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        #expect(try fd.metadata().size == 0)

        // Expand to 1024 bytes
        try fd.truncate(to: 1024)
        #expect(try fd.metadata().size == 1024)

        // Shrink to 50 bytes
        try fd.truncate(to: 50)
        #expect(try fd.metadata().size == 50)
    }

    @Test("Descriptor duplication via F_DUPFS_CLOEXEC with independent scope and shared offset")
    func testFileDuplicate() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd1 = try FS.File.create(path: pathStr)
        let fd2 = try fd1.duplicate()
        #expect(fd2.rawFd != fd1.rawFd)
        #expect(fd2.rawFd >= 0)

        let data: [UInt8] = [65, 66, 67]  // "ABC"
        try withByteSpan(data) { span in
            _ = try fd1.write(from: span)
        }

        let pos2 = try fd2.seek(offset: 0, whence: .current)
        #expect(pos2 == 3)
    }

    @Test("Runtime non-blocking toggle and EAGAIN / wouldBlock error handling")
    func testNonBlockingToggle() throws {
        let pipe = try IO.Pipe.make()
        #expect(try !pipe.readEnd.isNonBlocking)

        try pipe.readEnd.setNonBlocking(true)
        #expect(try pipe.readEnd.isNonBlocking)

        var readBuf = [UInt8](repeating: 0, count: 16)
        readBuf.withUnsafeMutableBufferPointer { buf in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            let res = pipe.readEnd.tryRead(into: &span)
            switch res {
            case .success(let n):
                Issue.record("Expected wouldBlock, got \(n) bytes")
            case .failure(let err):
                #expect(err == .wouldBlock)
            }
        }

        try pipe.readEnd.setNonBlocking(false)
        #expect(try !pipe.readEnd.isNonBlocking)
    }

    @Test("Guaranteed exact buffer reading with readExact")
    func testReadExact() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let data: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        try withByteSpan(data) { span in
            _ = try fd.write(from: span)
        }
        _ = try fd.seek(offset: 0)

        var dest = [UInt8](repeating: 0, count: 8)
        try withMutableByteSpan(&dest) { span in
            try fd.readExact(into: &span)
        }
        #expect(dest == data)

        // Attempting to read more than remaining should throw unexpectedEOF
        var extra = [UInt8](repeating: 0, count: 4)
        #expect(throws: IO.Error.unexpectedEOF) {
            try withMutableByteSpan(&extra) { span in
                try fd.readExact(into: &span)
            }
        }
    }

}
