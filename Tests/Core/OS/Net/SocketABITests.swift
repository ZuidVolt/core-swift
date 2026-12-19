#if Net
import Core
import Testing

// MARK: - errno numbering

/// The picolibc numbers below are verified against the ESP-IDF RISC-V
/// toolchain's `sys/errno.h` (esp-14.4.0, picolibc): they are neither Darwin's
/// nor Linux's for most codes, which is why `IO.Platform` alone cannot classify
/// an ESP32 errno.
@Suite("IO.SocketABI errno numbering")
struct SocketABIErrnoTests {
    struct ErrnoRow: Sendable, Hashable, CustomStringConvertible {
        var code: Int32
        var expected: IO.Error

        var description: String { "picolibc errno \(code)" }
    }

    static let picolibcRows: [ErrnoRow] = [
        ErrnoRow(code: 11, expected: .wouldBlock),  // EAGAIN / EWOULDBLOCK
        ErrnoRow(code: 119, expected: .wouldBlock),  // EINPROGRESS
        ErrnoRow(code: 120, expected: .wouldBlock),  // EALREADY
        ErrnoRow(code: 104, expected: .connectionReset),  // ECONNRESET
        ErrnoRow(code: 111, expected: .connectionRefused),  // ECONNREFUSED
        ErrnoRow(code: 112, expected: .addressInUse),  // EADDRINUSE
        ErrnoRow(code: 116, expected: .timedOut),  // ETIMEDOUT
        ErrnoRow(code: 128, expected: .notConnected),  // ENOTCONN
        ErrnoRow(code: 90, expected: .directoryNotEmpty),  // ENOTEMPTY
    ]

    @Test("picolibc numbers map through the lwIP ABI", arguments: picolibcRows)
    func picolibcMatrix(_ row: ErrnoRow) {
        #expect(IO.Error.fromErrno(row.code, abi: .lwip) == row.expected)
    }

    @Test("the same integers keep their Darwin meanings under the Darwin ABI")
    func darwinDoesNotAliasPicolibc() {
        // 35 is EAGAIN on Darwin but ENOMSG in picolibc: keeping the tables
        // apart is the whole point.
        #expect(IO.Error.fromErrno(35, abi: .darwin) == .wouldBlock)
        #expect(IO.Error.fromErrno(35, abi: .lwip) != .wouldBlock)
        // 104 is ECONNRESET on picolibc, EBADSLT on Darwin.
        #expect(IO.Error.fromErrno(104, abi: .darwin) != .connectionReset)
        // 112 is EADDRINUSE on picolibc, unmapped on Darwin.
        #expect(IO.Error.fromErrno(112, abi: .darwin) != .addressInUse)
        // ENOTEMPTY is 66 on Darwin, 39 on Linux, 90 on picolibc.
        #expect(IO.Error.fromErrno(66, abi: .darwin) == .directoryNotEmpty)
        #expect(IO.Error.fromErrno(39, abi: .linux) == .directoryNotEmpty)
        #expect(IO.Error.fromErrno(90, abi: .lwip) == .directoryNotEmpty)
        #expect(IO.Error.fromErrno(90, abi: .darwin) != .directoryNotEmpty)
    }

    @Test("Darwin and Linux tables are unchanged")
    func legacyTables() {
        #expect(IO.Error.fromErrno(35, platform: .darwin) == .wouldBlock)
        #expect(IO.Error.fromErrno(11, platform: .linux) == .wouldBlock)
        #expect(IO.Error.fromErrno(54, platform: .darwin) == .connectionReset)
        #expect(IO.Error.fromErrno(104, platform: .linux) == .connectionReset)
        #expect(IO.Error.fromErrno(61, platform: .darwin) == .connectionRefused)
        #expect(IO.Error.fromErrno(111, platform: .linux) == .connectionRefused)
        #expect(IO.Error.fromErrno(48, platform: .darwin) == .addressInUse)
        #expect(IO.Error.fromErrno(98, platform: .linux) == .addressInUse)
        #expect(IO.Error.fromErrno(60, platform: .darwin) == .timedOut)
        #expect(IO.Error.fromErrno(110, platform: .linux) == .timedOut)
        #expect(IO.Error.fromErrno(57, platform: .darwin) == .notConnected)
        #expect(IO.Error.fromErrno(107, platform: .linux) == .notConnected)
        #expect(IO.Error.fromErrno(2) == .notFound)
        #expect(IO.Error.fromErrno(999) == .other(999))
    }

