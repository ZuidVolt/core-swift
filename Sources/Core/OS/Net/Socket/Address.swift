#if Net
    // Sources/Core/OS/Net/Socket/Address.swift

    extension Net {
        /// A stack-allocated, zero-heap socket address representation supporting Unix domain, IPv4, and IPv6.
        @frozen
        public enum Address: Sendable, BitwiseCopyable, Equatable, Hashable {
            case unix(InlineArray<108, UInt8>, length: UInt8)
            case ipv4(address: UInt32, port: UInt16)
            case ipv6(octets: InlineArray<16, UInt8>, port: UInt16, flowInfo: UInt32, scopeId: UInt32)

            // MARK: - Factory Helpers

            /// Creates a Unix domain socket address from a borrowed `PathSpan`.
            /// Fail-closed on over-long paths: `nil` when the path would not
            /// fit the platform `sun_path` (103 usable bytes on Darwin,
            /// 107 on Linux). Serializing a truncated path would bind or
            /// connect a socket the caller never named; over-long paths are
            /// rejected here, where the failure is visible, not at the
            /// syscall, where it would be silent.
            @inlinable
            public static func unix(_ path: PathSpan) -> Self? {
                let maxPath = IO.Backend.current.resolvedSocketABI.unixPathLimit
                guard path.count <= maxPath else { return nil }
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
                    var p = path
                    return p.withUTF8 { buf in
                        guard let base = buf.baseAddress else { return nil }
                        let span = StringSpan(Span(_unsafeStart: base, count: buf.count))
                        return Self.unix(PathSpan(span))
                    }
                }
            #endif

            /// Creates a socket address from a `Net.IP` and port.
            @inlinable
            public static func from(ip: Net.IP, port: UInt16, scopeId: UInt32 = 0) -> Self {
                switch ip {
                case .v4(let addr):
                    return .ipv4(address: addr, port: port)
                case .v6(let octets):
                    return .ipv6(octets: octets, port: port, flowInfo: 0, scopeId: scopeId)
                }
            }

            /// Extracts the `Net.IP` component of an IPv4 or IPv6 address (`nil` for Unix sockets).
            @inlinable
            public var ip: Net.IP? {
                switch self {
                case .ipv4(let addr, _): return .v4(addr)
                case .ipv6(let octets, _, _, _): return .v6(octets)
                case .unix: return nil
                }
            }

            /// Creates an IPv4 socket address from 4 octets and a port.
            @inlinable
            public static func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, port: UInt16) -> Self {
                let packed = (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
                return .ipv4(address: packed, port: port)
            }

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

            /// Parses an RFC 4291 / RFC 5952 IPv6 address from a `StringSpan` without any heap allocation.
            ///
            /// Supports standard 8-group notation (`2001:db8:85a3::8a2e:370:7334`) and compressed zero notation (`::1`, `::`, `fe80::`).
            public static func parseIPv6(_ span: StringSpan, port: UInt16 = 0) -> Self? {
                guard !span.isEmpty else { return nil }

                // Check for double colon `::`
                var doubleColonIdx: Int?
                var i = 0
                while i < span.count {
                    if span[i] == UInt8(ascii: ":"), i + 1 < span.count, span[i + 1] == UInt8(ascii: ":") {
                        if doubleColonIdx != nil { return nil }  // Multiple `::` is invalid
                        doubleColonIdx = i
                        i += 2
                        continue
                    }
                    i += 1
                }

                var head = InlineArray<8, UInt16>(repeating: 0)
                var headCount = 0
                var tail = InlineArray<8, UInt16>(repeating: 0)
                var tailCount = 0

                @inline(__always)
                func parseGroups(from start: Int, to end: Int, out: inout InlineArray<8, UInt16>, count: inout Int)
                    -> Bool {
                    var segStart = start
                    var j = start
                    while j <= end {
                        if j == end || span[j] == UInt8(ascii: ":") {
                            let segLen = j - segStart
                            guard segLen >= 1, segLen <= 4 else { return false }
                            var val: UInt16 = 0
                            for k in segStart..<j {
                                guard let nib = hexValue(span[k]) else { return false }
                                val = (val << 4) | UInt16(nib)
                            }
                            guard count < 8 else { return false }
                            out[count] = val
                            count += 1
                            segStart = j + 1
                        }
                        j += 1
                    }
                    return true
                }

                if let dIdx = doubleColonIdx {
                    // Parse prefix before `::`
                    if dIdx > 0 {
                        guard parseGroups(from: 0, to: dIdx, out: &head, count: &headCount) else { return nil }
                    }

                    // Parse suffix after `::`
                    let suffixStart = dIdx + 2
                    if suffixStart < span.count {
                        guard parseGroups(from: suffixStart, to: span.count, out: &tail, count: &tailCount) else {
                            return nil
                        }
                    }

                    guard headCount + tailCount <= 7 else { return nil }
                } else {
                    // No double colon: must be exactly 8 groups
                    guard parseGroups(from: 0, to: span.count, out: &head, count: &headCount) else { return nil }
                    guard headCount == 8 else { return nil }
                }

                let zeroCount = 8 - headCount - tailCount
                var octets = InlineArray<16, UInt8>(repeating: 0)
                var groupIdx = 0

                for h in 0..<headCount {
                    let g = head[h]
                    octets[groupIdx * 2] = UInt8(g >> 8)
                    octets[groupIdx * 2 + 1] = UInt8(g & 0xFF)
                    groupIdx += 1
                }
                groupIdx += zeroCount
                for t in 0..<tailCount {
                    let g = tail[t]
                    octets[groupIdx * 2] = UInt8(g >> 8)
                    octets[groupIdx * 2 + 1] = UInt8(g & 0xFF)
                    groupIdx += 1
                }

                return .ipv6(octets: octets, port: port, flowInfo: 0, scopeId: 0)
            }

            #if !Embedded
                /// Parses an IPv6 address from a Swift string.
                @inlinable
                public static func parseIPv6(_ string: String, port: UInt16 = 0) -> Self? {
                    var str = string
                    return str.withUTF8 { buf in
                        guard let base = buf.baseAddress else { return nil }
                        let span = StringSpan(Span(_unsafeStart: base, count: buf.count))
                        return parseIPv6(span, port: port)
                    }
                }
            #endif

            /// Parses a socket address from a `StringSpan` supporting:
            /// - IPv4: `"127.0.0.1:8080"` or `"127.0.0.1"`
            /// - Bracketed IPv6 with port: `"[::1]:8080"` or `"[fd7a:115c:a1e0::1]:25565"`
            /// - Bracketed IPv6 without port: `"[::1]"`
            /// - Bare IPv6 without port: `"::1"`, `"::"`, or `"fd7a:115c:a1e0::1"`
            public static func parse(_ span: StringSpan) -> Self? {
                guard !span.isEmpty else { return nil }

                // Bracketed IPv6: `[...]` or `[...]:PORT`
                if span[0] == UInt8(ascii: "[") {
                    var closeBracket: Int?
                    for i in 1..<span.count {
                        if span[i] == UInt8(ascii: "]") {
                            closeBracket = i
                            break
                        }
                    }
                    guard let close = closeBracket else { return nil }
                    let ipPart = span[1..<close]
                    var port: UInt16 = 0
                    if close + 1 < span.count {
                        guard span[close + 1] == UInt8(ascii: ":") else { return nil }
                        let portSpan = span[(close + 2)..<span.count]
                        guard let p = Net.parsePort(portSpan) else { return nil }
                        port = p
                    }
                    return parseIPv6(ipPart, port: port)
                }

                // Count colons to distinguish IPv4 from bare IPv6
                var firstColon: Int?
                var colonCount = 0
                for i in 0..<span.count {
                    if span[i] == UInt8(ascii: ":") {
                        if firstColon == nil { firstColon = i }
                        colonCount += 1
                    }
                }

                if colonCount == 1, let cIdx = firstColon {
                    let ipPart = span[0..<cIdx]
                    let portPart = span[(cIdx + 1)..<span.count]
                    guard let portVal = Net.parsePort(portPart) else { return nil }
                    return parseIPv4(ipPart, port: portVal)
                }
                if colonCount == 0 {
                    return parseIPv4(span, port: 0)
                }
                // Multiple colons without brackets -> bare IPv6 address without port
                return parseIPv6(span, port: 0)
            }

            // MARK: - Canonical Initializers

            /// Parses a socket address from a `StringSpan` supporting `"IP:PORT"`, `"IP"`, `"[IPv6]:PORT"`, or `"[IPv6]"`.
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

            /// Parses an IPv6 address from a `StringSpan`.
            @inlinable
            public init?(parsingIPv6 span: StringSpan, port: UInt16 = 0) {
                guard let addr = Self.parseIPv6(span, port: port) else { return nil }
                self = addr
            }

            #if !Embedded
                /// Parses a socket address from a Swift string supporting `"IP:PORT"`, `"IP"`, `"[IPv6]:PORT"`, or `"[IPv6]"`.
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

                /// Parses an IPv6 address from a Swift string.
                @inlinable
                public init?(parsingIPv6 string: String, port: UInt16 = 0) {
                    guard let addr = Self.parseIPv6(string, port: port) else { return nil }
                    self = addr
                }
            #endif

            #if !Embedded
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

            /// Stack scratch for a kernel `sockaddr`: 128 bytes, 8-byte aligned.
            ///
            /// `UInt64` storage is deliberate. `sockaddr_in6` contains 32-bit
            /// port/flow/scope fields and `sockaddr_storage` is 8-byte aligned
            /// on 64-bit targets; a `UInt8` (or even `UInt32`) allocation only
            /// promises weaker alignment, and passing a misaligned pointer to
            /// the kernel is undefined behavior on strict-alignment CPUs.
            @inlinable
            internal static func withSockAddrScratch<R, E: Error>(
                _ body: (UnsafeMutableRawPointer, Int) throws(E) -> R
            ) rethrows -> R {
                try withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 16) { buffer in
                    buffer.initialize(repeating: 0)
                    return try body(UnsafeMutableRawPointer(buffer.baseAddress!), buffer.count * MemoryLayout<UInt64>.size)
                }
            }

            @inline(always)
            @inlinable
            internal static func writeSockAddrHeader(
                _ base: UnsafeMutablePointer<UInt8>,
                family: UInt8,
                len: UInt8,
                abi: IO.SocketABI
            ) {
                switch abi.sockAddrLayout {
                case .bsd:
                    base[0] = len
                    base[1] = family
                case .posix:
                    base[0] = family
                    base[1] = 0
                }
            }

            /// Formats this address into a stack-allocated POSIX `sockaddr` buffer.
            @inlinable
            public func withSockAddr<R, E: Error>(_ body: (UnsafeRawPointer, UInt32) throws(E) -> R) rethrows -> R {
                try withSockAddr(abi: IO.Backend.current.resolvedSocketABI, body)
            }

            /// Formats this address using an already-resolved ABI.
            ///
            /// Callers that hold a backend for the whole operation pass its
            /// ABI here instead of re-reading `IO.Backend.current`.
            @inlinable
            internal func withSockAddr<R, E: Error>(
                abi: IO.SocketABI,
                _ body: (UnsafeRawPointer, UInt32) throws(E) -> R
            ) rethrows -> R {
                try Self.withSockAddrScratch { rawBase, _ in
                    let base = rawBase.assumingMemoryBound(to: UInt8.self)
                    let addrLen: UInt32

                    switch self {
                    case .unix(let pathBytes, let length):
                        let pathCount = Int(length)
                        let maxLen = abi.unixSockAddrLimit
                        let maxPath = abi.unixPathLimit
                        let pathClamped = min(pathCount, maxPath)
                        let totalLen = UInt8(min(2 + pathClamped + 1, maxLen))

                        Self.writeSockAddrHeader(base, family: 1, len: totalLen, abi: abi)
                        for i in 0..<pathClamped {
                            base[2 + i] = pathBytes[i]
                        }
                        base[2 + pathClamped] = 0  // Explicit null terminator
                        addrLen = UInt32(totalLen)

                    case .ipv4(let address, let port):
                        Self.writeSockAddrHeader(base, family: 2, len: 16, abi: abi)
                        rawBase.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
                        rawBase.storeBytes(of: address.bigEndian, toByteOffset: 4, as: UInt32.self)
                        addrLen = 16

                    case .ipv6(let octets, let port, let flowInfo, let scopeId):
                        Self.writeSockAddrHeader(base, family: UInt8(abi.ipv6Family), len: 28, abi: abi)
                        rawBase.storeBytes(of: port.bigEndian, toByteOffset: 2, as: UInt16.self)
                        rawBase.storeBytes(of: flowInfo, toByteOffset: 4, as: UInt32.self)
                        rawBase.storeBytes(of: octets, toByteOffset: 8, as: InlineArray<16, UInt8>.self)
                        rawBase.storeBytes(of: scopeId, toByteOffset: 24, as: UInt32.self)
                        addrLen = 28
                    }

                    return try body(UnsafeRawPointer(base), addrLen)
                }
            }

            /// Safely parses an address from a raw kernel `sockaddr` buffer.
            public static func fromSockAddr(_ ptr: UnsafeRawPointer, length: UInt32) -> Self? {
                fromSockAddr(ptr, length: length, abi: IO.Backend.current.resolvedSocketABI)
            }

            /// Safely parses an address from a raw kernel `sockaddr` buffer
            /// using an already-resolved ABI.
            ///
            /// Callers that hold a backend for the whole operation pass its
            /// ABI here instead of re-reading `IO.Backend.current`.
            @inlinable
            internal static func fromSockAddr(_ ptr: UnsafeRawPointer, length: UInt32, abi: IO.SocketABI) -> Self? {
                guard length >= 2 else { return nil }
                let raw = ptr
                let family: UInt16
                switch abi.sockAddrLayout {
                case .bsd:
                    family = UInt16(raw.load(fromByteOffset: 1, as: UInt8.self))
                case .posix:
                    family = raw.loadUnaligned(fromByteOffset: 0, as: UInt16.self)
                }

                switch family {
                case 1:  // AF_UNIX
                    var storage = InlineArray<108, UInt8>(repeating: 0)
                    let maxPath = abi.sockAddrLayout == .bsd ? 104 : 108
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
                    let octets = raw.loadUnaligned(fromByteOffset: 8, as: InlineArray<16, UInt8>.self)
                    let scopeId = raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
                    return .ipv6(octets: octets, port: port, flowInfo: flowInfo, scopeId: scopeId)

                default:
                    return nil
                }
            }

            // MARK: - ABI Validation

            /// Validates the backend's declared sockaddr ABI before the first
            /// socket exists.
            ///
            /// Called from socket creation so a backend whose `platform` or
            /// `socketABI` was configured in the wrong order - or never - fails
            /// at the first socket instead of silently serializing a header the
            /// kernel/library cannot parse. Virtual and mock backends simulate
            /// other platforms, so only real host backends are checked against
            /// the C library actually linked into this process.
            internal static func checkSockAddrABI(_ backend: borrowing IO.Backend) {
                let abi = backend.resolvedSocketABI
                assert(
                    abi.unixSockAddrLimit <= 128,
                    "sockaddr_un (\(abi.unixSockAddrLimit) B) exceeds the 128-byte stack scratch")
                assert(
                    abi.ipv6Family > 0 && abi.ipv6Family <= Int32(UInt8.max),
                    "AF_INET6 \(abi.ipv6Family) does not fit a BSD family byte")
                #if !Embedded
                    // Only the natural host platform with no explicit override is
                    // checked: an explicit `socketABI` or a simulated platform is
                    // a deliberate choice (tests, cross-target harnesses), not an
                    // init-order accident.
                    if backend.usesHostReactor, backend.socketABI == nil, backend.platform == .current {
                        #if canImport(Darwin)
                            assert(
                                abi.sockAddrLayout == .bsd,
                                "Darwin host backend must use the BSD sockaddr layout, got \(abi)")
                        #elseif canImport(Glibc) || canImport(Musl)
                            assert(
                                abi.sockAddrLayout == .posix,
                                "Linux host backend must use the POSIX sockaddr layout, got \(abi)")
                        #endif
                    }
                #endif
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

        public func hash(into hasher: inout Hasher) {
            switch self {
            case .unix(let path, let len):
                hasher.combine(UInt8(1))
                hasher.combine(len)
                for i in 0..<Int(len) {
                    hasher.combine(path[i])
                }
            case .ipv4(let addr, let port):
                hasher.combine(UInt8(4))
                hasher.combine(addr)
                hasher.combine(port)
            case .ipv6(let octets, let port, let flowInfo, let scopeId):
                hasher.combine(UInt8(6))
                for i in 0..<16 {
                    hasher.combine(octets[i])
                }
                hasher.combine(port)
                hasher.combine(flowInfo)
                hasher.combine(scopeId)
            }
        }
    }

#endif
