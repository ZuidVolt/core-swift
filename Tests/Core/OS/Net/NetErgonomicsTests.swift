// Tests/OS/NetErgonomicsTests.swift

import Testing

@testable import Core

@Suite("Net Ergonomics & Rust Parity Tests")
struct NetErgonomicsTests {
    // MARK: - Address Inspection Tests

    @Test("Net.Address inspection properties: loopback, unspecified, domain, port")
    func addressInspection() {
        let v4Loop = Net.Address.loopbackIPv4(port: 8080)
        let v4Any = Net.Address.anyIPv4(port: 9000)
        let v4Custom = Net.Address.ipv4(address: 0xC0A8_0101, port: 443)  // 192.168.1.1:443

        let v6Loop = Net.Address.loopbackIPv6(port: 8443)
        let v6Any = Net.Address.anyIPv6(port: 5000)

        guard let unixAddr = Net.Address.unix("/tmp/core_net_test.sock") else {
            Issue.record("Failed to create unix socket address")
            return
        }

        // Loopback checks
        #expect(v4Loop.isLoopback)
        #expect(!v4Any.isLoopback)
        #expect(!v4Custom.isLoopback)
        #expect(v6Loop.isLoopback)
        #expect(!v6Any.isLoopback)
        #expect(!unixAddr.isLoopback)

        // Unspecified checks
        #expect(!v4Loop.isUnspecified)
        #expect(v4Any.isUnspecified)
        #expect(!v6Loop.isUnspecified)
        #expect(v6Any.isUnspecified)

        // Domain checks
        #expect(v4Loop.isIPv4)
        #expect(!v4Loop.isIPv6)
        #expect(!v4Loop.isUnix)

        #expect(v6Loop.isIPv6)
        #expect(!v6Loop.isIPv4)
        #expect(!v6Loop.isUnix)

        #expect(unixAddr.isUnix)
        #expect(!unixAddr.isIPv4)
        #expect(!unixAddr.isIPv6)

        // Port checks
        #expect(v4Loop.port == 8080)
        #expect(v4Any.port == 9000)
        #expect(v4Custom.port == 443)
        #expect(v6Loop.port == 8443)
        #expect(v6Any.port == 5000)
        #expect(unixAddr.port == nil)
    }

    // MARK: - Net Facade Shortcuts

    @Test("Net facade shortcuts and socketPair communication")
    func netFacadeAndSocketPair() throws {
        let addr4 = Net.loopbackIPv4(port: 7777)
        #expect(addr4.isLoopback)
        #expect(addr4.port == 7777)

        let any4 = Net.anyIPv4(port: 8888)
        #expect(any4.isUnspecified)
        #expect(any4.port == 8888)

        let addr6 = Net.loopbackIPv6(port: 9999)
        #expect(addr6.isLoopback)
        #expect(addr6.port == 9999)

        let any6 = Net.anyIPv6(port: 1111)
        #expect(any6.isUnspecified)
        #expect(any6.port == 1111)

        // Socket pair communication
        let pair = try Net.socketPair()
        let msg = "Hello from Net.socketPair!"
        let bytesSent = try [UInt8](msg.utf8).withByteSpan { span in
            try pair.first.tryWrite(from: span)
        }
        guard case .ready(let sentCount) = bytesSent else {
            Issue.record("Expected immediate write on socket pair")
            return
        }
        #expect(sentCount == msg.utf8.count)

        var readStorage = [UInt8](repeating: 0, count: 64)
        let bytesRead = try readStorage.withMutableByteSpan { span in
            try pair.second.tryRead(into: &span)
        }

        guard case .ready(let n) = bytesRead else {
            Issue.record("Expected immediate read on socket pair")
            return
        }
        #expect(n == msg.utf8.count)
        let received = String(decoding: readStorage.prefix(n), as: UTF8.self)
        #expect(received == msg)
    }

    // MARK: - acceptWithAddress Tests

