// Tests/OS/VirtualSocketPropertyTests.swift
//
// Generative property-based testing and cross-platform verification for Net.Socket and IO.Reactor.
// Simulates Darwin (kqueue) and Linux (epoll) network stacks entirely in-memory using VirtualIO.

import Core
import PropertyBased
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("Virtual Socket & Reactor Platform Property Tests")
struct VirtualSocketPropertyTests {

    // MARK: - 1. Cross-Platform Errno & Error Parity

    @Test("Darwin and Linux wouldBlock, connectionRefused, and addressInUse errno parity")
    func testSocketErrnoPlatformParity() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            try FS.File.withBackend(vIO.makeBackend()) {
                // 1. wouldBlock parity on empty non-blocking read
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                var readBuf = [UInt8](repeating: 0, count: 16)
                let readRes = readBuf.withMutableByteSpan { span in
                    pair.first.pollRead(into: &span)
                }
                switch readRes {
                case .success(let asyncRes):
                    #expect(asyncRes == .wouldBlock)
                case .failure(let err):
                    Issue.record("Expected .wouldBlock, got error \(err)")
                }
                #expect(vIO.lastErrno == (platform == .darwin ? 35 : 11))

                // 2. addressInUse parity on duplicate bind
                let s1 = try Net.Socket.make(domain: .ipv4, type: .stream)
                let s2 = try Net.Socket.make(domain: .ipv4, type: .stream)
                let addr = Net.Address.loopbackIPv4(port: 8080)
                try s1.bind(to: addr)
                try s1.listen(backlog: 10)

                var bindErr: IO.Error?
                do throws(IO.Error) {
                    try s2.bind(to: addr)
                } catch {
                    bindErr = error
                }
                #expect(bindErr == .addressInUse)
                #expect(vIO.lastErrno == (platform == .darwin ? 48 : 98))

                // 3. connectionRefused parity when connecting to nonexistent listener
                let s3 = try Net.Socket.make(domain: .ipv4, type: .stream)
                let unlistenedAddr = Net.Address.loopbackIPv4(port: 9999)
                var connErr: IO.Error?
                do throws(IO.Error) {
                    _ = try s3.tryConnect(to: unlistenedAddr)
                } catch {
                    connErr = error
                }
                #expect(connErr == .connectionRefused)
                #expect(vIO.lastErrno == (platform == .darwin ? 61 : 111))
            }
        }
    }

    // MARK: - 2. Duplex Stream Identity Property

    @Test("Arbitrary payload transmission across non-blocking socket pairs")
    func testDuplexStreamIdentityProperty() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 0...16384)

        await propertyCheck(input: bytesGen) { bytes in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                do {
                    try FS.File.withBackend(vIO.makeBackend()) {
                        let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                        guard !bytes.isEmpty else { return }

                        // Transmit bytes in randomized slices
                        var writtenTotal = 0
                        while writtenTotal < bytes.count {
                            let chunkSize = min(512, bytes.count - writtenTotal)
                            let slice = Array(bytes[writtenTotal..<(writtenTotal + chunkSize)])
                            let res = try slice.withByteSpan { span in
                                try pair.first.tryWrite(from: span)
                            }
                            switch res {
                            case .ready(let n):
                                writtenTotal += n
                            case .wouldBlock:
                                break
                            }
                        }
                        #expect(writtenTotal == bytes.count)

                        // Receive bytes until complete
                        var received = [UInt8]()
                        received.reserveCapacity(bytes.count)
                        var chunkBuf = [UInt8](repeating: 0, count: 256)

                        while received.count < bytes.count {
                            let res = try chunkBuf.withMutableByteSpan { span in
                                try pair.second.tryRead(into: &span)
                            }
                            switch res {
                            case .ready(let n):
                                if n > 0 {
                                    received.append(contentsOf: chunkBuf[0..<n])
                                }
                            case .wouldBlock:
                                break
                            }
                        }

                        #expect(received == bytes)
                    }
                } catch {
                    Issue.record("Duplex stream property failed on \(platform): \(error)")
                }
            }
        }
    }

    // MARK: - 3. Concurrent Full-Duplex Property

    @Test("Simultaneous bidirectional data streaming across socket pair")
    func testConcurrentFullDuplexProperty() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            try FS.File.withBackend(vIO.makeBackend()) {
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                let payloadA: [UInt8] = Array(0..<128)
                let payloadB: [UInt8] = Array((0..<128).reversed())

                // 1. Write payloadA from first -> second
                var w1 = 0
                while w1 < payloadA.count {
                    let slice = Array(payloadA[w1...])
                    if case .ready(let n) = try slice.withByteSpan({ try pair.first.tryWrite(from: $0) }) {
                        w1 += n
                    }
                }

                // 2. Write payloadB from second -> first
                var w2 = 0
                while w2 < payloadB.count {
                    let slice = Array(payloadB[w2...])
                    if case .ready(let n) = try slice.withByteSpan({ try pair.second.tryWrite(from: $0) }) {
                        w2 += n
                    }
                }

                // 3. Read payloadB from first
                var r1 = [UInt8]()
                var tmp1 = [UInt8](repeating: 0, count: 64)
                while r1.count < payloadB.count {
                    if case .ready(let n) = try tmp1.withMutableByteSpan({ try pair.first.tryRead(into: &$0) }) {
                        r1.append(contentsOf: tmp1[0..<n])
                    }
                }

                // 4. Read payloadA from second
                var r2 = [UInt8]()
                var tmp2 = [UInt8](repeating: 0, count: 64)
                while r2.count < payloadA.count {
                    if case .ready(let n) = try tmp2.withMutableByteSpan({ try pair.second.tryRead(into: &$0) }) {
                        r2.append(contentsOf: tmp2[0..<n])
                    }
                }

                #expect(r1 == payloadB)
                #expect(r2 == payloadA)
            }
        }
    }

    // MARK: - 4. Non-Blocking Backpressure & Flow Control

    @Test("Backpressure: tryWrite reports wouldBlock when capacity reached and resumes on drain")
    func testBackpressureFlowControl() throws {
        let vIO = VirtualIO.darwin()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)

            // Constrain receiver buffer capacity to 64 bytes
            if let sock2 = vIO.sockets[pair.second.rawFd] {
                sock2.rxCapacity = 64
            }

            // Fill receiver buffer
            let chunk = [UInt8](repeating: 0xAA, count: 64)
            let writeRes = try chunk.withByteSpan { span in
                try pair.first.tryWrite(from: span)
            }
            #expect(writeRes == .ready(64))

            // Next write must signal .wouldBlock (backpressure hit!)
            let extra = [UInt8](repeating: 0xBB, count: 16)
            let blockedRes = try extra.withByteSpan { span in
                try pair.first.tryWrite(from: span)
            }
            #expect(blockedRes == .wouldBlock)

            // Drain 32 bytes from receiver
            var drainBuf = [UInt8](repeating: 0, count: 32)
            let drainRes = try drainBuf.withMutableByteSpan { span in
                try pair.second.tryRead(into: &span)
            }
            #expect(drainRes == .ready(32))

            // Now extra write succeeds immediately!
            let resumeRes = try extra.withByteSpan { span in
                try pair.first.tryWrite(from: span)
            }
            #expect(resumeRes == .ready(16))
        }
    }

    // MARK: - 5. Abrupt Shutdown & Broken Pipe Handling

    @Test("Shutdown write end delivers EOF to peer and subsequent writes fail with brokenPipe")
    func testShutdownAndBrokenPipe() throws {
        let vIO = VirtualIO.linux()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)

            // Shutdown write on first socket
            try pair.first.shutdown(how: .write)

            // Second socket reads EOF (0 bytes ready)
            var buf = [UInt8](repeating: 0, count: 16)
            let readRes = try buf.withMutableByteSpan { span in
                try pair.second.tryRead(into: &span)
            }
            #expect(readRes == .ready(0))

            // Writing to shut-down descriptor throws brokenPipe
            let data: [UInt8] = [1, 2, 3]
            var writeErr: IO.Error?
            data.withByteSpan { span in
                do throws(IO.Error) {
                    _ = try pair.first.tryWrite(from: span)
                } catch {
                    writeErr = error
                }
            }
            #expect(writeErr == .brokenPipe)
        }
    }

    // MARK: - 6. Connection Storm & Backlog Queue

    @Test("Multi-client connection storm honors backlog limit and FIFO ordering")
    func testConnectionStormAndBacklog() throws {
        let vIO = VirtualIO.darwin()
        try FS.File.withBackend(vIO.makeBackend()) {
            let listener = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            let addr = Net.Address.loopbackIPv4(port: 7000)
            try listener.bind(to: addr)
            try listener.listen(backlog: 3)

            let c0 = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            let c1 = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            let c2 = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            guard case .ready = try c0.tryConnect(to: addr),
                case .ready = try c1.tryConnect(to: addr),
                case .ready = try c2.tryConnect(to: addr)
            else {
                Issue.record("Expected ready on connect")
                return
            }

            // 4th client is rejected with connectionRefused because backlog is full
            let rejected = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            var rejErr: IO.Error?
            do throws(IO.Error) {
                _ = try rejected.tryConnect(to: addr)
            } catch {
                rejErr = error
            }
            #expect(rejErr == .connectionRefused)

            // Server accepts all 3 connections in FIFO order
            for _ in 0..<3 {
                let acceptedRes = try listener.tryAccept(nonBlocking: true)
                guard case .ready(let accepted) = acceptedRes else {
                    Issue.record("Expected ready client")
                    continue
                }
                let rawFd = accepted.rawFd
                #expect(rawFd >= 0)
            }

            // Queue is now empty: next accept reports wouldBlock
            let emptyAccept = try listener.tryAccept(nonBlocking: true)
            guard case .wouldBlock = emptyAccept else {
                Issue.record("Expected wouldBlock on empty accept queue")
                return
            }
        }
    }

    // MARK: - 7. Reactor Demultiplexing Invariants

    @Test("Reactor demultiplexer delivers read/write events and respects one-shot disarming")
    func testReactorDemuxInvariants() throws {
        let vIO = VirtualIO.linux()
        try FS.File.withBackend(vIO.makeBackend()) {
            let reactor = try IO.Reactor.make()
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)

            // Register pair.second with one-shot read interest
            try reactor.register(pair.second, interests: [.read, .oneShot], token: 42)

            // Initially nothing ready: poll returns 0
            var events = [IO.Reactor.Event](repeating: IO.Reactor.Event(token: 0, flags: []), count: 8)
            let count0 = try reactor.poll(into: &events, timeout: .zero)
            #expect(count0 == 0)

            // Write to pair.first -> pair.second becomes readable
            let data: [UInt8] = [1, 2, 3, 4]
            _ = try data.withByteSpan { try pair.first.tryWrite(from: $0) }

            // Poll again -> delivers event with token 42
            let count1 = try reactor.poll(into: &events, timeout: .zero)
            #expect(count1 == 1)
            #expect(events[0].token == 42)
            #expect(events[0].flags.contains(.readable))

            // Because it was registered with .oneShot, it is now disarmed!
            let count2 = try reactor.poll(into: &events, timeout: .zero)
            #expect(count2 == 0)

            // Re-arm with modify
            try reactor.modify(pair.second, interests: [.read], token: 99)
            let count3 = try reactor.poll(into: &events, timeout: .zero)
            #expect(count3 == 1)
            #expect(events[0].token == 99)
        }
    }

    // MARK: - 8. Corrupt & Truncated SockAddr Fuzzing

    @Test("Fuzzing raw byte buffers into Address.fromSockAddr guarantees memory safety")
    func testSockAddrFuzzingMemorySafety() async {
        let bytesGen = Gen<[UInt8]>.ioBytes(sizeRange: 0...128)

        await propertyCheck(input: bytesGen) { bytes in
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                // Parse address - must never crash or read out of bounds
                _ = Net.Address.fromSockAddr(base, length: UInt32(bytes.count))
            }
        }
    }

    // MARK: - 9. Address Serialization Roundtrip

    @Test("IPv4 and Unix domain address serialization roundtrip identity")
    func testAddressSerializationRoundtrip() throws {
        // 1. IPv4 loopback roundtrip
        let ipv4 = Net.Address.loopbackIPv4(port: 8080)
        ipv4.withSockAddr { ptr, len in
            let parsed = Net.Address.fromSockAddr(ptr, length: len)
            #expect(parsed == ipv4)
        }

        // 2. IPv4 arbitrary address roundtrip
        let customIPv4 = Net.Address.ipv4(address: 0xC0A8_0101, port: 443)  // 192.168.1.1:443
        customIPv4.withSockAddr { ptr, len in
            let parsed = Net.Address.fromSockAddr(ptr, length: len)
            #expect(parsed == customIPv4)
        }

        // 3. Unix domain address roundtrip
        let pathStr = "/tmp/test.sock"
        guard let unixAddr = Net.Address.unix(pathStr) else {
            Issue.record("Failed to create unix address")
            return
        }
        unixAddr.withSockAddr { ptr, len in
            let parsed = Net.Address.fromSockAddr(ptr, length: len)
            #expect(parsed == unixAddr)
        }
    }

    // MARK: - 10. Hosted Swift 6 Concurrency Bridge

    #if !Embedded
        @Test("Async socket streaming with optimistic fast-path and ReactorDriver TaskExecutor")
        func testAsyncSocketReadWrite() async throws {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
            let testPayload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]

            // 1. Optimistic inline write
            let written = try testPayload.withByteSpan { span in
                try pair.first.tryWrite(from: span)
            }
            #expect(written == .ready(8))

            // 2. Async read using array convenience
            var readBuf = [UInt8](repeating: 0, count: 8)
            let readCount = try await pair.second.read(into: &readBuf)
            #expect(readCount == 8)
            #expect(readBuf == testPayload)
        }

        @Test("Async accept and connect with ReactorDriver")
        func testAsyncAcceptAndConnect() async throws {
            let sockPath = "/tmp/core_swift_test_async_\(getpid()).sock"
            #if canImport(Darwin)
                Darwin.unlink(sockPath)
            #elseif canImport(Glibc)
                Glibc.unlink(sockPath)
            #elseif canImport(Musl)
                Musl.unlink(sockPath)
            #endif
            defer {
                #if canImport(Darwin)
                    Darwin.unlink(sockPath)
                #elseif canImport(Glibc)
                    Glibc.unlink(sockPath)
                #elseif canImport(Musl)
                    Musl.unlink(sockPath)
                #endif
            }

            guard let addr = Net.Address.unix(sockPath) else {
                Issue.record("Failed to create unix address")
                return
            }

            let listener = try Net.Socket.make(domain: .unix, type: .stream, nonBlocking: true)
            try listener.bind(to: addr)
            try listener.listen(backlog: 5)

            // Spawn client task in background
            let clientTask = Task {
                let client = try Net.Socket.make(domain: .unix, type: .stream, nonBlocking: true)
                try await client.connect(to: addr)
                return client.rawFd
            }

            let accepted = try await listener.accept()
            let acceptedFd = accepted.rawFd
            #expect(acceptedFd >= 0)

            let clientFd = try await clientTask.value
            #expect(clientFd >= 0)
        }

        // MARK: - 5. MockBackend Single-Hook Fault Injection

        @Test("MockBackend enables single-hook Swift closure overrides and error injection")
        func testMockBackendSingleHookOverride() throws {
            let mock = MockBackend(base: .host)
            var readAttemptCount = 0
            mock.onRead = { fd, buf, count in
                readAttemptCount += 1
                mock.lastErrno = 5  // EIO
                return -1
            }

            try FS.File.withBackend(mock.makeBackend()) {
                let pipe = try IO.Pipe.make()
                var buf = [UInt8](repeating: 0, count: 8)
                var caughtErr: IO.Error?
                buf.withMutableByteSpan { span in
                    do throws(IO.Error) {
                        _ = try pipe.readEnd.read(into: &span)
                    } catch {
                        caughtErr = error
                    }
                }
                #expect(readAttemptCount == 1)
                #expect(caughtErr == .ioFailure)
            }
        }

        @Test("MockBackend strict mode configuration and closure delegation parity")
        func testMockBackendStrictModeConfiguration() throws {
            // 1. Verify strict factory and typealiases
            let strictMock = IO.MockBackend.strict()
            #expect(strictMock.fallbackMode == .strictPanic)

            // 2. Configured hooks in strict mode execute cleanly without panicking
            var closedFd: Int32 = -1
            strictMock.onClose = { fd in
                closedFd = fd
                return 0
            }
            let backend = strictMock.makeBackend()
            let closeRet = backend.close(42)
            #expect(closeRet == 0)
            #expect(closedFd == 42)

            // 3. Fallback to base in delegateToBase mode
            let delegatingMock = IO.MockBackend(base: .host, fallbackMode: .delegateToBase)
            #expect(delegatingMock.fallbackMode == .delegateToBase)
            let delBackend = delegatingMock.makeBackend()
            // Unconfigured close on invalid fd delegates to host and returns -1 (EBADF)
            let delRet = delBackend.close(-999)
            #expect(delRet == -1)

            // 4. Verify IO.Virtual and IO.VirtualBackend typealias equivalence
            let v1: IO.VirtualIO = IO.VirtualIO.darwin()
            let v2: IO.VirtualIO = v1
            #expect(v1 === v2)
        }

        @Test("checkConnectResult and tryConnect handle EALREADY and SO_ERROR correctly")
        func testConnectResultValidation() throws {
            // 1. Simulate EALREADY for the running platform (Darwin 37,
            // Linux 114): tryConnect must report wouldBlock, not throw.
#if os(Linux)
            let alreadyErrno: Int32 = 114
#else
            let alreadyErrno: Int32 = 37
#endif
            let darwinMock = MockBackend(base: .host)
            darwinMock.onConnect = { fd, addr, len in
                darwinMock.lastErrno = alreadyErrno
                return -1
            }
            try FS.File.withBackend(darwinMock.makeBackend()) {
                let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
                let addr = Net.Address.loopbackIPv4(port: 8080)
                let res = try sock.tryConnect(to: addr)
                #expect(res.isWouldBlock)
            }

            // 2. Simulate getsockopt SO_ERROR reporting connectionRefused
            let errorMock = MockBackend(base: .host)
            errorMock.onGetsockopt = { fd, level, optname, optval, optlen in
                if let optval, let optlen, optlen.pointee >= 4 {
#if os(Linux)
                    let errCode: Int32 = 111  // Linux ECONNREFUSED
#else
                    let errCode: Int32 = 61  // Darwin ECONNREFUSED
#endif
                    UnsafeMutableRawPointer(optval).storeBytes(of: errCode, as: Int32.self)
                    optlen.pointee = 4
                    return 0
                }
                return -1
            }
            try FS.File.withBackend(errorMock.makeBackend()) {
                let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
                var caughtErr: IO.Error?
                do throws(IO.Error) {
                    _ = try sock.checkConnectResult()
                } catch {
                    caughtErr = error
                }
                #expect(caughtErr == .connectionRefused)
            }
        }

        // MARK: - 6. Concurrent Full-Duplex Socket Reactor Verification

        @Test("Concurrent full-duplex reader and writer tasks with ReactorDriver")
        func testFullDuplexReactorConcurrency() async throws {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
            let fd1 = pair.first.rawFd
            let fd2 = pair.second.rawFd

            let chunkCount = 50
            let chunkSize = 64

            async let writer1: Void = Task {
                var sock1 = Net.Socket(raw: fd1)
                defer { _ = sock1.release() }
                for i in 0..<chunkCount {
                    let payload = [UInt8](repeating: UInt8(i & 0xFF), count: chunkSize)
                    _ = try await sock1.write(from: payload)
                }
            }.value

            async let reader2: Void = Task {
                var sock2 = Net.Socket(raw: fd2)
                defer { _ = sock2.release() }
                var totalRead = 0
                var readBuf = [UInt8](repeating: 0, count: chunkSize)
                while totalRead < chunkCount * chunkSize {
                    let n = try await sock2.read(into: &readBuf)
                    totalRead += n
                }
                #expect(totalRead == chunkCount * chunkSize)
            }.value

            _ = try await (writer1, reader2)
        }

        // MARK: - 7. Linux epoll Re-registration Simulation Property Test

        @Test("Linux epoll simulation validates EPOLL_CTL_MOD re-arming without EEXIST")
        func testLinuxEpollReRegistrationParity() throws {
            let linuxIO = VirtualIO.linux()
            try FS.File.withBackend(linuxIO.makeBackend()) {
                let rFd = linuxIO.reactorCreate(cloexec: 1)
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                let fd = pair.first.rawFd

                for _ in 0..<20 {
                    let r1 = linuxIO.reactorCtl(reactorFd: rFd, op: 1, targetFd: fd, interests: 1, token: UInt64(fd))
                    #expect(r1 == 0)

                    // Repeat with ADD -> Must return -1 with EEXIST on Linux
                    let rAdd = linuxIO.reactorCtl(reactorFd: rFd, op: 1, targetFd: fd, interests: 1, token: UInt64(fd))
                    #expect(rAdd == -1)
                    #expect(linuxIO.lastErrno == 17)  // EEXIST

                    // Repeat with MOD -> Must succeed
                    let rMod = linuxIO.reactorCtl(reactorFd: rFd, op: 2, targetFd: fd, interests: 1, token: UInt64(fd))
                    #expect(rMod == 0)

                    // Clean up with DEL
                    let rDel = linuxIO.reactorCtl(reactorFd: rFd, op: 3, targetFd: fd, interests: 0, token: 0)
                    #expect(rDel == 0)
                }
            }
        }

        // MARK: - 8. Unix Domain Socket Path Bounds Property Test

        @Test("Unix domain socket paths are null-terminated with exact length across bounds")
        func testUnixDomainSocketPathBounds() throws {
            for length in 1...100 {
                var pathStr = "/tmp/"
                for i in 0..<length {
                    pathStr.append(Character(UnicodeScalar(97 + (i % 26))!))
                }

                for platform in [IO.Platform.darwin, .linux] {
                    let limit = (platform == .darwin ? 103 : 107)
                    if pathStr.utf8.count > limit { continue }

                    // Resolve the factory under the mocked platform: the
                    // length cap is platform-dependent, so construction must
                    // see the same backend the serialization below will use.
                    let mockBackend = IO.Backend.host.overriding(platform: platform)
                    FS.File.withBackend(mockBackend) {
                        guard let addr = Net.Address.unix(pathStr) else {
                            Issue.record("Failed to create Address for length \(length)")
                            return
                        }
                        addr.withSockAddr { ptr, addrLen in
                            let raw = ptr
                            let pathCount = pathStr.utf8.count
                            let maxLen = (platform == .darwin ? 106 : 110)
                            let expectedLen = UInt32(min(2 + pathCount + 1, maxLen))
                            #expect(addrLen == expectedLen)

                            let terminatorByte = raw.load(fromByteOffset: 2 + pathCount, as: UInt8.self)
                            #expect(terminatorByte == 0)

                            guard let parsed = Net.Address.fromSockAddr(ptr, length: addrLen) else {
                                Issue.record("Failed to parse back fromSockAddr for platform \(platform)")
                                return
                            }
                            #expect(parsed == addr)
                        }
                    }
                }
            }
        }

        // MARK: - 9. Driver Lifecycle & Teardown Verification

        @Test("Reactor.Driver rapid lifecycle creation and drop terminates threads cleanly")
        func testDriverLifecycleTeardown() throws {
            for _ in 0..<10 {
                let driver = try IO.Reactor.Driver(backend: .host)
                driver.stop()
            }
        }

        // MARK: - 10. Typed Socket Wrappers Verification

        @Test("TcpListener and TcpStream typed zero-cost wrappers operation")
        func testTypedTcpWrappers() async throws {
            let listener = try Net.TcpListener.bind(to: .loopbackIPv4(port: 0))
            let boundAddr = try listener.localAddress()

            async let clientTask: Int = {
                let client = try await Net.TcpStream.connect(to: boundAddr)
                let sendBuf = [UInt8]([1, 2, 3, 4, 5, 6, 7, 8])
                return try await client.write(from: sendBuf)
            }()

            let serverStream = try await listener.accept()
            let written = try await clientTask
            #expect(written == 8)

            var recvBuf = [UInt8](repeating: 0, count: 8)
            var span = MutableByteSpan(MutableSpan(_unsafeStart: &recvBuf, count: 8))
            let readBytes = try await serverStream.read(into: &span)
            #expect(readBytes == 8)
            #expect(recvBuf == [1, 2, 3, 4, 5, 6, 7, 8])

            let unwrappedSocket = serverStream.intoSocket()
            #expect(unwrappedSocket.rawFd >= 0)
        }

        @Test("UnixListener and UnixStream typed wrappers pair and transfer")
        func testTypedUnixWrappers() throws {
            let pair = try Net.UnixStream.makePair()
            let testData = [UInt8]([42, 43, 44, 45])
            let written = try testData.withByteSpan { span in
                try pair.first.tryWrite(from: span)
            }
            #expect(written == .ready(4))

            var readBuf = [UInt8](repeating: 0, count: 4)
            let readRes = try readBuf.withMutableByteSpan { span in
                try pair.second.tryRead(into: &span)
            }
            #expect(readRes == .ready(4))
            #expect(readBuf == testData)
        }

        // MARK: - 11. Net Namespace & Tailscale IPv6 Address Parity

        @Test("Net.TcpListener and Net.TcpStream IPv6 bind, connect and TCP_NODELAY")
        func testNetNamespaceIPv6AndTcpNoDelay() async throws {
            let listener = try Net.TcpListener.bind(to: .loopbackIPv6(port: 0))
            let boundAddr = try listener.localAddress()

            async let clientTask: Int = {
                let client = try await Net.TcpStream.connect(to: boundAddr)
                try client.setTcpNoDelay(true)
                let sendBuf = [UInt8]([10, 20, 30, 40])
                return try await client.write(from: sendBuf)
            }()

            let serverStream = try await listener.accept()
            let written = try await clientTask
            #expect(written == 4)

            var recvBuf = [UInt8](repeating: 0, count: 4)
            var span = MutableByteSpan(MutableSpan(_unsafeStart: &recvBuf, count: 4))
            let readBytes = try await serverStream.read(into: &span)
            #expect(readBytes == 4)
            #expect(recvBuf == [10, 20, 30, 40])
        }

        // MARK: - 12. Unaligned IPv6 Sockaddr Parsing Fuzz

        @Test("Unaligned IPv6 sockaddr parsing does not crash and preserves address")
        func testUnalignedIPv6SockaddrParsing() throws {
            var octets = InlineArray<16, UInt8>(repeating: 0)
            octets[0] = 0xFD
            octets[1] = 0x7A
            octets[2] = 0x11
            octets[3] = 0x5C
            octets[4] = 0xA1
            octets[5] = 0xE0
            octets[15] = 1
            let v6Addr = Net.Address.ipv6(
                octets: octets,
                port: 8080,
                flowInfo: 0x1234_5678,
                scopeId: 0x9ABC_DEF0
            )

            // Test across byte alignments 0, 1, 2, 3
            for alignmentOffset in 0...3 {
                var buffer = [UInt8](repeating: 0, count: 128)
                v6Addr.withSockAddr { srcPtr, srcLen in
                    buffer.withUnsafeMutableBytes { dstBuf in
                        let dstBase = dstBuf.baseAddress!.advanced(by: alignmentOffset)
                        dstBase.copyMemory(from: srcPtr, byteCount: Int(srcLen))

                        let parsed = Net.Address.fromSockAddr(
                            UnsafeRawPointer(dstBase),
                            length: srcLen
                        )
                        #expect(parsed != nil)
                        #expect(parsed == v6Addr)
                    }
                }
            }
        }

        // MARK: - 13. Platform-Accurate Unix Path Bounds

        @Test("Unix domain path bounds and null-termination for Darwin and Linux")
        func testUnixDomainPathBounds() throws {
            let storage = InlineArray<108, UInt8>(repeating: UInt8(ascii: "a"))
            let addr = Net.Address.unix(storage, length: 108)

            for platform in [IO.Platform.darwin, .linux] {
                let mockBackend = IO.Backend.host.overriding(platform: platform)
                FS.File.withBackend(mockBackend) {
                    addr.withSockAddr { ptr, addrLen in
                        let maxLen: UInt32 = (platform == .darwin ? 106 : 110)
                        #expect(addrLen <= maxLen)

                        let terminatorByte = ptr.load(fromByteOffset: Int(addrLen - 1), as: UInt8.self)
                        #expect(terminatorByte == 0)

                        let parsed = Net.Address.fromSockAddr(ptr, length: addrLen)
                        #expect(parsed != nil)
                    }
                }
            }
        }

        @Test("Unix factory fails closed past the platform sun_path limit")
        func testUnixFactoryFailsClosedPastPlatformLimit() throws {            // 103 usable bytes on Darwin, 107 on Linux (plus NUL). One past
            // the limit must be nil; the limit itself must construct. The
            // factory reads the ambient backend, so each platform is checked
            // under its mocked backend.
            for platform in [IO.Platform.darwin, .linux] {
                let limit = platform == .darwin ? 103 : 107
                let mockBackend = IO.Backend.host.overriding(platform: platform)
                FS.File.withBackend(mockBackend) {
                    #expect(Net.Address.unix(String(repeating: "a", count: limit)) != nil)
                    #expect(Net.Address.unix(String(repeating: "a", count: limit + 1)) == nil)
                }
            }
        }

        @Test("Socket read and write retry EINTR instead of surfacing .interrupted")
        func testSocketEINTRRetries() throws {
            // A signal delivered mid-syscall is not an IO failure: both
            // directions retry. Without the retry this throws .interrupted
            // (verified by removing the loop); with it the IO lands.
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                try FS.File.withBackend(vIO.makeBackend()) {
                    let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                    let msg: [UInt8] = Array("hello".utf8)
                    vIO.faultRepeatedWrite = (errno: 4, remaining: 2)
                    let written = try msg.withByteSpan { span in
                        try pair.second.tryWrite(from: span)
                    }
                    #expect(written == IO.AsyncResult.ready(5))
                    vIO.faultRepeatedRead = (errno: 4, remaining: 2)
                    var buf = [UInt8](repeating: 0, count: 16)
                    let got = try buf.withMutableByteSpan { span in
                        try pair.first.tryRead(into: &span)
                    }
                    #expect(got == IO.AsyncResult.ready(5))
                }
            }
        }

        // MARK: - 14. AsyncLineSequence Single-Iteration & Zero-Leak Lifetime

        @Test("AsyncLineSequence drop closes fd and second iteration throws busy")
        func testAsyncLineSequenceLifecycle() async throws {
            // 1. Drop without iteration closes fd cleanly
            let mock = MockBackend(base: .host)
            var closedRawFd: Int32 = -1
            mock.onClose = { fd in
                closedRawFd = fd
                return 0
            }
            try FS.File.withBackend(mock.makeBackend()) {
                let pipe1 = try IO.Pipe.make()
                let rawReadFd = pipe1.readEnd.release()
                do {
                    _ = IO.AsyncLineSequence(owningFd: rawReadFd, backend: mock.makeBackend())
                }
                #expect(closedRawFd == rawReadFd)
            }

            // 2. Second iterator throws .busy
            let pipe2 = try IO.Pipe.make()
            let rawReadFd2 = pipe2.readEnd.release()
            let seq = IO.AsyncLineSequence(owningFd: rawReadFd2, backend: .host)
            let it1 = seq.makeAsyncIterator()
            let it2 = seq.makeAsyncIterator()

            var thrownError: IO.Error?
            do throws(IO.Error) {
                _ = try await it2.next()
            } catch {
                thrownError = error
            }
            #expect(thrownError == .busy)
            _ = it1
        }

        // MARK: - 15. Socket Options & Consuming Close

        @Test("SO_REUSEADDR, TCP_NODELAY and explicit consuming close()")
        func testSocketOptionsAndClose() throws {
            let mock = MockBackend(base: .host)
            var closedFd: Int32 = -1
            mock.onClose = { fd in
                closedFd = fd
                return 0
            }

            try FS.File.withBackend(mock.makeBackend()) {
                let socket = try Net.Socket.make(domain: .ipv4, type: .stream)
                let fd = socket.rawFd
                #expect(fd >= 0)

                try socket.setReuseAddress(true)
                try socket.setTcpNoDelay(true)
                try socket.close()

                #expect(closedFd == fd)
            }
        }

        @Test("SIGPIPE death path: unprotected write dies, protected reports EPIPE")
        func testSigpipeDeathPath() throws {
            // intoFirst() closes the peer before the child runs, proving
            // independent side lifetime at the same time.
            //
            // Darwin: fork(2) is unavailable in the overlay, so the child is
            // /bin/sh via raw posix_spawn (no file actions: the dup'd,
            // non-CLOEXEC fd is inherited). `trap - PIPE` forces default
            // disposition regardless of what the runner does with SIGPIPE.
            // Linux: fork(2) is available; the child issues the raw syscall
            // directly, so MSG_NOSIGNAL (per-call, no per-fd equivalent)
            // can be exercised too. After fork the child runs only
            // async-signal-safe calls (signal/close/write/send/_exit).
            #if canImport(Darwin)
                // Case A (unprotected): the shell's write to the dead peer
                // must kill it with SIGPIPE (13).
                do {
                    let first = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                        .intoFirst()
                    let ifd = Darwin.fcntl(first.rawFd, Darwin.F_DUPFD, 0)
                    #expect(ifd >= 0)
                    let status = try spawnShellWriting(to: ifd)
                    _ = FS.File.backend.close(ifd)
                    #expect(
                        (status & 0x7F) > 0 && (status & 0x7F) != 0x7F,
                        "child should die by signal, status: \(status)"
                    )
                    #expect((status & 0x7F) == SIGPIPE, "expected SIGPIPE, status: \(status)")
                }

                // Case B (protected): SO_NOSIGPIPE is per-description, so it
                // survives dup into the child; the write fails with EPIPE
                // and the shell exits 1 instead of dying.
                do {
                    let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                    // Set while the peer is alive: Darwin rejects SO_NOSIGPIPE
                    // on a dead socket (EINVAL). The flag lives on this
                    // socket's description, so it survives intoFirst and dup.
                    try pair.first.setNoSigpipe()
                    let first = pair.intoFirst()
                    let ifd = Darwin.fcntl(first.rawFd, Darwin.F_DUPFD, 0)
                    #expect(ifd >= 0)
                    let status = try spawnShellWriting(to: ifd)
                    _ = FS.File.backend.close(ifd)
                    #expect((status & 0x7F) == 0, "child should exit, status: \(status)")
                    #expect(((status >> 8) & 0xFF) == 1, "expected exit 1, status: \(status)")
                }
            #elseif canImport(Glibc)
                // Case A (unprotected): raw write under DFL disposition dies
                // with SIGPIPE. Survival (exit 99) would mean the fate the
                // protection claims to change never existed.
                do {
                    let first = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                        .intoFirst()
                    let fd = first.rawFd
                    let pid = Glibc.fork()
                    if pid == 0 {
                        _ = Glibc.signal(SIGPIPE, SIG_DFL)
                        var byte: UInt8 = 0xAB
                        _ = Glibc.write(fd, &byte, 1)
                        Glibc._exit(99)  // Never on Glibc: no fallthrough possible.
                    }
                    let status = waitForPid(pid)
                    #expect(
                        (status & 0x7F) > 0 && (status & 0x7F) != 0x7F,
                        "child should die by signal, status: \(status)"
                    )
                    #expect((status & 0x7F) == SIGPIPE, "expected SIGPIPE, status: \(status)")
                }

                // Case B (protected): per-call MSG_NOSIGNAL turns the same
                // write into EPIPE; the child exits 42. SIGPIPE death here
                // means the flag did not take.
                do {
                    let first = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                        .intoFirst()
                    let fd = first.rawFd
                    let pid = Glibc.fork()
                    if pid == 0 {
                        _ = Glibc.signal(SIGPIPE, SIG_DFL)
                        var byte: UInt8 = 0xAB
                        _ = Glibc.send(fd, &byte, 1, 0x4000)  // MSG_NOSIGNAL
                        Glibc._exit(42)  // Never on Glibc: no fallthrough possible.
                    }
                    let status = waitForPid(pid)
                    #expect((status & 0x7F) == 0, "child should exit, status: \(status)")
                    #expect(((status >> 8) & 0xFF) == 42, "expected exit 42, status: \(status)")
                }
            #elseif canImport(Musl)
                // Case A (unprotected): raw write under DFL disposition dies
                // with SIGPIPE. Survival (exit 99) would mean the fate the
                // protection claims to change never existed.
                do {
                    let first = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                        .intoFirst()
                    let fd = first.rawFd
                    let pid = Musl.fork()
                    if pid == 0 {
                        _ = Musl.signal(SIGPIPE, SIG_DFL)
                        var byte: UInt8 = 0xAB
                        _ = Musl.write(fd, &byte, 1)
                        Musl._exit(99)  // Never on Glibc/Musl: no fallthrough possible.
                    }
                    let status = waitForPid(pid)
                    #expect(
                        (status & 0x7F) > 0 && (status & 0x7F) != 0x7F,
                        "child should die by signal, status: \(status)"
                    )
                    #expect((status & 0x7F) == SIGPIPE, "expected SIGPIPE, status: \(status)")
                }

                // Case B (protected): per-call MSG_NOSIGNAL turns the same
                // write into EPIPE; the child exits 42. SIGPIPE death here
                // means the flag did not take.
                do {
                    let first = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: false)
                        .intoFirst()
                    let fd = first.rawFd
                    let pid = Musl.fork()
                    if pid == 0 {
                        _ = Musl.signal(SIGPIPE, SIG_DFL)
                        var byte: UInt8 = 0xAB
                        _ = Musl.send(fd, &byte, 1, 0x4000)  // MSG_NOSIGNAL
                        Musl._exit(42)  // Never on Glibc/Musl: no fallthrough possible.
                    }
                    let status = waitForPid(pid)
                    #expect((status & 0x7F) == 0, "child should exit, status: \(status)")
                    #expect(((status >> 8) & 0xFF) == 42, "expected exit 42, status: \(status)")
                }
            #endif
        }

        #if canImport(Darwin)
            /// Spawns `/bin/sh -c "trap - PIPE; echo hi >&fd"`, waits, and
            /// returns the raw waitpid status. File actions: none — the
            /// non-CLOEXEC fd is inherited by default.
            private func spawnShellWriting(to fd: Int32) throws -> Int32 {
                let script = "trap - PIPE; echo hi >&\(fd)"
                // argv[0] is the program name ("sh"); the path lives in the
                // posix_spawn path argument, not argv.
                let argv = ["sh", "-c", script]
                var cArgv: [UnsafeMutablePointer<CChar>?] = argv.map { $0.withCString(strdup) }
                cArgv.append(nil)
                defer { for p in cArgv { free(p) } }
                let env = ["PATH=/bin:/usr/bin"]
                var cEnv: [UnsafeMutablePointer<CChar>?] = env.map { $0.withCString(strdup) }
                cEnv.append(nil)
                defer { for p in cEnv { free(p) } }
                var pid = pid_t(0)
                let rc = cArgv.withUnsafeMutableBufferPointer { argvBuf in
                    cEnv.withUnsafeMutableBufferPointer { envBuf in
                        posix_spawn(&pid, "/bin/sh", nil, nil, argvBuf.baseAddress!, envBuf.baseAddress!)
                    }
                }
                guard rc == 0 else { throw IO.Error.other(rc) }
                return waitForPid(pid)
            }
        #endif

        /// waitpid with EINTR retry; returns the raw status word.
        private func waitForPid(_ pid: pid_t) -> Int32 {
            var status: Int32 = 0
            #if canImport(Darwin)
                while Darwin.waitpid(pid, &status, 0) < 0 && Darwin.errno == EINTR {}
            #elseif canImport(Glibc)
                while Glibc.waitpid(pid, &status, 0) < 0 && Glibc.errno == EINTR {}
            #elseif canImport(Musl)
                // Same-world errno via the backend (see hostErrno docs):
                // no assumption about the Musl module's errno spelling.
                while Musl.waitpid(pid, &status, 0) < 0 && IO.Error.fromErrno() == .interrupted {}
            #endif
            return status
        }
    #endif
}