    @Test("freestanding keeps the generic table")
    func freestandingStaysGeneric() {
        #expect(IO.Error.fromErrno(11, platform: .freestanding) == .other(11))
        #expect(IO.Error.fromErrno(2, platform: .freestanding) == .notFound)
    }
}

// MARK: - address-family, sockaddr and option numbers

@Suite("IO.SocketABI constant tables")
struct SocketABIConstantTests {
    @Test("AF_INET6 is 10 off Darwin, 30 on it")
    func ipv6Family() {
        #expect(Net.Domain.ipv6.rawValue(for: .darwin) == 30)
        #expect(Net.Domain.ipv6.rawValue(for: .linux) == 10)
        #expect(Net.Domain.ipv6.rawValue(for: .freestanding) == 10)
        #expect(Net.Domain.ipv4.rawValue(for: .darwin) == 2)
        #expect(Net.Domain.unix.rawValue(for: .linux) == 1)
    }

    @Test("socket(AF_INET6) receives the ABI's family number")
    func socketCreationUsesABI() throws {
        let mock = MockBackend(base: .host)
        var capturedDomain: Int32 = -1
        mock.onSocket = { domain, _, _, _, _ in
            capturedDomain = domain
            return -1
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        FS.File.withBackend(backend) { () -> Void in
            #expect(throws: IO.Error.self) {
                let _ = try Net.Socket.make(domain: .ipv6, type: .datagram)
            }
        }
        #expect(capturedDomain == 10)
    }

    @Test("BSD header writes length then family; POSIX writes family first")
    func headerLayout() {
        let v4 = Net.Address.ipv4(127, 0, 0, 1, port: 8080)

        func header(_ abi: IO.SocketABI) -> (UInt8, UInt8) {
            var out: (UInt8, UInt8) = (0, 0)
            let backend = IO.Backend.host.with { $0.socketABI = abi }
            FS.File.withBackend(backend) {
                v4.withSockAddr { ptr, len in
                    #expect(len == 16)
                    out = (
                        ptr.load(fromByteOffset: 0, as: UInt8.self),
                        ptr.load(fromByteOffset: 1, as: UInt8.self)
                    )
                }
            }
            return out
        }

        // BSD: sa_len = 16, sa_family = AF_INET.
        #expect(header(.darwin) == (16, 2))
        #expect(header(.lwip) == (16, 2))
        // POSIX: 16-bit family at offset 0.
        #expect(header(.linux).0 == 2)
        #expect(header(.linux).1 == 0)
        #expect(header(.freestanding).0 == 2)
    }

    @Test("IPv6 sockaddr carries the ABI family in the header")
    func ipv6HeaderFamily() {
        let v6 = Net.Address.loopbackIPv6(port: 1)

        func family(_ abi: IO.SocketABI) -> UInt16 {
            var out: UInt16 = 0
            let backend = IO.Backend.host.with { $0.socketABI = abi }
            FS.File.withBackend(backend) {
                v6.withSockAddr { ptr, len in
                    #expect(len == 28)
                    if abi == .darwin || abi == .lwip {
                        out = UInt16(ptr.load(fromByteOffset: 1, as: UInt8.self))
                    } else {
                        out = ptr.loadUnaligned(fromByteOffset: 0, as: UInt16.self)
                    }
                }
            }
            return out
        }

        #expect(family(.darwin) == 30)
        #expect(family(.lwip) == 10)
        #expect(family(.linux) == 10)
    }

    @Test("Unix factory caps at the ABI's sun_path limit")
    func unixPathLimits() {
        let matrix: [(IO.SocketABI, Int)] = [
            (.darwin, 103), (.linux, 107), (.lwip, 103), (.freestanding, 107),
        ]
        for (abi, limit) in matrix {
            let backend = IO.Backend.host.with { $0.socketABI = abi }
            FS.File.withBackend(backend) {
                #expect(Net.Address.unix(String(repeating: "a", count: limit)) != nil)
                #expect(Net.Address.unix(String(repeating: "a", count: limit + 1)) == nil)
            }
        }
    }

