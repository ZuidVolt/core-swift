// Sources/Core/OS/IO/Socket/Address.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

extension IO.Socket {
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

        // MARK: - SockAddr Serialization & Parsing

        /// Formats this address into a stack-allocated POSIX `sockaddr` buffer.
        @inlinable
        public func withSockAddr<R>(_ body: (UnsafeRawPointer, UInt32) throws -> R) rethrows -> R {
            let platform = FS.File.backend.platform
            return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buffer in
                buffer.initialize(repeating: 0)
                let base = buffer.baseAddress!
                let addrLen: UInt32

                switch self {
                case .unix(let pathBytes, let length):
                    let pathCount = Int(length)
                    if platform == .darwin {
                        base[0] = UInt8(min(2 + pathCount + 1, 108))
                        base[1] = 1  // AF_UNIX
                    } else {
                        base[0] = 1  // AF_UNIX low byte
                        base[1] = 0  // AF_UNIX high byte
                    }
                    for i in 0..<pathCount {
                        base[2 + i] = pathBytes[i]
                    }
                    base[2 + pathCount] = 0  // Explicit null terminator
                    addrLen = UInt32(min(2 + pathCount + 1, 108))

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
                    UnsafeMutableRawPointer(base).storeBytes(of: flowInfo, toByteOffset: 4, as: UInt32.self)
                    for i in 0..<16 {
                        base[8 + i] = octets[i]
                    }
                    UnsafeMutableRawPointer(base).storeBytes(of: scopeId, toByteOffset: 24, as: UInt32.self)
                    addrLen = 28
                }

                return try body(UnsafeRawPointer(base), addrLen)
            }
        }

        /// Safely parses an address from a raw kernel `sockaddr` buffer.
        public static func fromSockAddr(_ ptr: UnsafeRawPointer, length: UInt32) -> Self? {
            guard length >= 2 else { return nil }
            let raw = ptr
            let family: UInt16
            if FS.File.backend.platform == .darwin {
                family = UInt16(raw.load(fromByteOffset: 1, as: UInt8.self))
            } else {
                family = raw.load(fromByteOffset: 0, as: UInt16.self)
            }

            switch family {
            case 1:  // AF_UNIX
                var storage = InlineArray<108, UInt8>(repeating: 0)
                let maxPath = min(Int(length) - 2, 108)
                var actualLen = 0
                for i in 0..<maxPath {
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

                let flowInfo = raw.load(fromByteOffset: 4, as: UInt32.self)
                var octets = InlineArray<16, UInt8>(repeating: 0)
                for i in 0..<16 {
                    octets[i] = raw.load(fromByteOffset: 8 + i, as: UInt8.self)
                }
                let scopeId = raw.load(fromByteOffset: 24, as: UInt32.self)
                return .ipv6(octets: octets, port: port, flowInfo: flowInfo, scopeId: scopeId)

            default:
                return nil
            }
        }
    }
}

extension IO.Socket.Address {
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
