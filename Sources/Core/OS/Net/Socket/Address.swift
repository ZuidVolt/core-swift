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

        // MARK: - SockAddr Serialization & Parsing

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

                    if platform == .darwin {
                        base[0] = UInt8(min(2 + pathClamped + 1, maxLen))
                        base[1] = 1  // AF_UNIX
                    } else {
                        base[0] = 1  // AF_UNIX low byte
                        base[1] = 0  // AF_UNIX high byte
                    }
                    for i in 0..<pathClamped {
                        base[2 + i] = pathBytes[i]
                    }
                    base[2 + pathClamped] = 0  // Explicit null terminator
                    addrLen = UInt32(min(2 + pathClamped + 1, maxLen))

                case .ipv4(let address, let port):
                    if platform == .darwin {
                        base[0] = 16  // sin_len
                        base[1] = 2  // AF_INET
                    } else {
                        base[0] = 2  // AF_INET
                        base[1] = 0
                    }
                    base[2] = UInt8((port >> 8) & 0xFF)
                    base[3] = UInt8(port & 0xFF)
                    base[4] = UInt8((address >> 24) & 0xFF)
                    base[5] = UInt8((address >> 16) & 0xFF)
                    base[6] = UInt8((address >> 8) & 0xFF)
                    base[7] = UInt8(address & 0xFF)
                    addrLen = 16

                case .ipv6(let octets, let port, let flowInfo, let scopeId):
                    if platform == .darwin {
                        base[0] = 28  // sin6_len
                        base[1] = 30  // AF_INET6 on Darwin
                    } else {
                        base[0] = 10  // AF_INET6 on Linux
                        base[1] = 0
                    }
                    base[2] = UInt8((port >> 8) & 0xFF)
                    base[3] = UInt8(port & 0xFF)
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
                let portHigh = UInt16(raw.load(fromByteOffset: 2, as: UInt8.self))
                let portLow = UInt16(raw.load(fromByteOffset: 3, as: UInt8.self))
                let port = (portHigh << 8) | portLow

                let a0 = UInt32(raw.load(fromByteOffset: 4, as: UInt8.self))
                let a1 = UInt32(raw.load(fromByteOffset: 5, as: UInt8.self))
                let a2 = UInt32(raw.load(fromByteOffset: 6, as: UInt8.self))
                let a3 = UInt32(raw.load(fromByteOffset: 7, as: UInt8.self))
                let address = (a0 << 24) | (a1 << 16) | (a2 << 8) | a3
                return .ipv4(address: address, port: port)

            case 10, 30:  // AF_INET6 (10 on Linux, 30 on Darwin)
                guard length >= 28 else { return nil }
                let portHigh = UInt16(raw.load(fromByteOffset: 2, as: UInt8.self))
                let portLow = UInt16(raw.load(fromByteOffset: 3, as: UInt8.self))
                let port = (portHigh << 8) | portLow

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
