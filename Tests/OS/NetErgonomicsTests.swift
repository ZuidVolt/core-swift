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

            let incoming = listener.incoming()
            let serverTask = Task { () -> Int in
                do {
                    var count = 0
                    var inc = incoming
                    while let s = try await inc.next() {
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
            try listener.close()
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
    #endif
}