    #if !Embedded
        @Test("TCP acceptWithAddress captures remote peer address in single syscall")
        func tcpAcceptWithAddress() async throws {
            let bindAddr = Net.loopbackIPv4(port: 0)  // OS-assigned ephemeral port
            let listener = try Net.listen(on: bindAddr)
            let localAddr = try listener.localAddress()
            guard let assignedPort = localAddr.port else {
                Issue.record("Expected valid ephemeral port on listener")
                return
            }

            let connectAddr = Net.loopbackIPv4(port: assignedPort)
            let clientTask = Task { () -> Bool in
                do {
                    let client = try await Net.connect(to: connectAddr)
                    _ = try client.localAddress()
                    try client.shutdown(.both)
                    return true
                } catch {
                    return false
                }
            }

            let accepted = try await listener.acceptWithAddress()
            let peerAddr = accepted.address
            #expect(peerAddr.isIPv4)
            #expect(peerAddr.isLoopback)
            #expect(peerAddr.port != nil)

            let clientOk = await clientTask.value
            #expect(clientOk)
        }

        @Test("Unix acceptWithAddress captures peer on domain socket")
        func unixAcceptWithAddress() async throws {
            let sockPath = "/tmp/core_unix_accept_\(UInt32.random(in: 10000...99999)).sock"
            defer {
                _ = FS.File.backend.unlink(sockPath)
            }

            guard let addr = Net.Address.unix(sockPath) else {
                Issue.record("Failed to create unix socket address")
                return
            }

            let listener = try Net.listenUnix(on: addr)
            let clientTask = Task { () -> Bool in
                do {
                    let client = try await Net.connectUnix(to: addr)
                    _ = try client.localAddress()
                    try client.shutdown(.both)
                    return true
                } catch {
                    return false
                }
            }

            let accepted = try await listener.acceptWithAddress()
            #expect(accepted.address.isUnix)

            let clientOk = await clientTask.value
            #expect(clientOk)
        }

        // MARK: - Incoming Stream Tests

        @Test("TcpListener.incoming stream receives sequential connections and exits on close")
        func tcpIncomingStream() async throws {
            let bindAddr = Net.loopbackIPv4(port: 0)
            let listener = try Net.listen(on: bindAddr)
            let assignedPort = try listener.localAddress().port!
            let connectAddr = Net.loopbackIPv4(port: assignedPort)

            var incoming = listener.incoming()
            let serverTask = Task { () -> Int in
                do {
                    var count = 0
                    while let s = try await incoming.next() {
                        count += 1
                        _ = try s.shutdown(.both)
                        if count == 3 {
                            break
                        }
                    }
                    return count
                } catch {
                    return -1
                }
            }

            // Connect 3 clients
            for _ in 0..<3 {
                let client = try await Net.connect(to: connectAddr)
                _ = try client.localAddress()
                try client.shutdown(.both)
            }

            let served = await serverTask.value
            #expect(served == 3)
        }

        @Test("TcpListener.intoIncoming stream owns descriptor lifecycle")
        func tcpIntoIncomingStream() async throws {
            let bindAddr = Net.loopbackIPv4(port: 0)
            let listener = try Net.listen(on: bindAddr)
            let assignedPort = try listener.localAddress().port!
            let connectAddr = Net.loopbackIPv4(port: assignedPort)

            var incoming = listener.intoIncoming()
            let serverTask = Task { () -> Int in
                do {
                    var count = 0
                    while let s = try await incoming.next() {
                        count += 1
                        _ = try s.shutdown(.both)
                        if count == 2 {
                            break
                        }
                    }
                    return count
                } catch {
                    print("SERVER TASK CAUGHT ERROR:", error)
                    return -1
                }
            }

            for _ in 0..<2 {
                let client = try await Net.connect(to: connectAddr)
                _ = try client.localAddress()
                try client.shutdown(.both)
            }

            let served = await serverTask.value
            #expect(served == 2)
        }

