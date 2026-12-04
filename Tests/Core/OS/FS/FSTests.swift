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

    private func tempPath() -> String {
        let tempDir = NSTemporaryDirectory()
        return "\(tempDir)/core_fd_test_\(UUID().uuidString).tmp"
    }

    private func cleanup(_ path: String) {
        #if canImport(Darwin)
            _ = Darwin.unlink(path)
        #elseif canImport(Glibc)
            _ = Glibc.unlink(path)
        #elseif canImport(Musl)
            _ = Musl.unlink(path)
        #endif
    }

    private func withByteSpan<R>(_ array: [UInt8], _ body: (ByteSpan) throws -> R) rethrows -> R {
        try array.withUnsafeBufferPointer { buf in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    private func withMutableByteSpan<R>(_ array: inout [UInt8], _ body: (inout MutableByteSpan) throws -> R) rethrows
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

    @Test("Hot-path non-throwing tryWrite symmetry with tryRead")
    func testTryWrite() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let payload: [UInt8] = [100, 101, 102]
        withByteSpan(payload) { span in
            let res = fd.tryWrite(from: span)
            switch res {
            case .success(let written):
                #expect(written == 3)
            case .failure(let err):
                Issue.record("Unexpected tryWrite failure: \(err)")
            }
        }
        #expect(try fd.metadata().size == 3)
    }

    @Test("Direct UnsafeRawBufferPointer and UnsafeMutableRawBufferPointer conveniences")
    func testRawBufferPointerOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let message = "Freestanding Unsafe Raw Pointers"
        let data = Array(message.utf8)

        try data.withUnsafeBytes { rawBuf in
            let n = try fd.write(from: rawBuf)
            #expect(n == data.count)
        }

        _ = try fd.seek(offset: 0)

        var readBuffer = [UInt8](repeating: 0, count: data.count)
        try readBuffer.withUnsafeMutableBytes { rawBuf in
            try fd.readExact(into: rawBuf)
        }
        #expect(readBuffer == data)
    }

    @Test("Hosted Swift array read and write conveniences")
    func testArrayConveniences() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let arrayData: [UInt8] = [42, 43, 44, 45]

        let written = try fd.write(from: arrayData)
        #expect(written == 4)

        _ = try fd.seek(offset: 0)

        var readBack = [UInt8](repeating: 0, count: 4)
        let readCount = try fd.read(into: &readBack)
        #expect(readCount == 4)
        #expect(readBack == arrayData)
    }

    @Test("Fault-tolerant readOutcome and readExactOutcome diagnostics")
    func testOutcomeVariants() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let data: [UInt8] = [1, 2, 3, 4]
        _ = try fd.write(from: data)
        _ = try fd.seek(offset: 0)

        var readBuf = [UInt8](repeating: 0, count: 4)
        withMutableByteSpan(&readBuf) { span in
            let outcome = fd.readOutcome(into: &span)
            #expect(outcome.isPerfect)
            #expect(outcome.value == 4)
        }
        #expect(readBuf == data)

        // Reading past EOF returns 0 bytes and no faults
        var eofBuf = [UInt8](repeating: 0, count: 4)
        withMutableByteSpan(&eofBuf) { span in
            let outcome = fd.readOutcome(into: &span)
            #expect(outcome.isPerfect)
            #expect(outcome.value == 0)
        }

        // readExactOutcome past EOF preserves 0 bytes and records .unexpectedEOF
        withMutableByteSpan(&eofBuf) { span in
            let exactOutcome = fd.readExactOutcome(into: &span)
            #expect(!exactOutcome.isPerfect)
            #expect(exactOutcome.faults.contains(.unexpectedEOF))
        }
    }

    @Test("Scoped withOpen lifecycle guarantee")
    func testWithOpenScoped() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        try FS.File.withOpen(path: pathStr, flags: [.readWrite, .create]) { fd in
            let data: [UInt8] = [9, 8, 7]
            _ = try fd.write(from: data)
            #expect(try fd.metadata().size == 3)
        }

        // Verify file persisted and was closed
        let checkFd = try FS.File.open(path: pathStr, flags: .readOnly)
        #expect(try checkFd.metadata().size == 3)
    }

    @Test("ReadAll with Allocator: default and system procedural allocators")
    func testReadAllWithAllocator() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let sampleBytes: [UInt8] = (0..<128).map { UInt8($0) }
        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )
        try fd.writeAll(from: sampleBytes)
        _ = try fd.seek(offset: 0, whence: .start)

        // Read all into owned List<UInt8> using default allocator
        let list1 = try fd.readAll(allocator: .default)
        #expect(list1.count == 128)
        #expect(Array(list1) == sampleBytes)

        // Seek and read again using system procedural allocator
        _ = try fd.seek(offset: 0, whence: .start)
        let list2 = try fd.readAll(allocator: .system)
        #expect(list2.count == 128)
        #expect(Array(list2) == sampleBytes)

        // Test via borrowed file descriptor
        _ = try fd.seek(offset: 0, whence: .start)
        let list3 = try fd.asBorrowed().readAll(allocator: .default)
        #expect(list3.count == 128)
        #expect(Array(list3) == sampleBytes)
    }

    @Test("List<UInt8> I/O overloads: read, readExact, write, writeAll")
    func testListIOOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )

        // Write from List<UInt8>
        var writeList = List<UInt8>()
        for b in [10 as UInt8, 20, 30, 40, 50] {
            writeList.append(b)
        }
        let written = try fd.write(from: writeList)
        #expect(written == 5)

        var writeAllList = List<UInt8>()
        for b in [60 as UInt8, 70, 80] {
            writeAllList.append(b)
        }
        try fd.writeAll(from: writeAllList)

        // Seek to beginning
        _ = try fd.seek(offset: 0, whence: .start)

        // Read into List<UInt8> with maxBytes
        var readList = List<UInt8>()
        let nRead = try fd.read(into: &readList, maxBytes: 3)
        #expect(nRead == 3)
        #expect(readList.count == 3)
        #expect(Array(readList) == [10, 20, 30])

        // Read exact into List<UInt8>
        try fd.readExact(into: &readList, count: 5)
        #expect(readList.count == 8)
        #expect(Array(readList) == [10, 20, 30, 40, 50, 60, 70, 80])
    }

    @Test("StaticString and String write overloads")
    func testStringWrites() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )

        // Write StaticString
        try fd.writeAll(from: "GET / HTTP/1.1\r\n")

        // Write hosted String
        let header = String("Host: localhost\r\n\r\n")
        try fd.writeAll(from: header)

        // Read back all bytes directly as [UInt8]
        _ = try fd.seek(offset: 0, whence: .start)
        let allBytes = try fd.readAll()
        let resultString = String(decoding: allBytes, as: UTF8.self)
        #expect(resultString == "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")

        // Borrowed variant
        _ = try fd.seek(offset: 0, whence: .start)
        let borrowedBytes = try fd.asBorrowed().readAll()
        #expect(borrowedBytes == allBytes)
    }

    @Test("Outcome variants for List<UInt8> and [UInt8]")
    func testCollectionOutcomeVariants() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )
        let data: [UInt8] = [1, 2, 3, 4, 5]
        try fd.writeAll(from: data)
        _ = try fd.seek(offset: 0, whence: .start)

        // readOutcome into List<UInt8>
        var list = List<UInt8>()
        let outcomeList = fd.readOutcome(into: &list, maxBytes: 3)
        #expect(outcomeList.isPerfect)
        #expect(outcomeList.value == 3)
        #expect(list.count == 3)

        // readOutcome into [UInt8]
        var arr = [UInt8](repeating: 0, count: 2)
        let outcomeArr = fd.readOutcome(into: &arr)
        #expect(outcomeArr.isPerfect)
        #expect(outcomeArr.value == 2)
        #expect(arr == [4, 5])

        // readExact past EOF records fault (.unexpectedEOF)
        var eofArr = [UInt8](repeating: 0, count: 10)
        let eofOutcome = fd.readExactOutcome(into: &eofArr)
        #expect(!eofOutcome.isPerfect)
        #expect(eofOutcome.faults.contains(.unexpectedEOF))
    }

    @Test("FS and BorrowedFS typealiases with static one-shot read/write")
    func testFSStaticOneLiners() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Static write of String
        try FS.write(to: pathStr, contents: "{\"status\": \"ok\"}")

        // Static read to String
        let text: String = try FS.readString(from: pathStr)
        #expect(text == "{\"status\": \"ok\"}")

        // Static read to [UInt8]
        let bytes: [UInt8] = try FS.read(from: pathStr)
        #expect(bytes == Array("{\"status\": \"ok\"}".utf8))

        // Static read to List<UInt8>
        let list: List<UInt8> = try FS.File.read(from: pathStr, allocator: .default)
        #expect(Array(list) == Array("{\"status\": \"ok\"}".utf8))

        // BorrowedFS typealias check
        let fd = try FS.open(path: pathStr, flags: .readOnly)
        let borrowed: FS.BorrowedFile = fd.asBorrowed()
        #expect(try borrowed.metadata().size == 16)
    }

    @Test("Fluent FS.Options terminal .open(...) and createNew")
    func testOpenOptionsTerminalOpen() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Atomic create-new via fluent builder terminal .open()
        let fd = try FS.Options().read().write().createNew().open(path: pathStr)
        #expect(try fd.position == 0)
        try fd.writeAll(from: "fluent")
        #expect(try fd.position == 6)

        // Attempting createNew again on the same path must fail
        #expect(throws: IO.Error.self) {
            _ = try FS.Options().createNew().open(path: pathStr)
        }
    }

    @Test("Cursor position property matches stream_position / offsetInFile")
    func testPositionProperty() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.open(path: pathStr, flags: [.readWrite, .create])
        #expect(try fd.position == 0)

        try fd.writeAll(from: "0123456789")
        #expect(try fd.position == 10)

        _ = try fd.seek(offset: 4, whence: .start)
        #expect(try fd.position == 4)

        var buf = [UInt8](repeating: 0, count: 2)
        _ = try fd.read(into: &buf)
        #expect(try fd.position == 6)
        #expect(buf == [UInt8(ascii: "4"), UInt8(ascii: "5")])
    }

    @Test("Line-by-line reading: readLine(into:) and readLine() -> String?")
    func testLineReading() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Write multi-line text with Unix and Windows newlines
        try FS.write(to: pathStr, contents: "First line\nSecond line\r\nThird line without trailing newline")

        let fd = try FS.open(path: pathStr, flags: .readOnly)
        var reader = fd.buffered()

        // String readLine()
        let line1 = try reader.readLine(strippingNewline: true)
        #expect(line1 == "First line")

        let line2 = try reader.readLine(strippingNewline: true)
        #expect(line2 == "Second line")

        let line3 = try reader.readLine(strippingNewline: true)
        #expect(line3 == "Third line without trailing newline")

        let lineEof = try reader.readLine(strippingNewline: true)
        #expect(lineEof == nil)

        // Reset and test List<UInt8> variant with a fresh buffered reader
        _ = try fd.seek(offset: 0, whence: .start)
        var reader2 = fd.buffered()
        var list1 = List<UInt8>()
        let has1 = try reader2.readLine(into: &list1, strippingNewline: true)
        #expect(has1 == true)
        #expect(String(decoding: Array(list1), as: UTF8.self) == "First line")

        var list2 = List<UInt8>()
        let has2 = try reader2.readLine(into: &list2, strippingNewline: true)
        #expect(has2 == true)
        #expect(String(decoding: Array(list2), as: UTF8.self) == "Second line")

        var list3 = List<UInt8>()
        let has3 = try reader2.readLine(into: &list3, strippingNewline: true)
        #expect(has3 == true)
        #expect(String(decoding: Array(list3), as: UTF8.self) == "Third line without trailing newline")

        var listEof = List<UInt8>()
        let hasEof = try reader2.readLine(into: &listEof, strippingNewline: true)
        #expect(hasEof == false)
        let isEofEmpty = listEof.isEmpty
        #expect(isEofEmpty)
    }

    @Test("Seeking parity: rewind(), seekToEnd(), and seek(toOffset:)")
    func testSeekingParity() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        try fd.writeAll(from: "0123456789")

        // seekToEnd() should return the file length (10)
        let endPos = try fd.seekToEnd()
        #expect(endPos == 10)
        let curPos = try fd.position
        #expect(curPos == 10)

        // rewind() should return to beginning (0)
        let rewoundPos = try fd.rewind()
        #expect(rewoundPos == 0)
        let rewoundCurPos = try fd.position
        #expect(rewoundCurPos == 0)

        // seek(toOffset:) jumps to exact offset
        let midPos = try fd.seek(toOffset: 5)
        #expect(midPos == 5)
        var slice = [UInt8](repeating: 0, count: 5)
        _ = try fd.read(into: &slice)
        #expect(String(decoding: slice, as: UTF8.self) == "56789")
    }

    @Test("StringSpan first-class I/O: write, writeAll, pwrite, and readStringSpan")
    func testStringSpanIntegration() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Test FS.Options.open(path: StringSpan) and FS.open(path: StringSpan)
        try pathStr.withStringSpan { pathSpan in
            let fd = try FS.Options().read().write().create().open(path: pathSpan)

            // write(from: StringSpan) and writeAll(from: StringSpan)
            try "Hello, ".withStringSpan { s in
                let n = try fd.write(from: s)
                #expect(n == 7)
            }
            try "World!".withStringSpan { s in
                try fd.writeAll(from: s)
            }

            // pwrite(from: StringSpan, offset:) without moving cursor
            try "Swift!".withStringSpan { s in
                let pw = try fd.pwrite(from: s, offset: 7)
                #expect(pw == 6)
            }

            // Verify content with readStringSpan in an Arena
            var arena = Arena(capacity: 1024)
            defer { arena.reset() }
            _ = try fd.rewind()
            let readText = try fd.readStringSpan(into: &arena) { span in
                span.toString()
            }
            #expect(readText == "Hello, Swift!")
        }

        // Test static FS.write with StringSpan
        let pathStr2 = tempPath()
        defer { cleanup(pathStr2) }
        try pathStr2.withStringSpan { pathSpan in
            try "Static StringSpan payload".withStringSpan { payload in
                try FS.File.write(to: pathSpan, contents: payload)
            }
        }
        let readBack = try FS.readString(from: pathStr2)
        #expect(readBack == "Static StringSpan payload")
    }

    @Test("Positional I/O (pread / pwrite) overloads for List, StaticString, [UInt8], and String")
    func testPositionalIOOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        try fd.writeAll(from: "AAAAABBBBBCCCCCDDDDD")

        // pwrite with StaticString at offset 5
        let nStatic = try fd.pwrite(from: "XXXXX", offset: 5)
        #expect(nStatic == 5)

        // pwrite with List<UInt8> at offset 10
        var listPayload = List<UInt8>()
        listPayload.append(contentsOf: "YYYYY".utf8)
        let nList = try fd.pwrite(from: listPayload, offset: 10)
        #expect(nList == 5)

        // pwrite with String at offset 15
        let nStr = try fd.pwrite(from: "ZZZZZ", offset: 15)
        #expect(nStr == 5)

        // Verify file offset was not altered by pwrite
        let pos = try fd.position
        #expect(pos == 20)

        // pread into List<UInt8>
        var readList = List<UInt8>()
        let nPreadList = try fd.pread(into: &readList, maxBytes: 5, offset: 5)
        #expect(nPreadList == 5)
        #expect(String(decoding: Array(readList), as: UTF8.self) == "XXXXX")

        // pread into [UInt8]
        var readArr = [UInt8](repeating: 0, count: 5)
        let nPreadArr = try fd.pread(into: &readArr, offset: 10)
        #expect(nPreadArr == 5)
        #expect(String(decoding: readArr, as: UTF8.self) == "YYYYY")

        // Entire content check
        let full = try fd.readString()
        #expect(full == "")  // because position is at 20 (EOF)
        try fd.rewind()
        let fullContent = try fd.readString()
        #expect(fullContent == "AAAAAXXXXXYYYYYZZZZZ")
    }

    @Test("Generalized vectored writev and mock backend verification")
    func testGeneralizedVectoredIO() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let s1: [UInt8] = Array("PART1|".utf8)
        let s2: [UInt8] = Array("PART2|".utf8)
        let s3: [UInt8] = Array("PART3|".utf8)

        // Test multi-buffer writev([UnsafeRawBufferPointer])
        try s1.withUnsafeBytes { b1 in
            try s2.withUnsafeBytes { b2 in
                try s3.withUnsafeBytes { b3 in
                    let written = try fd.writev([b1, b2, b3])
                    #expect(written == 18)
                }
            }
        }

        // Test 3-span readv
        try fd.rewind()
        var r1 = [UInt8](repeating: 0, count: 6)
        var r2 = [UInt8](repeating: 0, count: 6)
        var r3 = [UInt8](repeating: 0, count: 6)
        try withMutableByteSpan(&r1) { mr1 in
            try withMutableByteSpan(&r2) { mr2 in
                try withMutableByteSpan(&r3) { mr3 in
                    let totalRead = try fd.readv(into: &mr1, &mr2, &mr3)
                    #expect(totalRead == 18)
                }
            }
        }
        #expect(r1 == s1)
        #expect(r2 == s2)
        #expect(r3 == s3)

        // Verify mock backend intercepts writev and readv
        mockWritevCalled = false
        mockReadvCalled = false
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
            let mockFd = try FS.File.open(path: "test.txt", flags: .readWrite)
            try withByteSpan(s1) { b1 in
                try withByteSpan(s2) { b2 in
                    let res = try mockFd.writev(b1, b2)
                    #expect(res == 20)  // count (2) * 10
                    #expect(mockWritevCalled)
                }
            }
            var m1 = [UInt8](repeating: 0, count: 6)
            var m2 = [UInt8](repeating: 0, count: 6)
            try withMutableByteSpan(&m1) { mr1 in
                try withMutableByteSpan(&m2) { mr2 in
                    let r = try mockFd.readv(into: &mr1, &mr2)
                    #expect(r == 20)  // count (2) * 10
                    #expect(mockReadvCalled)
                }
            }
        }
    }

    @Test("Cross-platform errno mapping correctness and other(Int32) fallback")
    func testErrnoMappingSoundness() {
        #expect(IO.Error.fromErrno(2) == .notFound)
        #expect(IO.Error.fromErrno(4) == .interrupted)
        #expect(IO.Error.fromErrno(5) == .ioFailure)
        #expect(IO.Error.fromErrno(9) == .invalidDescriptor)
        #expect(IO.Error.fromErrno(32) == .brokenPipe)

        #if canImport(Darwin)
            #expect(IO.Error.fromErrno(35) == .wouldBlock)
        #elseif canImport(Glibc) || canImport(Musl)
            #expect(IO.Error.fromErrno(11) == .wouldBlock)
        #endif

        #expect(IO.Error.fromErrno(999) == .other(999))
    }

    @Test("FS.Options write() produces writeOnly and avoids readWrite promotion")
    func testOpenOptionsStrictWriteFlags() {
        let writeOpt = FS.Options().write()
        #expect(writeOpt.flags.contains(.writeOnly))
        #expect(!writeOpt.flags.contains(.readWrite))
        #expect(!writeOpt.flags.contains(.readOnly))

        let readOpt = FS.Options().read()
        #expect(readOpt.flags.contains(.readOnly))
        #expect(!readOpt.flags.contains(.writeOnly))
        #expect(!readOpt.flags.contains(.readWrite))

        let rwOpt = FS.Options().read().write()
        #expect(rwOpt.flags.contains(.readWrite))

        let appendOpt = FS.Options().append()
        #expect(appendOpt.flags.contains(.writeOnly))
        #expect(appendOpt.flags.contains(.append))
        #expect(!appendOpt.flags.contains(.readWrite))

        let staticWriteOnly = FS.Options.writeOnly
        #expect(staticWriteOnly.flags.contains(.writeOnly))
        #expect(!staticWriteOnly.flags.contains(.readWrite))
    }

    @Test("FS.Lock non-escapable guard and explicit unlock")
    func testFileLockRAIIAndExplicitUnlock() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(path: pathStr, flags: [.readWrite, .create])
        var lock = try fd.lock(operation: .shared)
        let lockedBefore = lock.isLocked
        #expect(lockedBefore)
        try lock.unlock()
        let lockedAfter = lock.isLocked
        #expect(!lockedAfter)

        // Scoped withLock RAII unlock
        var executed = false
        try fd.withLock(operation: .shared) {
            executed = true
        }
        #expect(executed)
    }

    @Test("Stack-allocated IO.Pipe.make() communication")
    func testStackPipeMake() throws {
        let pipe = try IO.Pipe.make(nonBlocking: true)
        let msg = [UInt8]("pipe test message".utf8)
        try withByteSpan(msg) { span in
            let written = try pipe.writeEnd.write(from: span)
            #expect(written == msg.count)
        }

        var readBuf = [UInt8](repeating: 0, count: msg.count)
        try withMutableByteSpan(&readBuf) { span in
            let n = try pipe.readEnd.read(into: &span)
            #expect(n == msg.count)
        }
        #expect(readBuf == msg)
    }

    @Test("FS.Metadata modifiedTime UnixMoment bridge")
    func testFileMetadataModifiedTimeBridge() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(path: pathStr, flags: [.readWrite, .create])
        let meta = try fd.metadata()
        #expect(meta.modifiedTime.epochNanos == meta.modifiedNanos)
        #expect(meta.modifiedTime.epochSeconds > 0)
    }

    @Test("Zero-heap BufferedReader: byte, span, line, and string reads")
    func testBufferedReaderCapabilities() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let testContent = "First Line\nSecond Line\nFinal Chunk"
        let writeFd = try FS.File.open(path: pathStr, flags: [.readWrite, .create])
        try writeFd.writeAll(from: testContent)
        _ = try writeFd.rewind()

        var reader = writeFd.buffered()
        #expect(reader.capacity == 4096)
        #expect(reader.bufferedBytes == 0)

        // Read first line
        let line1 = try reader.readLine()
        #expect(line1 == "First Line\n")

        // Read single byte
        let nextByte = try reader.readByte()
        #expect(nextByte == UInt8(ascii: "S"))

        // Read second line remainder with strippingNewline: true
        let line2Remainder = try reader.readLine(strippingNewline: true)
        #expect(line2Remainder == "econd Line")

        // Read remaining string
        let remaining = try reader.readString()
        #expect(remaining == "Final Chunk")

        // EOF check
        let eofByte = try reader.readByte()
        #expect(eofByte == nil)
        let eofLine = try reader.readLine()
        #expect(eofLine == nil)

        // Test freestanding readAll(into: inout List<UInt8>) and readAll(into: inout Arena)
        _ = try writeFd.rewind()
        var reader2 = writeFd.buffered()
        var fullList = List<UInt8>()
        let bytesSlurped = try reader2.readAll(into: &fullList)
        #expect(bytesSlurped == testContent.utf8.count)
        #expect(String(decoding: Array(fullList), as: UTF8.self) == testContent)

        _ = try writeFd.rewind()
        var reader3 = writeFd.buffered()
        var arena = Arena(capacity: 4096)
        let arenaBuf = try reader3.readAll(into: &arena)
        #expect(arenaBuf.count == testContent.utf8.count)
        #expect(String(decoding: arenaBuf, as: UTF8.self) == testContent)
    }

    @Test("IO.Backend passes context pointer to C hooks")
    func testIOBackendContextForwarding() throws {
        mockContextReceived = nil
        let dummyContext = UnsafeMutableRawPointer(bitPattern: 0xDEAD_BEEF)

        let backendWithContext = IO.Backend(
            open: mockContextOpen,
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
            readv: mockReadv,
            context: dummyContext
        )

        try FS.File.withBackend(backendWithContext) {
            let fd = try FS.File.open(path: "ctx.txt", flags: .readWrite)
            #expect(fd.rawFd == 88)
            #expect(mockContextReceived == dummyContext)
        }
    }

    @Test("Backwards-compatibility aliases: FS.File, FS, BorrowedFS, IO.Pipe, FS.Lock, IO.Error")
    func testBackwardsCompatibilityAliases() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        do {
            let fd: FS.File = try FS.File.create(path: pathStr)
            let borrowed: FS.BorrowedFile = fd.asBorrowed()
            #expect(borrowed.rawFd == fd.rawFd)
            try fd.writeAll(from: "Alias check")
        }

        do {
            let fd2: FS.File = try FS.open(path: pathStr, flags: FS.Flags.readOnly)
            let borrowed2: FS.BorrowedFile = fd2.asBorrowed()
            #expect(borrowed2.rawFd == fd2.rawFd)
        }

        let pipe: IO.Pipe = try IO.Pipe.make()
        #expect(pipe.readEnd.rawFd >= 0)
        #expect(pipe.writeEnd.rawFd >= 0)

        let opts: FS.Options = FS.Options.readWrite
        #expect(opts.flags.contains(FS.Flags.readWrite))

        let err: IO.Error = .unexpectedEOF
        #expect(err == IO.Error.unexpectedEOF)

        let backend: IO.Backend = IO.Backend(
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
        #expect(backend.platform == IO.Platform.current)
    }

    #if !Embedded
        @Test("Thread-safe FS.File.defaultBackend concurrent access under Mutex")
        func testThreadSafeDefaultBackend() async {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        let b = FS.File.defaultBackend
                        _ = b.platform
                    }
                }
            }
        }

        @Test("Async non-blocking IO.Pipe streaming with ReactorDriver")
        func testAsyncPipeStreaming() async throws {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            let payload: [UInt8] = Array(0..<128).map { UInt8($0) }

            let producer = Task {
                try await pipe.write(from: payload)
            }

            var received: [UInt8] = [UInt8](repeating: 0, count: 128)
            let bytesRead = try await pipe.read(into: &received)
            #expect(bytesRead == 128)
            #expect(received == payload)

            _ = try await producer.value
        }

        @Test("Async non-blocking FS.File readAsync and writeAsync on pipe descriptors")
        func testAsyncFileStreamingOnPipe() async throws {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            let testData: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80]

            let writerTask = Task {
                try await pipe.writeEnd.writeAsync(from: testData)
            }

            var readBuffer = [UInt8](repeating: 0, count: 8)
            let n = try await pipe.readEnd.readAsync(into: &readBuffer)
            #expect(n == 8)
            #expect(readBuffer == testData)

            _ = try await writerTask.value
        }

        @Test("AsyncLineSequence streaming lines across non-blocking IO.Pipe")
        func testAsyncLineSequenceOnPipe() async throws {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            let linesToSend = [
                "Hello, World!",
                "Fast zero-allocation systems runtime",
                "Third line with trailing newline",
                "Final unterminated line",
            ]
            let rawPayload = linesToSend.joined(separator: "\n")
            let payloadBytes = Array(rawPayload.utf8)

            // Write all lines and close writeEnd to signal EOF
            _ = try await pipe.write(from: payloadBytes)
            try pipe.writeEnd.close()

            var receivedLines: [String] = []
            for try await line in pipe.readEnd.lines() {
                receivedLines.append(line)
            }

            #expect(receivedLines == linesToSend)
        }

        @Test("AsyncLineSequence streaming lines across non-blocking Net.Socket pair with CRLF")
        func testAsyncLineSequenceOnSocket() async throws {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
            let messages = [
                "GET /index.html HTTP/1.1",
                "Host: localhost",
                "Connection: close",
            ]
            let wireData = Array(messages.joined(separator: "\r\n").utf8)

            // Send all messages and half-close write direction
            _ = try await pair.first.write(from: wireData)
            try pair.first.shutdown(how: .write)

            var received: [String] = []
            for try await line in pair.second.lines() {
                received.append(line)
            }

            #expect(received == messages)
        }

        @Test("FS.withBlockingIO executes file operations on dedicated worker pool")
        func testWithBlockingIO() async throws {
            let path = tempPath()
            defer { cleanup(path) }

            let writtenCount = try await FS.withBlockingIO {
                let file = try FS.File.open(
                    path: path,
                    flags: [.create, .writeOnly, .truncate],
                    permissions: .defaultFile
                )
                let testPayload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
                try file.writeAll(from: testPayload)
                return testPayload.count
            }
            #expect(writtenCount == 10)

            let readBytes = try await FS.withBlockingIO {
                let file = try FS.File.open(path: path, flags: .readOnly)
                var buffer = [UInt8](repeating: 0, count: 10)
                try file.readExact(into: &buffer)
                return buffer
            }
            #expect(readBytes == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        }
    #endif
}