    @Test("setsockopt receives lwIP numbers")
    func lwipOptionNumbers() throws {
        let mock = MockBackend(base: .host)
        var calls: [(level: Int32, optname: Int32)] = []
        mock.onSetsockopt = { _, level, optname, _, _ in
            calls.append((level, optname))
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.Socket.make(domain: .ipv4, type: .datagram, nonBlocking: true)
            try sock.setReuseAddress(true)
            try sock.setBroadcast(true)
            try sock.setTTL(64)
            try sock.setSendBufferSize(4096)
            try sock.setReceiveBufferSize(4096)
            try sock.setReusePort(true)
        }
        // lwIP: SOL_SOCKET 0xfff; SO_REUSEADDR/SO_BROADCAST/SO_SNDBUF/SO_RCVBUF/SO_REUSEPORT are BSD,
        // IP_TTL is 2 (IPPROTO_IP level 0).
        #expect(calls.map { $0.level } == [0xFFF, 0xFFF, 0, 0xFFF, 0xFFF, 0xFFF])
        #expect(calls.map { $0.optname } == [0x0004, 0x0020, 2, 0x1001, 0x1002, 0x0200])
    }

    @Test("SO_ERROR probe receives lwIP numbers")
    func lwipSoErrorNumbers() throws {
        let mock = MockBackend(base: .host)
        var level: Int32 = 0
        var optname: Int32 = 0
        mock.onGetsockopt = { _, l, o, optval, optlen in
            level = l
            optname = o
            if let optval, let optlen, optlen.pointee >= 4 {
                UnsafeMutableRawPointer(optval).storeBytes(of: Int32(0), as: Int32.self)
                optlen.pointee = 4
            }
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            #expect(try sock.checkConnectResult())
        }
        #expect(level == 0xFFF)
        #expect(optname == 0x1007)
    }
}

// MARK: - scratch alignment

@Suite("Sockaddr scratch alignment")
struct SockAddrAlignmentTests {
    @Test("Address.withSockAddr hands out 8-byte-aligned storage")
    func serializationScratch() {
        let backend = IO.Backend.host
        FS.File.withBackend(backend) {
            let addresses: [Net.Address] = [.loopbackIPv4(port: 1), .loopbackIPv6(port: 1)]
            for address in addresses {
                address.withSockAddr { ptr, _ in
                    #expect(UInt(bitPattern: ptr) % 8 == 0)
                }
            }
        }
    }

    @Test("UDP recvFrom hands the kernel 8-byte-aligned storage")
    func udpReceiveScratch() throws {
        final class Box: @unchecked Sendable {
            var address: UnsafeMutableRawPointer?
        }
        let box = Box()
        let backend = IO.Backend.host.with {
            $0.context = Unmanaged.passUnretained(box).toOpaque()
            $0.recvFromHook = { ctx, _, _, _, _, addr, addrLen in
                Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().address = addr
                guard let addr else { return -1 }
                // Reply with a BSD IPv4 sockaddr: 127.0.0.1:9.
                addr.storeBytes(of: UInt8(16), toByteOffset: 0, as: UInt8.self)
                addr.storeBytes(of: UInt8(2), toByteOffset: 1, as: UInt8.self)
                addr.storeBytes(of: UInt16(9).bigEndian, toByteOffset: 2, as: UInt16.self)
                addr.storeBytes(of: UInt32(0x7F00_0001).bigEndian, toByteOffset: 4, as: UInt32.self)
                addrLen?.pointee = 16
                return 0
            }
        }
        try FS.File.withBackend(backend) {
            let sock = try Net.UdpSocket.bind(.ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true)
            var bytes = [UInt8](repeating: 0, count: 8)
            var span = MutableByteSpan(bytes.mutableSpan)
            let result = try sock.tryRecvFrom(into: &span)
            guard case .ready(let (read, from)) = result else {
                Issue.record("expected .ready, got \(result)")
                return
            }
            #expect(read == 0)
            #expect(from == .ipv4(address: 0x7F00_0001, port: 9))
        }
        let pointer = try #require(box.address)
        #expect(UInt(bitPattern: pointer) % 8 == 0)
    }
}

