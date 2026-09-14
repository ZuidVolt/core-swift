// Sources/Core/OS/Net/Socket/Address.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

extension Net {
    /// A stack-allocated, zero-heap socket address representation supporting Unix domain, IPv4, and IPv6.
    @frozen
    public enum Address: Sendable, BitwiseCopyable, Equatable {
        case unix(InlineArray<108, UInt8>, length: UInt8)
        case ipv4(address: UInt32, port: UInt16)
        case ipv6(octets: InlineArray<16, UInt8>, port: UInt16, flowInfo: UInt32, scopeId: UInt32)

        // MARK: - Factory Helpers

        /// Creates a Unix domain socket address from a borrowed `PathSpan`.
        @inlinable
        public static func unix(_ path: PathSpan) -> Self? {
            guard path.count <= 108 else { return nil }
            var storage = InlineArray<108, UInt8>(repeating: 0)
            let s = path.asStringSpan()
            for i in 0..<path.count {
                storage[i] = s[i]
            }
            return .unix(storage, length: UInt8(path.count))
        }

        #if !Embedded
            /// Creates a Unix domain socket address from a Swift string.
            public static func unix(_ path: String) -> Self? {
                guard path.utf8.count <= 108 else { return nil }
                var storage = InlineArray<108, UInt8>(repeating: 0)
                var idx = 0
                for byte in path.utf8 {
                    storage[idx] = byte
                    idx += 1
                }
                return .unix(storage, length: UInt8(idx))
            }
        #endif

        /// Creates an IPv4 loopback address (`127.0.0.1`) with the specified port.
        @inlinable
        public static func loopbackIPv4(port: UInt16) -> Self {
            .ipv4(address: 0x7F00_0001, port: port)
        }

        /// Creates an IPv4 wildcard address (`0.0.0.0`) with the specified port.
        @inlinable
        public static func anyIPv4(port: UInt16) -> Self {
            .ipv4(address: 0, port: port)
        }

        /// Creates an IPv6 loopback address (`::1`) with the specified port.
        @inlinable
        public static func loopbackIPv6(port: UInt16) -> Self {
            var octets = InlineArray<16, UInt8>(repeating: 0)
            octets[15] = 1
            return .ipv6(octets: octets, port: port, flowInfo: 0, scopeId: 0)
        }

        /// Creates an IPv6 wildcard address (`::`) with the specified port.
        @inlinable
        public static func anyIPv6(port: UInt16) -> Self {
            let octets = InlineArray<16, UInt8>(repeating: 0)
            return .ipv6(octets: octets, port: port, flowInfo: 0, scopeId: 0)
        }

        // MARK: - String Parsing

        /// Parses an IPv4 address from a `StringSpan` without any heap allocation.
        ///
        /// - Parameters:
        ///   - span: A borrowed view of the IPv4 address string (e.g. `"127.0.0.1"` or `"100.85.12.34"`).
        ///   - port: The network port to assign (defaults to 0).
        /// - Returns: An `.ipv4` socket address, or `nil` if the string is malformed.
        public static func parseIPv4(_ span: StringSpan, port: UInt16 = 0) -> Self? {
            var octets: UInt32 = 0
            var currentOctet: UInt32 = 0
            var octetCount = 0
            var digitCount = 0

            for i in 0..<span.count {
                let b = span[i]
                if b == UInt8(ascii: ".") {
                    guard digitCount > 0, currentOctet <= 255, octetCount < 3 else { return nil }
                    octets = (octets << 8) | currentOctet
                    currentOctet = 0
                    digitCount = 0
                    octetCount += 1
                } else if b >= UInt8(ascii: "0"), b <= UInt8(ascii: "9") {
                    let digit = UInt32(b - UInt8(ascii: "0"))
                    if digitCount == 1, currentOctet == 0 {
                        // Reject leading zeros like "01"
                        return nil
                    }
                    currentOctet = (currentOctet * 10) + digit
                    digitCount += 1
                    if currentOctet > 255 || digitCount > 3 { return nil }
                } else {
                    return nil
                }
            }
            guard octetCount == 3, digitCount > 0, currentOctet <= 255 else { return nil }
            octets = (octets << 8) | currentOctet
            return .ipv4(address: octets, port: port)
        }

        #if !Embedded
            /// Parses an IPv4 address from a Swift string.
            @inlinable
            public static func parseIPv4(_ string: String, port: UInt16 = 0) -> Self? {
                var str = string
                return str.withUTF8 { buf in
                    guard let base = buf.baseAddress else { return nil }
                    let span = StringSpan(Span(_unsafeStart: base, count: buf.count))
                    return parseIPv4(span, port: port)
                }
            }
        #endif