        // MARK: - IP Address String Parsing Tests

        @Test("Net.Address string parsing: zero-allocation IPv4 and IP:PORT")
        func ipAddressParsing() {
            // Valid standalone IPv4
            guard let loop = Net.Address.parseIPv4("127.0.0.1", port: 8080) else {
                Issue.record("Failed to parse 127.0.0.1")
                return
            }
            #expect(loop.isLoopback)
            #expect(loop.port == 8080)
            #expect(loop == Net.Address.loopbackIPv4(port: 8080))

            guard let tailscale = Net.Address.parse("100.85.12.34:25565") else {
                Issue.record("Failed to parse 100.85.12.34:25565")
                return
            }
            #expect(tailscale.isIPv4)
            #expect(tailscale.port == 25565)

            guard let anyAddr = Net.Address.parse("0.0.0.0") else {
                Issue.record("Failed to parse 0.0.0.0")
                return
            }
            #expect(anyAddr.isUnspecified)
            #expect(anyAddr.port == 0)

            // Malformed inputs
            #expect(Net.Address.parseIPv4("256.0.0.1") == nil)
            #expect(Net.Address.parseIPv4("1.2.3") == nil)
            #expect(Net.Address.parseIPv4("1.2.3.4.5") == nil)
            #expect(Net.Address.parseIPv4("01.02.03.04") == nil)  // leading zero rejected
            #expect(Net.Address.parseIPv4("abc.def.ghi.jkl") == nil)
            #expect(Net.Address.parse("127.0.0.1:99999") == nil)  // port out of bounds
            #expect(Net.Address.parse("127.0.0.1:") == nil)

            // Canonical Initializers (init?(parsing:))
            let canonicalAddr = Net.Address(parsing: "100.85.12.34:25565")
            #expect(canonicalAddr != nil)
            #expect(canonicalAddr?.isIPv4 == true)
            #expect(canonicalAddr?.port == 25565)

            let canonicalIPv4 = Net.Address(parsingIPv4: "192.168.1.1", port: 443)
            #expect(canonicalIPv4 != nil)
            #expect(canonicalIPv4?.port == 443)
        }

        // MARK: - Stream Split Tests

        @Test("TcpStream.split() divides into independent move-only read and write halves")
        func tcpStreamSplitConcurrent() async throws {
            let bindAddr = Net.loopbackIPv4(port: 0)
            let listener = try Net.listen(on: bindAddr)
            let assignedPort = try listener.localAddress().port!
            let connectAddr = Net.loopbackIPv4(port: assignedPort)

            let clientTask = Task { () -> String in
                do {
                    let client = try await Net.connect(to: connectAddr)
                    let writeBuf = [UInt8]("ping".utf8)
                    _ = try await client.write(from: writeBuf)

                    var readBuf = [UInt8](repeating: 0, count: 16)
                    let n = try await client.read(into: &readBuf)
                    try client.shutdown(.both)
                    return String(decoding: readBuf.prefix(n), as: UTF8.self)
                } catch {
                    return "error: \(error)"
                }
            }

            let serverStream = try await listener.accept()
            let halves = try serverStream.split()

            // Concurrently read request and write response
            var readStorage = [UInt8](repeating: 0, count: 16)
            let n = try await halves.read.read(into: &readStorage)
            let req = String(decoding: readStorage.prefix(n), as: UTF8.self)
            #expect(req == "ping")

            let replyBuf = [UInt8]("pong".utf8)
            _ = try await halves.write.write(from: replyBuf)
            try halves.write.shutdown()

            let clientGot = await clientTask.value
            #expect(clientGot == "pong")
        }

