// Tests/IO/VirtualIOPropertyTests.swift
//
// Property-based testing and cross-platform verification using VirtualIO backends.
// Simulates Darwin and Linux kernel behaviors in-memory with zero disk I/O strain.

import Core
import PropertyBased
import Testing

@Suite("Virtual IO Platform & Property-Based Tests")
struct VirtualIOPropertyTests: VerifiedSuite {
    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "PROP-VIO-CONCURRENT-01",
                behavior:
                    "multi-task concurrent file and socket operations on shared VirtualIO preserve data integrity",
                evidenceCount: { concurrentStressEvidenceCount() }),
            VerificationRequirement(
                id: "PROP-VIO-BLOCKEEMPTY-01",
                behavior: "blocking empty pipe/socket reads report wouldBlock across platforms and chunk faults",
                evidenceCount: { 2 * 4 }),
        ]
    }

    static func concurrentStressEvidenceCount() -> Int {
        8 * 50
    }

    // MARK: - Cross-Platform Errno Parity Properties

    @Test("Darwin and Linux wouldBlock errno translation property")
    func testWouldBlockPlatformParity() throws {
        // Darwin backend: EAGAIN is 35
        let darwinIO = VirtualIO.darwin()
        try FS.File.withBackend(darwinIO.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            var buf = [UInt8](repeating: 0, count: 8)
            var err: IO.Error?
            buf.withMutableByteSpan { span in
                do throws(IO.Error) {
                    _ = try pipe.readEnd.read(into: &span)
                } catch {
                    err = error
                }
            }
            #expect(err == .wouldBlock)
            #expect(darwinIO.lastErrno == 35)
        }

        // Linux backend: EAGAIN is 11
        let linuxIO = VirtualIO.linux()
        try FS.File.withBackend(linuxIO.makeBackend()) {
            let pipe = try IO.Pipe.make(nonBlocking: true)
            var buf = [UInt8](repeating: 0, count: 8)
            var err: IO.Error?
            buf.withMutableByteSpan { span in
                do throws(IO.Error) {
                    _ = try pipe.readEnd.read(into: &span)
                } catch {
                    err = error
                }
            }
            #expect(err == .wouldBlock)
            #expect(linuxIO.lastErrno == 11)
        }
    }

    @Test("Linux EDEADLK (35) does not misreport as wouldBlock on Linux backend")
    func testLinuxDeadlockErrnoDistinctness() throws {
        let linuxIO = VirtualIO.linux()
        try FS.File.withBackend(linuxIO.makeBackend()) {
            // Simulate Linux kernel returning errno 35 (EDEADLK)
            linuxIO.faultNextReadErrno = 35
            let fd = try FS.File.open(path: "file.txt", flags: [.readWrite, .create])
            var buf = [UInt8](repeating: 0, count: 4)
            var err: IO.Error?
            buf.withMutableByteSpan { span in
                do throws(IO.Error) {
                    _ = try fd.read(into: &span)
                } catch {
                    err = error
                }
            }
            // On Linux, 35 is EDEADLK, NOT .wouldBlock!
            #expect(err != .wouldBlock)
            #expect(err == .other(35))
        }
    }

    @Test("Fault injection: read failure recovery under simulated kernel EINTR")
    func testInterruptedReadRecovery() throws {
        let vIO = VirtualIO.darwin()
        try FS.File.withBackend(vIO.makeBackend()) {
            let fd = try FS.File.open(path: "test.txt", flags: [.readWrite, .create])
            let data: [UInt8] = [1, 2, 3, 4]
            try data.withByteSpan { span in
                _ = try fd.write(from: span)
            }
            _ = try fd.rewind()

            // Fault first read with EINTR (4). Our read loops automatically retry on EINTR!
            vIO.faultNextReadErrno = 4
            var buf = [UInt8](repeating: 0, count: 4)
            let bytesRead = try buf.withMutableByteSpan { span in
                try fd.read(into: &span)
            }
            #expect(bytesRead == 4)
            #expect(buf == data)
        }
    }

    // MARK: - Property-Based Roundtrip Tests

    @Test("Arbitrary byte array write-read roundtrip identity across Darwin and Linux")
    func testWriteReadRoundtripProperty() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 0...4096)

        await propertyCheck(input: bytesGen) { bytes in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                do {
                    try FS.File.withBackend(vIO.makeBackend()) {
                        let fd = try FS.File.open(path: "prop.bin", flags: [.readWrite, .create, .truncate])
                        if !bytes.isEmpty {
                            try bytes.withByteSpan { span in
                                try fd.writeAll(from: span)
                            }
                        }
                        _ = try fd.rewind()

                        var readBack = [UInt8](repeating: 0, count: bytes.count)
                        if !bytes.isEmpty {
                            try readBack.withMutableByteSpan { span in
                                try fd.readExact(into: &span)
                            }
                        }
                        #expect(readBack == bytes)
                    }
                } catch {
                    Issue.record("Failed write-read roundtrip for \(bytes.count) bytes on \(platform): \(error)")
                }
            }
        }
    }

    @Test("Seek identity property: offset + remaining == total file size")
    func testSeekIdentityProperty() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 1...2048)

        await propertyCheck(input: bytesGen) { bytes in
            guard !bytes.isEmpty else { return }
            let vIO = VirtualIO.linux()
            do {
                try FS.File.withBackend(vIO.makeBackend()) {
                    let fd = try FS.File.open(path: "seek.bin", flags: [.readWrite, .create])
                    try bytes.withByteSpan { span in
                        try fd.writeAll(from: span)
                    }

                    // Seek to arbitrary boundary within bounds
                    let seekTarget = Int64(bytes.count / 2)
                    let pos = try fd.seek(offset: seekTarget, whence: .start)
                    #expect(pos == seekTarget)
                    #expect(try fd.position == seekTarget)

                    let remainingCount = bytes.count - Int(seekTarget)
                    var readBack = [UInt8](repeating: 0, count: remainingCount)
                    try readBack.withMutableByteSpan { span in
                        try fd.readExact(into: &span)
                    }
                    let expectedSuffix = Array(bytes[Int(seekTarget)...])
                    #expect(readBack == expectedSuffix)
                }
            } catch {
                Issue.record("Seek property test failure: \(error)")
            }
        }
    }

    @Test("Positional pread does not alter descriptor cursor position")
    func testPreadOffsetInvariant() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 16...512)

        await propertyCheck(input: bytesGen) { bytes in
            guard bytes.count >= 8 else { return }
            let vIO = VirtualIO.darwin()
            do {
                try FS.File.withBackend(vIO.makeBackend()) {
                    let fd = try FS.File.open(path: "pread.bin", flags: [.readWrite, .create])
                    try bytes.withByteSpan { span in
                        try fd.writeAll(from: span)
                    }
                    _ = try fd.seek(offset: 8, whence: .start)
                    let posBefore = try fd.position

                    // Perform pread at offset 0
                    var head = [UInt8](repeating: 0, count: 4)
                    try head.withMutableByteSpan { span in
                        _ = try fd.pread(into: &span, offset: 0)
                    }
                    #expect(head == Array(bytes[0..<4]))

                    // Position must remain completely unchanged!
                    let posAfter = try fd.position
                    #expect(posBefore == posAfter)
                }
            } catch {
                Issue.record("Pread invariant failure: \(error)")
            }
        }
    }

    // MARK: - BufferedReader Chunked Stress Testing

    @Test("BufferedReader with simulated short-reads reproduces unbuffered stream exactness")
    func testBufferedReaderChunkedStress() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 1...2048)

        await propertyCheck(input: bytesGen) { bytes in
            // Test with tiny chunks (1, 3, 7 bytes) to force repeated fillBuf calls
            for chunkSize in [1, 3, 7] {
                let vIO = VirtualIO.linux()
                vIO.maxChunkSize = chunkSize

                do {
                    try FS.File.withBackend(vIO.makeBackend()) {
                        let fd = try FS.File.open(path: "buf.bin", flags: [.readWrite, .create])
                        try bytes.withByteSpan { span in
                            try fd.writeAll(from: span)
                        }
                        _ = try fd.rewind()

                        var reader = fd.buffered()
                        let readAllBytes = try reader.readAll()
                        #expect(readAllBytes == bytes)
                    }
                } catch {
                    Issue.record("BufferedReader chunked stress failure for chunk \(chunkSize): \(error)")
                }
            }
        }
    }

    // MARK: - OpenOptions Flags Invariants

    @Test("FS.Options boolean flags preserve sound FS.Flags bitset invariants")
    func testOpenOptionsInvariants() async {
        let optGen = Gen<FS.Options>.openOptions()

        await propertyCheck(input: optGen) { opts in
            let flags: FS.Flags = opts.flags

            if opts.readMode && (opts.writeMode || opts.appendMode) {
                #expect(flags.contains(.readWrite))
                #expect(!flags.contains(.readOnly))
                #expect(!flags.contains(.writeOnly))
            } else if opts.writeMode || opts.appendMode {
                #expect(flags.contains(.writeOnly))
                #expect(!flags.contains(.readOnly))
                #expect(!flags.contains(.readWrite))
            } else {
                #expect(flags.contains(.readOnly))
                #expect(!flags.contains(.writeOnly))
                #expect(!flags.contains(.readWrite))
            }

            if opts.createNewMode {
                #expect(flags.contains(.create))
                #expect(flags.contains(.exclusive))
            }

            if opts.truncateMode {
                #expect(flags.contains(.truncate))
            }

            if opts.appendMode {
                #expect(flags.contains(.append))
            }

            if opts.nonBlockingMode {
                #expect(flags.contains(.nonBlocking))
            }

            if opts.closeOnExecMode {
                #expect(flags.contains(.closeOnExec))
            }
        }
    }

    // MARK: - Multi-Task Concurrency Isolation

    @Test("Concurrent tasks running different VirtualIO backends execute in complete isolation without crosstalk")
    func testConcurrentBackendIsolation() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Task 1: Darwin backend verifying EAGAIN == 35
            group.addTask {
                let darwinIO = VirtualIO.darwin()
                try FS.File.withBackend(darwinIO.makeBackend()) {
                    for _ in 0..<50 {
                        let pipe = try IO.Pipe.make(nonBlocking: true)
                        var buf = [UInt8](repeating: 0, count: 4)
                        var err: IO.Error?
                        buf.withMutableByteSpan { span in
                            do throws(IO.Error) {
                                _ = try pipe.readEnd.read(into: &span)
                            } catch {
                                err = error
                            }
                        }
                        #expect(err == .wouldBlock)
                        #expect(darwinIO.lastErrno == 35)
                    }
                }
            }

            // Task 2: Linux backend verifying EAGAIN == 11
            group.addTask {
                let linuxIO = VirtualIO.linux()
                try FS.File.withBackend(linuxIO.makeBackend()) {
                    for _ in 0..<50 {
                        let pipe = try IO.Pipe.make(nonBlocking: true)
                        var buf = [UInt8](repeating: 0, count: 4)
                        var err: IO.Error?
                        buf.withMutableByteSpan { span in
                            do throws(IO.Error) {
                                _ = try pipe.readEnd.read(into: &span)
                            } catch {
                                err = error
                            }
                        }
                        #expect(err == .wouldBlock)
                        #expect(linuxIO.lastErrno == 11)
                    }
                }
            }

            // Task 3: Linux backend verifying errno 35 is EDEADLK, never wouldBlock
            group.addTask {
                let linuxIO = VirtualIO.linux()
                try FS.File.withBackend(linuxIO.makeBackend()) {
                    for _ in 0..<50 {
                        linuxIO.faultNextReadErrno = 35
                        let fd = try FS.File.open(path: "deadlk.txt", flags: [.readWrite, .create])
                        var buf = [UInt8](repeating: 0, count: 4)
                        var err: IO.Error?
                        buf.withMutableByteSpan { span in
                            do throws(IO.Error) {
                                _ = try fd.read(into: &span)
                            } catch {
                                err = error
                            }
                        }
                        #expect(err == .other(35))
                        #expect(err != .wouldBlock)
                    }
                }
            }

            // Task 4: Darwin virtual file data roundtrip
            group.addTask {
                let darwinIO = VirtualIO.darwin()
                try FS.File.withBackend(darwinIO.makeBackend()) {
                    let payload: [UInt8] = [10, 20, 30, 40, 50]
                    let fd = try FS.File.open(path: "darwin_task.bin", flags: [.readWrite, .create])
                    try payload.withByteSpan { span in
                        try fd.writeAll(from: span)
                    }
                    _ = try fd.rewind()
                    var readBack = [UInt8](repeating: 0, count: 5)
                    try readBack.withMutableByteSpan { span in
                        try fd.readExact(into: &span)
                    }
                    #expect(readBack == payload)
                }
            }

            // Task 5: Linux virtual file data roundtrip
            group.addTask {
                let linuxIO = VirtualIO.linux()
                try FS.File.withBackend(linuxIO.makeBackend()) {
                    let payload: [UInt8] = [99, 88, 77, 66, 55]
                    let fd = try FS.File.open(path: "linux_task.bin", flags: [.readWrite, .create])
                    try payload.withByteSpan { span in
                        try fd.writeAll(from: span)
                    }
                    _ = try fd.rewind()
                    var readBack = [UInt8](repeating: 0, count: 5)
                    try readBack.withMutableByteSpan { span in
                        try fd.readExact(into: &span)
                    }
                    #expect(readBack == payload)
                }
            }

            try await group.waitForAll()
        }
    }

    @Test("Blocking empty pipe reports wouldBlock across platforms and chunk faults (Dx1)")
    func testBlockingEmptyPipeWouldBlockMatrix() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            for chunk in [nil, 1, 7, 11] as [Int?] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = chunk
                let be = vio.makeBackend()
                var fds = [Int32](repeating: -1, count: 2)
                fds.withUnsafeMutableBufferPointer { ptr in
                    #expect(be.pipe(ptr.baseAddress, 0) == 0)
                }
                var byte: UInt8 = 0
                let n = withUnsafeMutableBytes(of: &byte) { be.read(fds[0], $0.baseAddress!, 1) }
                #expect(n == -1)
                #expect(
                    IO.Error.fromErrno(be.getErrno(), platform: platform == .darwin ? .darwin : .linux)
                        == .wouldBlock)
                _ = be.close(fds[0])
                _ = be.close(fds[1])
                #expect(vio.descriptors.isEmpty)
            }
        }
    }

    @Test("Pipe write-drain roundtrip under chunk faults stays exact (Dx1 regression guard)")
    func testPipeRoundtripUnderChunkFaults() async {
        await propertyCheck(input: Gen<[UInt8]>.ioBytes(sizeRange: 0...4096)) { bytes in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vio = VirtualIO(platform: platform)
                vio.maxChunkSize = 7
                do {
                    try FS.File.withBackend(vio.makeBackend()) {
                        let pipe = try IO.Pipe.make(nonBlocking: false)
                        try pipe.writeEnd.writeAll(from: bytes)
                        try pipe.writeEnd.close()
                        let back = try pipe.readEnd.readAll()
                        #expect(back == bytes)
                    }
                } catch {
                    Issue.record("Pipe roundtrip failed for \(bytes.count) bytes on \(platform): \(error)")
                }
                #expect(vio.descriptors.isEmpty)
            }
        }
    }

    @Test("Concurrent stress test on a single shared VirtualIO instance across tasks")
    func testSharedVirtualIOConcurrentStress() async throws {
        let sharedIO = VirtualIO()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for taskId in 0..<8 {
                group.addTask {
                    let backend = sharedIO.makeBackend()
                    for iter in 0..<50 {
                        // 1. Concurrent file open, write, read, seek, close
                        let path = "shared_\(taskId)_\(iter).txt"
                        path.withCString { cPath in
                            let fd = backend.openFile(cPath, flags: FS.Options.readWrite.create(true).flags, 0o644)
                            #expect(fd >= 0)
                            let data = [UInt8(taskId), UInt8(iter & 0xFF), 42]
                            _ = data.withUnsafeBytes { raw in
                                backend.write(fd, raw.baseAddress, raw.count)
                            }
                            _ = backend.seek(fd, 0, 0)
                            var readBuf = [UInt8](repeating: 0, count: 3)
                            let n = readBuf.withUnsafeMutableBytes { raw in
                                backend.read(fd, raw.baseAddress, raw.count)
                            }
                            #expect(n == 3)
                            #expect(readBuf == data)
                            _ = backend.close(fd)
                        }

                        // 2. Concurrent socketpair create, write, read, close
                        var fds: [Int32] = [-1, -1]
                        let spRet = backend.socketpair(1, 1, 0, 0, 0, &fds)
                        #expect(spRet == 0)
                        let sockMsg = [UInt8(0xAA), UInt8(taskId)]
                        _ = sockMsg.withUnsafeBytes { raw in
                            backend.write(fds[0], raw.baseAddress, raw.count)
                        }
                        var sockBuf = [UInt8](repeating: 0, count: 2)
                        let sn = sockBuf.withUnsafeMutableBytes { raw in
                            backend.read(fds[1], raw.baseAddress, raw.count)
                        }
                        #expect(sn == 2)
                        #expect(sockBuf == sockMsg)
                        _ = backend.close(fds[0])
                        _ = backend.close(fds[1])
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}