// File-scope state and C-convention hooks for deterministic mock testing
nonisolated(unsafe) var mockOpenCalled = false
nonisolated(unsafe) var mockWriteCalled = false
nonisolated(unsafe) var mockBytesWritten = 0
nonisolated(unsafe) var mockWritevCalled = false
nonisolated(unsafe) var mockReadvCalled = false
nonisolated(unsafe) var mockContextReceived: UnsafeMutableRawPointer? = nil

private func mockContextOpen(ctx: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: Int32, _: UInt32) -> Int32 {
    mockContextReceived = ctx
    return 88
}

private func mockOpen(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: Int32, _: UInt32) -> Int32 {
    mockOpenCalled = true
    return 42
}
private func mockClose(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
private func mockRead(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, _: Int) -> Int { 0 }
private func mockWrite(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int) -> Int {
    mockWriteCalled = true
    mockBytesWritten = count
    return count
}
private func mockPRead(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, count: Int, _: Int64) -> Int
{
    count
}
private func mockPWrite(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int, _: Int64) -> Int {
    count
}
private func mockSeek(_: UnsafeMutableRawPointer?, _: Int32, off: Int64, _: Int32) -> Int64 { off }
private func mockSync(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
private func mockPipe(_: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, _: Int32) -> Int32 {
    fds?[0] = 10
    fds?[1] = 11
    return 0
}
private func mockFlock(_: UnsafeMutableRawPointer?, _: Int32, _: Int32) -> Int32 { 0 }
private func mockStat(
    _: UnsafeMutableRawPointer?,
    _: Int32,
    _: UnsafeMutablePointer<UInt64>?,
    _: UnsafeMutablePointer<UInt32>?,
    _: UnsafeMutablePointer<Int64>?
) -> Int32 { 0 }
private func mockTruncate(_: UnsafeMutableRawPointer?, _: Int32, _: Int64) -> Int32 { 0 }
private func mockDuplicate(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 43 }
private func mockIsNonBlocking(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
private func mockSetNonBlocking(_: UnsafeMutableRawPointer?, _: Int32, _: Int32) -> Int32 { 0 }
private func mockWritev(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int32) -> Int {
    mockWritevCalled = true
    return Int(count * 10)
}
private func mockReadv(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, count: Int32) -> Int {
    mockReadvCalled = true
    return Int(count * 10)
}