        @Test("UnixStream.split() divides into independent move-only read and write halves")
        func unixStreamSplitConcurrent() async throws {
            let sockPath = "/tmp/test_core_unix_split_\(UInt32.random(in: 10000...99999)).sock"
            _ = FS.File.backend.unlink(sockPath)
            defer { _ = FS.File.backend.unlink(sockPath) }

            guard let bindAddr = Net.Address.unix(sockPath) else {
                Issue.record("Failed to create Unix address")
                return
            }
            let listener = try Net.listenUnix(on: bindAddr)

            let clientTask = Task { () -> String in
                do {
                    let client = try await Net.connectUnix(to: bindAddr)
                    let writeBuf = [UInt8]("hello unix".utf8)
                    _ = try await client.write(from: writeBuf)

                    var readBuf = [UInt8](repeating: 0, count: 32)
                    let n = try await client.read(into: &readBuf)
                    try client.shutdown(.both)
                    return String(decoding: readBuf.prefix(n), as: UTF8.self)
                } catch {
                    return "error: \(error)"
                }
            }

            let serverStream = try await listener.accept()
            let halves = try serverStream.split()

            var readStorage = [UInt8](repeating: 0, count: 32)
            let n = try await halves.read.read(into: &readStorage)
            let req = String(decoding: readStorage.prefix(n), as: UTF8.self)
            #expect(req == "hello unix")

            let replyBuf = [UInt8]("world unix".utf8)
            _ = try await halves.write.write(from: replyBuf)
            try halves.write.shutdown()

            let clientGot = await clientTask.value
            #expect(clientGot == "world unix")
        }

        @Test("Split halves own distinct descriptors and stay independently usable")
        func splitHalvesAreIndependentlyOwned() async throws {
            let listener = try Net.listen(on: Net.loopbackIPv4(port: 0))
            let port = try listener.localAddress().port!

            let clientTask = Task { () -> [UInt8] in
                do {
                    let client = try await Net.connect(to: Net.loopbackIPv4(port: port))
                    let payload: [UInt8] = [1, 2, 3]
                    _ = try await client.write(from: payload)
                    var reply = [UInt8](repeating: 0, count: 2)
                    let n = try await client.read(into: &reply)
                    return Array(reply.prefix(n))
                } catch {
                    return []
                }
            }

            let server = try await listener.accept()
            let split = try server.split()

            // split() duplicates first: sharing one descriptor would mean
            // whichever half is destroyed first closes the other's.
            #expect(split.read.rawFd != split.write.rawFd)

            var request = [UInt8](repeating: 0, count: 3)
            let n = try await split.read.read(into: &request)
            #expect(n == 3)
            #expect(request == [1, 2, 3])

            _ = try await split.write.write(from: [7, 8])

            let reply = await clientTask.value
            #expect(reply == [7, 8])
        }

        @Test("IPv6 address parsing: loopback, wildcard, Tailscale compressed, and bracketed endpoints")
        func ipv6AddressParsing() {
            // Loopback and wildcard
            let loop = Net.Address.parse("::1")
            #expect(loop == .loopbackIPv6(port: 0))
            let wildcard = Net.Address.parse("::")
            #expect(wildcard == .anyIPv6(port: 0))

            // Bracketed with port
            let loopWithPort = Net.Address.parse("[::1]:8080")
            #expect(loopWithPort == .loopbackIPv6(port: 8080))
            #expect(loopWithPort?.port == 8080)

            let wildcardWithPort = Net.Address.parse("[::]:25565")
            #expect(wildcardWithPort == .anyIPv6(port: 25565))
            #expect(wildcardWithPort?.port == 25565)

            // Tailscale compressed IPv6 address
            let tailscale = Net.Address.parse("[fd7a:115c:a1e0::1]:25565")
            #expect(tailscale != nil)
            #expect(tailscale?.isIPv6 == true)
            #expect(tailscale?.port == 25565)

            // Bare Tailscale address without brackets or port
            let tailscaleBare = Net.Address.parse("fd7a:115c:a1e0::1")
            #expect(tailscaleBare != nil)
            #expect(tailscaleBare?.isIPv6 == true)
            #expect(tailscaleBare?.port == 0)

            // Full 8-group notation
            let fullV6 = Net.Address.parse("2001:db8:85a3:0:0:8a2e:370:7334")
            #expect(fullV6 != nil)
            #expect(fullV6?.isIPv6 == true)

            // Invalid formats
            #expect(Net.Address.parse(":::") == nil)
            #expect(Net.Address.parse("1:2:3:4:5:6:7:8:9") == nil)
            #expect(Net.Address.parse("12345::") == nil)
            #expect(Net.Address.parse("[::1:8080") == nil)
            #expect(Net.Address.parse("[::1]:99999") == nil)
        }