        /// Parses a socket address from a `StringSpan` supporting `"IP:PORT"` or `"IP"`.
        public static func parse(_ span: StringSpan) -> Self? {
            var colonIdx: Int?
            for i in 0..<span.count {
                if span[i] == UInt8(ascii: ":") {
                    colonIdx = i
                    break
                }
            }
            if let cIdx = colonIdx {
                let ipPart = span[0..<cIdx]
                let portPart = span[(cIdx + 1)..<span.count]
                guard let portVal = Net.parsePort(portPart) else { return nil }
                return parseIPv4(ipPart, port: portVal)
            }
            return parseIPv4(span, port: 0)
        }

        // MARK: - Canonical Initializers

        /// Parses a socket address from a `StringSpan` supporting `"IP:PORT"` or `"IP"`.
        @inlinable
        public init?(parsing span: StringSpan) {
            guard let addr = Self.parse(span) else { return nil }
            self = addr
        }

        /// Parses an IPv4 address from a `StringSpan`.
        @inlinable
        public init?(parsingIPv4 span: StringSpan, port: UInt16 = 0) {
            guard let addr = Self.parseIPv4(span, port: port) else { return nil }
            self = addr
        }

        #if !Embedded
            /// Parses a socket address from a Swift string supporting `"IP:PORT"` or `"IP"`.
            @inlinable
            public init?(parsing string: String) {
                guard let addr = Self.parse(string) else { return nil }
                self = addr
            }

            /// Parses an IPv4 address from a Swift string.
            @inlinable
            public init?(parsingIPv4 string: String, port: UInt16 = 0) {
                guard let addr = Self.parseIPv4(string, port: port) else { return nil }
                self = addr
            }
            /// Parses a socket address from a Swift string supporting `"IP:PORT"` or `"IP"`.
            @inlinable
            public static func parse(_ string: String) -> Self? {
                var str = string
                return str.withUTF8 { buf in
                    guard let base = buf.baseAddress else { return nil }
                    let span = StringSpan(Span(_unsafeStart: base, count: buf.count))
                    return parse(span)
                }
            }
        #endif

        // MARK: - SockAddr Serialization & Parsing

        @inline(always)
        @inlinable
        internal static func writeSockAddrHeader(
            _ base: UnsafeMutablePointer<UInt8>,
            family: UInt8,
            len: UInt8,
            platform: IO.Platform
        ) {
            if platform == .darwin {
                base[0] = len
                base[1] = family
            } else {
                base[0] = family
                base[1] = 0
            }
        }

        /// Formats this address into a stack-allocated POSIX `sockaddr` buffer.
        @inlinable
        public func withSockAddr<R>(_ body: (UnsafeRawPointer, UInt32) throws -> R) rethrows -> R {
            let platform = FS.File.backend.platform
            return try withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 32) { u32Buffer in
                u32Buffer.initialize(repeating: 0)
                let rawBase = UnsafeMutableRawPointer(u32Buffer.baseAddress!)
                let base = rawBase.assumingMemoryBound(to: UInt8.self)
                let addrLen: UInt32

                switch self {
                case .unix(let pathBytes, let length):
                    let pathCount = Int(length)
                    let maxLen = platform == .darwin ? 106 : 110
                    let maxPath = platform == .darwin ? 103 : 107
                    let pathClamped = min(pathCount, maxPath)
                    let totalLen = UInt8(min(2 + pathClamped + 1, maxLen))

                    Self.writeSockAddrHeader(base, family: 1, len: totalLen, platform: platform)
                    for i in 0..<pathClamped {
                        base[2 + i] = pathBytes[i]
                    }
                    base[2 + pathClamped] = 0  // Explicit null terminator
                    addrLen = UInt32(totalLen)

                case .ipv4(let address, let port):
                    Self.writeSockAddrHeader(base, family: 2, len: 16, platform: platform)
                    rawBase.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
                    rawBase.storeBytes(of: address.bigEndian, toByteOffset: 4, as: UInt32.self)
                    addrLen = 16

                case .ipv6(let octets, let port, let flowInfo, let scopeId):
                    let fam: UInt8 = platform == .darwin ? 30 : 10
                    Self.writeSockAddrHeader(base, family: fam, len: 28, platform: platform)
                    rawBase.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
                    rawBase.storeBytes(of: flowInfo, toByteOffset: 4, as: UInt32.self)
                    for i in 0..<16 {
                        base[8 + i] = octets[i]
                    }
                    rawBase.storeBytes(of: scopeId, toByteOffset: 24, as: UInt32.self)
                    addrLen = 28
                }

                return try body(UnsafeRawPointer(base), addrLen)
            }
        }

