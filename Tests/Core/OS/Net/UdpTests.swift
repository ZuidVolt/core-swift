#if Net
import Core
import Testing

@Suite("Net.UdpSocket")
struct UdpTests {
    @Test("IPv4 loopback sendTo / recvFrom roundtrip")
    func ipv4LoopbackRoundtrip() throws {
        let server = try Net.UdpSocket.bind(.ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true)
        let serverAddr = try server.localAddress()

        let client = try Net.UdpSocket.bind(.ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true)
        let clientAddr = try client.localAddress()

        // Non-blocking empty receive returns .wouldBlock
        var rxStorage = [UInt8](repeating: 0, count: 64)
        var rxSpan = MutableByteSpan(rxStorage.mutableSpan)
        let emptyRes = try server.tryRecvFrom(into: &rxSpan)
        guard case .wouldBlock = emptyRes else {
            Issue.record("Expected .wouldBlock on empty UDP socket")
            return
        }

        // Send datagram from client -> server
        let payload: [UInt8] = Array("hello udp".utf8)
        let sentRes = try client.trySendTo(ByteSpan(payload.span), to: serverAddr)
        guard case .ready(let sent) = sentRes else {
            Issue.record("Expected .ready on UDP sendTo")
            return
        }
        #expect(sent == payload.count)

        // Receive datagram on server (brief poll for macOS loopback delivery)
        var recvRes: IO.AsyncResult<(bytesRead: Int, from: Net.Address)> = .wouldBlock
        for _ in 0..<50 {
            var rxSpan2 = MutableByteSpan(rxStorage.mutableSpan)
            recvRes = try server.tryRecvFrom(into: &rxSpan2)
            if case .ready = recvRes { break }
            Clock.sleep(.milliseconds(1))
        }
        guard case .ready(let (n, from)) = recvRes else {
            Issue.record("Expected .ready on UDP recvFrom")
            return
        }
        #expect(n == payload.count)
        #expect(from == clientAddr)
        #expect(Array(rxStorage[0..<n]) == payload)
    }

    @Test("IPv6 loopback sendTo / recvFrom roundtrip")
    func ipv6LoopbackRoundtrip() throws {
        let loopback6: InlineArray<16, UInt8> = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        let server = try Net.UdpSocket.bind(
            .ipv6(octets: loopback6, port: 0, flowInfo: 0, scopeId: 0),
            nonBlocking: true
        )
        let serverAddr = try server.localAddress()

        let client = try Net.UdpSocket.bind(
            .ipv6(octets: loopback6, port: 0, flowInfo: 0, scopeId: 0),
            nonBlocking: true
        )

        let payload: [UInt8] = Array("thread-ipv6".utf8)
        let sentRes = try client.trySendTo(ByteSpan(payload.span), to: serverAddr)
        guard case .ready(let sent) = sentRes else {
            Issue.record("Expected .ready on IPv6 UDP sendTo")
            return
        }
        #expect(sent == payload.count)

        var rxStorage = [UInt8](repeating: 0, count: 64)
        var recvRes: IO.AsyncResult<(bytesRead: Int, from: Net.Address)> = .wouldBlock
        for _ in 0..<50 {
            var rxSpan = MutableByteSpan(rxStorage.mutableSpan)
            recvRes = try server.tryRecvFrom(into: &rxSpan)
            if case .ready = recvRes { break }
            Clock.sleep(.milliseconds(1))
        }
        guard case .ready(let (n, _)) = recvRes else {
            Issue.record("Expected .ready on IPv6 UDP recvFrom")
            return
        }
        #expect(n == payload.count)
        #expect(Array(rxStorage[0..<n]) == payload)
    }
}
#endif