        @Test("In-place zero-heap percentEncode and percentDecode round-trip")
        func percentEncodeDecode() {
            let original = "Hello World! @ 2026 /path?query=val&x=1+2"
            var encoded = InlineString<128>()
            original.withStringSpan { span in
                let ok = span.percentEncoded(into: &encoded, encodeSlash: false)
                #expect(ok)
            }
            #expect(encoded.toString().contains("Hello%20World%21"))
            #expect(encoded.toString().contains("/path"))  // Slash preserved

            // Decode back
            var decoded = InlineString<128>()
            let ok = encoded.asStringSpan().percentDecoded(into: &decoded)
            #expect(ok)
            #expect(decoded.toString() == original)

            // Encoding slash
            var encodedWithSlash = InlineString<128>()
            "/foo/bar".withStringSpan { span in
                let ok = span.percentEncoded(into: &encodedWithSlash, encodeSlash: true)
                #expect(ok)
            }
            #expect(encodedWithSlash.toString() == "%2Ffoo%2Fbar")
        }

        @Test("TcpStream.ReadHalf and WriteHalf synchronous non-blocking polling")
        func synchronousSplitStreamPolling() throws {
            let vIO = VirtualIO()
            try FS.File.withBackend(vIO.makeBackend()) {
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                let clientStream = Net.TcpStream(socket: pair.first)
                let serverStream = Net.TcpStream(socket: pair.second)

                let clientHalves = try clientStream.split()
                let serverHalves = try serverStream.split()

                // Empty read returns .wouldBlock
                var readBuf = [UInt8](repeating: 0, count: 16)
                try readBuf.withMutableByteSpan { span in
                    let res = try serverHalves.read.tryRead(into: &span)
                    #expect(res == .wouldBlock)
                }

                // Write through split write-half
                let payload: [UInt8] = [10, 20, 30, 40]
                try payload.withByteSpan { span in
                    let res = try clientHalves.write.tryWrite(from: span)
                    #expect(res == .ready(4))
                }

                // Synchronous read through split read-half
                try readBuf.withMutableByteSpan { span in
                    let res = try serverHalves.read.tryRead(into: &span)
                    #expect(res == .ready(4))
                }
                #expect(Array(readBuf.prefix(4)) == payload)

                // Array overloads
                let arrPayload = [UInt8](repeating: 99, count: 8)
                let writeRes = try clientHalves.write.tryWrite(from: arrPayload)
                #expect(writeRes == .ready(8))

                var arrRead = [UInt8](repeating: 0, count: 8)
                let readRes = try serverHalves.read.tryRead(into: &arrRead)
                #expect(readRes == .ready(8))
                #expect(arrRead == arrPayload)
            }
        }

        @Test("Unified shutdown argument labels across socket and stream layers")
        func unifiedShutdownLabels() throws {
            let vIO = VirtualIO()
            try FS.File.withBackend(vIO.makeBackend()) {
                let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                let s1 = pair.first
                let s2 = pair.second

                // All label variants compile and run cleanly
                try s1.shutdown()
                try s1.shutdown(.both)
                try s1.shutdown(.read)
                try s1.shutdown(how: .write)

                let borrowed = s2.borrow()
                try? borrowed.shutdown()
                try? borrowed.shutdown(.both)
                try? borrowed.shutdown(.read)
                try? borrowed.shutdown(how: .write)
            }
        }
    #endif
}
