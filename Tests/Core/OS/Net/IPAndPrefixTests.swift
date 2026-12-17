#if Net
import Core
import Testing

@Suite("Net.IP and Net.Prefix")
struct IPAndPrefixTests {
    private func formatIP(_ ip: Net.IP) -> String {
        var buf = [UInt8](repeating: 0, count: 64)
        var span = MutableByteSpan(buf.mutableSpan)
        guard let n = ip.format(into: &span) else { return "" }
        return String(decoding: buf[0..<n], as: UTF8.self)
    }

    @Test("IPv4 and IPv6 classification predicates (Tailscale CGNAT, Thread ULA, link-local, multicast)")
    func classificationPredicates() {
        let tsV4 = Net.IP.v4(100, 100, 100, 100)
        #expect(tsV4.isCGNAT)
        #expect(!tsV4.isPrivate)
        #expect(!tsV4.isMulticast)

        let lan = Net.IP.v4(192, 168, 1, 42)
        #expect(lan.isPrivate)
        #expect(!lan.isCGNAT)

        let mdnsV4 = Net.IP.v4(224, 0, 0, 251)
        #expect(mdnsV4.isMulticast)

        let tsV6 = Net.IP.parse("fd7a:115c:a1e0::1")!
        #expect(tsV6.isUniqueLocal)
        #expect(tsV6.isPrivate)
        #expect(!tsV6.isLinkLocal)

        let linkLocal6 = Net.IP.parse("fe80::1")!
        #expect(linkLocal6.isLinkLocal)

        let mdnsV6 = Net.IP.parse("ff02::fb")!
        #expect(mdnsV6.isMulticast)
    }

    @Test("Zero-alloc IP formatting (dotted-quad and RFC 5952 IPv6 compression)")
    func zeroAllocFormatting() {
        #expect(formatIP(.v4(100, 64, 0, 1)) == "100.64.0.1")
        #expect(formatIP(.loopbackV6) == "::1")
        #expect(formatIP(.unspecifiedV6) == "::")
        #expect(formatIP(Net.IP.parse("fe80::1")!) == "fe80::1")
        #expect(formatIP(Net.IP.parse("fd7a:115c:a1e0::1")!) == "fd7a:115c:a1e0::1")
    }

    @Test("CIDR Net.Prefix parse, masked, contains, and overlaps")
    func cidrPrefixOperations() {
        let tailscaleCgnat = Net.Prefix.parse("100.64.0.0/10")!
        #expect(tailscaleCgnat.contains(.v4(100, 100, 100, 100)))
        #expect(tailscaleCgnat.contains(.v4(100, 127, 255, 254)))
        #expect(!tailscaleCgnat.contains(.v4(100, 128, 0, 1)))

        let unmasked = Net.Prefix.parse("192.168.1.42/24")!
        #expect(unmasked.masked().ip == .v4(192, 168, 1, 0))

        let sub = Net.Prefix.parse("100.100.0.0/16")!
        #expect(tailscaleCgnat.overlaps(sub))
        #expect(sub.overlaps(tailscaleCgnat))
        #expect(!tailscaleCgnat.overlaps(Net.Prefix.parse("10.0.0.0/8")!))

        let threadULA = Net.Prefix.parse("fd00::/8")!
        #expect(threadULA.contains(Net.IP.parse("fd7a:115c:a1e0::1")!))
        #expect(!threadULA.contains(Net.IP.parse("fe80::1")!))
    }

    @Test("Net.Address Hashable and UDP socket options")
    func addressHashableAndUdpOptions() throws {
        let a = Net.Address.ipv4(127, 0, 0, 1, port: 5353)
        let b = Net.Address.ipv4(address: 0x7F00_0001, port: 5353)
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)

        let sock = try Net.UdpSocket.bind(.ipv4(127, 0, 0, 1, port: 0), nonBlocking: true)
        try sock.setBroadcast(true)
        try sock.setReusePort(true)
        try sock.setTTL(64)
    }

    @Test("IPv4-mapped IPv6 unmapped/mappedV6 and Net.Address.ip bridge")
    func ipv4MappedNormalizationAndBridge() {
        let v4 = Net.IP.v4(100, 64, 0, 1)
        let mapped = v4.mappedV6()
        #expect(mapped.isV6)
        #expect(mapped.isIPv4Mapped)
        #expect(mapped.unmapped() == v4)
        #expect(v4.unmapped() == v4)

        let addr = Net.Address.from(ip: v4, port: 41641)
        #expect(addr.ip == v4)
        #expect(addr.port == 41641)
    }
}
#endif
