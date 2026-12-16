#if VirtualIO && Net
import Core
import Testing

@Suite("VirtualIO VirtualNetwork DST")
struct VirtualNetworkDSTTests {
    private func runSimulation(seed: UInt64, dropRate: UInt8) throws -> (IO.VirtualIO.VirtualNetworkStats, Digest256) {
        let vio = IO.VirtualIO()
        vio.networkConfig = .init(dropRatePercent: dropRate)

        return try Entropy.withSeed(seed) {
            try IO.Backend.with(vio.makeBackend()) {
                let serverAddr = Net.Address.ipv4(100, 64, 0, 10, port: 41641)
                let clientAddr = Net.Address.ipv4(100, 64, 0, 20, port: 50000)

                let server = try Net.UdpSocket.bind(serverAddr, nonBlocking: true)
                let client = try Net.UdpSocket.bind(clientAddr, nonBlocking: true)

                for i in 0..<25 {
                    let msg: [UInt8] = Array("pkt-\(i)".utf8)
                    _ = try client.trySendTo(ByteSpan(msg.span), to: serverAddr)
                }

                var rx = [UInt8](repeating: 0, count: 64)
                var received = 0
                while true {
                    var span = MutableByteSpan(rx.mutableSpan)
                    let res = try server.tryRecvFrom(into: &span)
                    if case .ready = res {
                        received += 1
                    } else {
                        break
                    }
                }
                #expect(UInt64(received) == vio.networkStats.packetsDelivered)
                return (vio.networkStats, vio.networkTraceDigest())
            }
        }
    }

    @Test("Identical Entropy seed produces bit-for-bit identical UDP drops and SHA-256 trace digest")
    func deterministicPacketLossAndTraceDigest() throws {
        let (stats1, digest1) = try runSimulation(seed: 0xDEAD_BEEF_CAFE, dropRate: 40)
        let (stats2, digest2) = try runSimulation(seed: 0xDEAD_BEEF_CAFE, dropRate: 40)

        #expect(stats1 == stats2)
        #expect(digest1 == digest2)
        #expect(stats1.packetsSent == 25)
        #expect(stats1.packetsDropped > 0)
        #expect(stats1.packetsDelivered > 0)
        #expect(stats1.packetsDropped + stats1.packetsDelivered == 25)
    }

    @Test("CIDR blockedPrefixes simulates Tailscale/Thread subnet partitions and healing")
    func cidrSubnetPartitionAndHeal() throws {
        let vio = IO.VirtualIO()
        let blocked = Net.Prefix.parse("100.64.0.0/10")!
        vio.networkConfig = .init(blockedPrefixes: [blocked])

        try IO.Backend.with(vio.makeBackend()) {
            let serverAddr = Net.Address.ipv4(100, 100, 1, 1, port: 5353)
            let clientAddr = Net.Address.ipv4(192, 168, 1, 5, port: 5353)

            let server = try Net.UdpSocket.bind(serverAddr, nonBlocking: true)
            let client = try Net.UdpSocket.bind(clientAddr, nonBlocking: true)

            let msg: [UInt8] = Array("hello".utf8)
            _ = try client.trySendTo(ByteSpan(msg.span), to: serverAddr)

            var rx = [UInt8](repeating: 0, count: 32)
            var span = MutableByteSpan(rx.mutableSpan)
            let blockedRes = try server.tryRecvFrom(into: &span)
            guard case .wouldBlock = blockedRes else {
                Issue.record("Expected packet to be blocked by CIDR partition")
                return
            }
            #expect(vio.networkStats.packetsBlockedByPrefix == 1)

            // Heal partition
            vio.networkConfig.blockedPrefixes = []
            _ = try client.trySendTo(ByteSpan(msg.span), to: serverAddr)
            var span2 = MutableByteSpan(rx.mutableSpan)
            let healedRes = try server.tryRecvFrom(into: &span2)
            guard case .ready(let (n, from)) = healedRes else {
                Issue.record("Expected packet delivery after partition healed")
                return
            }
            #expect(n == msg.count)
            #expect(from == clientAddr)
        }
    }

    @Test("Wire bit-flip corruption is caught by HMAC-SHA256 verification")
    func bitFlipCorruptionCaughtByHMAC() throws {
        let vio = IO.VirtualIO()
        vio.networkConfig = .init(corruptBitRatePercent: 100)

        try Entropy.withSeed(42) {
            try IO.Backend.with(vio.makeBackend()) {
                let serverAddr = Net.Address.ipv4(127, 0, 0, 1, port: 9000)
                let clientAddr = Net.Address.ipv4(127, 0, 0, 1, port: 9001)
                let server = try Net.UdpSocket.bind(serverAddr, nonBlocking: true)
                let client = try Net.UdpSocket.bind(clientAddr, nonBlocking: true)

                let key: [UInt8] = Array("shared-secret".utf8)
                let payload: [UInt8] = Array("matter-command-on".utf8)
                let expectedMac = HMAC.sha256(key: ByteSpan(key.span), message: ByteSpan(payload.span))

                _ = try client.trySendTo(ByteSpan(payload.span), to: serverAddr)

                var rx = [UInt8](repeating: 0, count: 64)
                var span = MutableByteSpan(rx.mutableSpan)
                let res = try server.tryRecvFrom(into: &span)
                guard case .ready(let (n, _)) = res else {
                    Issue.record("Expected corrupted packet to be delivered")
                    return
                }
                let actualMac = HMAC.sha256(
                    key: ByteSpan(key.span),
                    message: ByteSpan(rx[0..<n].span)
                )
                #expect(vio.networkStats.packetsCorrupted == 1)
                #expect(!actualMac.constantTimeEquals(expectedMac))
            }
        }
    }
}
#endif