        /// Safely parses an address from a raw kernel `sockaddr` buffer.
        public static func fromSockAddr(_ ptr: UnsafeRawPointer, length: UInt32) -> Self? {
            guard length >= 2 else { return nil }
            let raw = ptr
            let platform = FS.File.backend.platform
            let family: UInt16
            if platform == .darwin {
                family = UInt16(raw.load(fromByteOffset: 1, as: UInt8.self))
            } else {
                family = raw.loadUnaligned(fromByteOffset: 0, as: UInt16.self)
            }

            switch family {
            case 1:  // AF_UNIX
                var storage = InlineArray<108, UInt8>(repeating: 0)
                let maxPath = platform == .darwin ? 104 : 108
                let scanLimit = min(Int(length) - 2, maxPath)
                var actualLen = 0
                for i in 0..<scanLimit {
                    let b = raw.load(fromByteOffset: 2 + i, as: UInt8.self)
                    if b == 0 { break }
                    storage[i] = b
                    actualLen += 1
                }
                return .unix(storage, length: UInt8(actualLen))

            case 2:  // AF_INET
                guard length >= 8 else { return nil }
                let port = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self))
                let address = UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                return .ipv4(address: address, port: port)

            case 10, 30:  // AF_INET6 (10 on Linux, 30 on Darwin)
                guard length >= 28 else { return nil }
                let port = UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self))
                let flowInfo = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
                var octets = InlineArray<16, UInt8>(repeating: 0)
                for i in 0..<16 {
                    octets[i] = raw.load(fromByteOffset: 8 + i, as: UInt8.self)
                }
                let scopeId = raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
                return .ipv6(octets: octets, port: port, flowInfo: flowInfo, scopeId: scopeId)

            default:
                return nil
            }
        }

        // MARK: - Inspection Properties

        /// Returns `true` if this is an IPv4 or IPv6 loopback address (`127.0.0.0/8` or `::1`).
        @inlinable
        public var isLoopback: Bool {
            switch self {
            case .ipv4(let addr, _):
                return (addr >> 24) == 0x7F
            case .ipv6(let octets, _, _, _):
                for i in 0..<15 {
                    if octets[i] != 0 { return false }
                }
                return octets[15] == 1
            case .unix:
                return false
            }
        }

        /// Returns `true` if this is an unspecified (wildcard `0.0.0.0` or `::`) address.
        @inlinable
        public var isUnspecified: Bool {
            switch self {
            case .ipv4(let addr, _):
                return addr == 0
            case .ipv6(let octets, _, _, _):
                for i in 0..<16 {
                    if octets[i] != 0 { return false }
                }
                return true
            case .unix(_, let len):
                return len == 0
            }
        }

        /// Returns `true` if this address belongs to the IPv4 domain.
        @inlinable
        public var isIPv4: Bool {
            if case .ipv4 = self { return true }
            return false
        }

        /// Returns `true` if this address belongs to the IPv6 domain.
        @inlinable
        public var isIPv6: Bool {
            if case .ipv6 = self { return true }
            return false
        }

        /// Returns `true` if this address belongs to the Unix domain.
        @inlinable
        public var isUnix: Bool {
            if case .unix = self { return true }
            return false
        }

        /// The port number associated with this address, if applicable (IPv4 or IPv6).
        @inlinable
        public var port: UInt16? {
            switch self {
            case .ipv4(_, let p):
                return p
            case .ipv6(_, let p, _, _):
                return p
            case .unix:
                return nil
            }
        }
    }
}

extension Net.Address {
    @inlinable
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.unix(let lArr, let lLen), .unix(let rArr, let rLen)):
            if lLen != rLen { return false }
            for i in 0..<Int(lLen) {
                if lArr[i] != rArr[i] { return false }
            }
            return true
        case (.ipv4(let lAddr, let lPort), .ipv4(let rAddr, let rPort)):
            return lAddr == rAddr && lPort == rPort
        case (.ipv6(let lOct, let lPort, let lFlow, let lScope), .ipv6(let rOct, let rPort, let rFlow, let rScope)):
            if lPort != rPort || lFlow != rFlow || lScope != rScope { return false }
            for i in 0..<16 {
                if lOct[i] != rOct[i] { return false }
            }
            return true
        default:
            return false
        }
    }
}
