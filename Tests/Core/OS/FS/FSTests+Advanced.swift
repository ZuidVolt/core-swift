// Tests/Core/OS/FS/FSTests+Advanced.swift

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


extension FileDescriptorTests {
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

internal func mockContextOpen(ctx: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: Int32, _: UInt32) -> Int32 {
    mockContextReceived = ctx
    return 88
}

internal func mockOpen(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: Int32, _: UInt32) -> Int32 {
    mockOpenCalled = true
    return 42
}
internal func mockClose(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
internal func mockRead(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, _: Int) -> Int { 0 }
internal func mockWrite(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int) -> Int {
    mockWriteCalled = true
    mockBytesWritten = count
    return count
}
internal func mockPRead(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, count: Int, _: Int64) -> Int
{
    count
}
internal func mockPWrite(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int, _: Int64) -> Int {
    count
}
internal func mockSeek(_: UnsafeMutableRawPointer?, _: Int32, off: Int64, _: Int32) -> Int64 { off }
internal func mockSync(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
internal func mockPipe(_: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, _: Int32) -> Int32 {
    fds?[0] = 10
    fds?[1] = 11
    return 0
}
internal func mockFlock(_: UnsafeMutableRawPointer?, _: Int32, _: Int32) -> Int32 { 0 }
internal func mockStat(
    _: UnsafeMutableRawPointer?,
    _: Int32,
    _: UnsafeMutablePointer<UInt64>?,
    _: UnsafeMutablePointer<UInt32>?,
    _: UnsafeMutablePointer<Int64>?,
    _: UnsafeMutablePointer<UInt64>?
) -> Int32 { 0 }
internal func mockTruncate(_: UnsafeMutableRawPointer?, _: Int32, _: Int64) -> Int32 { 0 }
internal func mockDuplicate(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 43 }
internal func mockIsNonBlocking(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 { 0 }
internal func mockSetNonBlocking(_: UnsafeMutableRawPointer?, _: Int32, _: Int32) -> Int32 { 0 }
internal func mockWritev(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeRawPointer?, count: Int32) -> Int {
    mockWritevCalled = true
    return Int(count * 10)
}
internal func mockReadv(_: UnsafeMutableRawPointer?, _: Int32, _: UnsafeMutableRawPointer?, count: Int32) -> Int {
    mockReadvCalled = true
    return Int(count * 10)
}