// MARK: - synchronous connect

@Suite("Net.Socket synchronous connect")
struct SyncConnectTests {
    @Test("completes an in-progress connect once poll reports writable")
    func connectCompletes() throws {
        let vio = VirtualIO(platform: .darwin)
        let mock = MockBackend(base: vio.makeBackend())
        mock.onGetsockopt = { _, _, _, optval, optlen in
            if let optval, let optlen, optlen.pointee >= 4 {
                UnsafeMutableRawPointer(optval).storeBytes(of: Int32(0), as: Int32.self)
                optlen.pointee = 4
            }
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let listener = try Net.TcpListener.bind(to: .loopbackIPv4(port: 0))
            let target = try listener.localAddress()
            let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            // First connect attempt reports picolibc EINPROGRESS.
            vio.descriptors[sock.rawFd]?.asSocket?.faultNextConnectErrno = 119
            try sock.connect(to: target, timeout: .seconds(1))
        }
    }

    @Test("throws timedOut when poll never reports writable")
    func connectTimesOut() throws {
        let mock = MockBackend(base: .host)
        mock.onConnect = { _, _, _ in
            mock.lastErrno = 119  // EINPROGRESS
            return -1
        }
        mock.onPoll = { _, _, _, _ in 0 }  // pure timeout: no events
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
            #expect(throws: IO.Error.timedOut) {
                try sock.connect(to: .loopbackIPv4(port: 9), timeout: .milliseconds(5))
            }
        }
    }

    @Test("UDP connect surfaces a real SO_ERROR instead of swallowing wouldBlock")
    func udpConnectReportsError() throws {
        let mock = MockBackend(base: .host)
        mock.onConnect = { _, _, _ in
            mock.lastErrno = 119  // EINPROGRESS
            return -1
        }
        mock.onGetsockopt = { _, _, _, optval, optlen in
            if let optval, let optlen, optlen.pointee >= 4 {
                UnsafeMutableRawPointer(optval).storeBytes(of: Int32(111), as: Int32.self)  // picolibc ECONNREFUSED
                optlen.pointee = 4
            }
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.UdpSocket.bind(
                .ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true, reuseAddress: false)
            #expect(throws: IO.Error.connectionRefused) {
                try sock.connect(to: .loopbackIPv4(port: 9))
            }
        }
    }

    @Test("UDP connect succeeds when SO_ERROR is clean")
    func udpConnectClean() throws {
        let mock = MockBackend(base: .host)
        mock.onConnect = { _, _, _ in
            mock.lastErrno = 119  // EINPROGRESS
            return -1
        }
        mock.onGetsockopt = { _, _, _, optval, optlen in
            if let optval, let optlen, optlen.pointee >= 4 {
                UnsafeMutableRawPointer(optval).storeBytes(of: Int32(0), as: Int32.self)
                optlen.pointee = 4
            }
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.UdpSocket.bind(
                .ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true, reuseAddress: false)
            try sock.connect(to: .loopbackIPv4(port: 9))
        }
    }

    @Test("a still-in-progress UDP connect is reported, not assumed connected")
    func udpConnectInProgress() throws {
        let mock = MockBackend(base: .host)
        mock.onConnect = { _, _, _ in
            mock.lastErrno = 119  // EINPROGRESS
            return -1
        }
        mock.onGetsockopt = { _, _, _, optval, optlen in
            if let optval, let optlen, optlen.pointee >= 4 {
                UnsafeMutableRawPointer(optval).storeBytes(of: Int32(119), as: Int32.self)  // still EINPROGRESS
                optlen.pointee = 4
            }
            return 0
        }
        let backend = mock.makeBackend().with { $0.socketABI = .lwip }
        try FS.File.withBackend(backend) {
            let sock = try Net.UdpSocket.bind(
                .ipv4(address: 0x7F00_0001, port: 0), nonBlocking: true, reuseAddress: false)
            #expect(throws: IO.Error.wouldBlock) {
                try sock.connect(to: .loopbackIPv4(port: 9))
            }
        }
    }
}
#endif
