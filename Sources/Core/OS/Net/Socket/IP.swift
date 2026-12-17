#if Net
    // Sources/Core/OS/Net/Socket/IP.swift
    //
    // Zero-allocation, stack-allocated IP address and CIDR prefix types inspired by
    // Go's `net/netip` (Tailscale) and Rust's `std::net::IpAddr`.
    //
    // `Net.IP` and `Net.Prefix` are `BitwiseCopyable`, `Hashable`, and `Sendable`
    // with zero heap allocations, making them safe for routing tables, ACLs,
    // Tailscale CGNAT/ULA checks, and Thread/Matter IPv6 multicast on bare metal.

    extension Net {
        /// A stack-allocated, zero-heap IPv4 or IPv6 address (without port).
        @frozen
        public enum IP: Sendable, BitwiseCopyable, Equatable, Hashable {
            case v4(UInt32)
            case v6(InlineArray<16, UInt8>)

            // MARK: - Constructors

            @inlinable
            public static func v4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Self {
                let packed = (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
                return .v4(packed)
            }

            public static let loopbackV4: Self = .v4(127, 0, 0, 1)
            public static let unspecifiedV4: Self = .v4(0)
            public static let loopbackV6: Self = .v6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
            public static let unspecifiedV6: Self = .v6(InlineArray(repeating: 0))

            // MARK: - Classification Predicates

            @inlinable
            public var isV4: Bool {
                if case .v4 = self { return true }
                return false
            }

            @inlinable
            public var isV6: Bool {
                if case .v6 = self { return true }
                return false
            }

            @inlinable
            public var bitLength: UInt8 {
                isV4 ? 32 : 128
            }

            @inlinable
            public var isLoopback: Bool {
                switch self {
                case .v4(let addr):
                    return (addr >> 24) == 127
                case .v6(let octets):
                    for i in 0..<15 {
                        if octets[i] != 0 { return false }
                    }
                    return octets[15] == 1
                }
            }

            @inlinable
            public var isUnspecified: Bool {
                switch self {
                case .v4(let addr):
                    return addr == 0
                case .v6(let octets):
                    for i in 0..<16 {
                        if octets[i] != 0 { return false }
                    }
                    return true
                }
            }

            /// RFC 1918 private IPv4 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)
            /// or RFC 4193 Unique Local IPv6 (`fc00::/7`, used by Thread & Tailscale).
            @inlinable
            public var isPrivate: Bool {
                switch self {
                case .v4(let addr):
                    let b0 = UInt8(truncatingIfNeeded: addr >> 24)
                    let b1 = UInt8(truncatingIfNeeded: addr >> 16)
                    return b0 == 10
                        || (b0 == 172 && (b1 & 0xF0) == 16)
                        || (b0 == 192 && b1 == 168)
                case .v6(let octets):
                    return (octets[0] & 0xFE) == 0xFC
                }
            }

            /// RFC 6598 Shared Address Space / CGNAT (`100.64.0.0/10`, used by Tailscale IPv4).
            @inlinable
            public var isCGNAT: Bool {
                guard case .v4(let addr) = self else { return false }
                return (addr & 0xFFC0_0000) == 0x6440_0000
            }

            /// RFC 4193 Unique Local IPv6 (`fc00::/7`, used by Thread ULA `fd00::/8` and Tailscale `fd7a:115c:a1e0::/48`).
            @inlinable
            public var isUniqueLocal: Bool {
                guard case .v6(let octets) = self else { return false }
                return (octets[0] & 0xFE) == 0xFC
            }

            /// Link-local address (`169.254.0.0/16` for IPv4, `fe80::/10` for IPv6).
            @inlinable
            public var isLinkLocal: Bool {
                switch self {
                case .v4(let addr):
                    return (addr & 0xFFFF_0000) == 0xA9FE_0000
                case .v6(let octets):
                    return octets[0] == 0xFE && (octets[1] & 0xC0) == 0x80
                }
            }

            /// Multicast address (`224.0.0.0/4` for IPv4, `ff00::/8` for IPv6 — mDNS, Matter, Thread).
            @inlinable
            public var isMulticast: Bool {
                switch self {
                case .v4(let addr):
                    return (addr & 0xF000_0000) == 0xE000_0000
                case .v6(let octets):
                    return octets[0] == 0xFF
                }
            }

            /// Returns `true` if this is an IPv4-mapped IPv6 address (`::ffff:0:0/96`).
            @inlinable
            public var isIPv4Mapped: Bool {
                guard case .v6(let octets) = self else { return false }
                for i in 0..<10 {
                    if octets[i] != 0 { return false }
                }
                return octets[10] == 0xFF && octets[11] == 0xFF
            }

            /// Normalizes an IPv4-mapped IPv6 address (`::ffff:a.b.c.d`) back to `.v4(a.b.c.d)`.
            /// Leaves native IPv4 and IPv6 addresses unchanged (mirrors Go `netip.Addr.Unmap()`).
            @inlinable
            public func unmapped() -> Self {
                guard case .v6(let octets) = self, isIPv4Mapped else { return self }
                return .v4(octets[12], octets[13], octets[14], octets[15])
            }

            /// Maps an IPv4 address to an IPv4-mapped IPv6 address (`::ffff:a.b.c.d`).
            /// Leaves IPv6 addresses unchanged.
            @inlinable
            public func mappedV6() -> Self {
                guard case .v4(let addr) = self else { return self }
                let octets: InlineArray<16, UInt8> = [
                    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF,
                    UInt8(truncatingIfNeeded: addr >> 24),
                    UInt8(truncatingIfNeeded: addr >> 16),
                    UInt8(truncatingIfNeeded: addr >> 8),
                    UInt8(truncatingIfNeeded: addr),
                ]
                return .v6(octets)
            }

            // MARK: - Parsing & Formatting

            /// Parses an IPv4 or IPv6 literal from a `StringSpan` with zero heap allocations.
            public static func parse(_ span: StringSpan) -> Self? {
                if let addr = Net.Address.parseIPv4(span, port: 0), case .ipv4(let v, _) = addr {
                    return .v4(v)
                }
                if let addr = Net.Address.parseIPv6(span, port: 0), case .ipv6(let octets, _, _, _) = addr {
                    return .v6(octets)
                }
                return nil
            }

            #if !Embedded
                public static func parse(_ string: String) -> Self? {
                    var result: Self?
                    string.utf8.withContiguousStorageIfAvailable { buf in
                        result = parse(StringSpan(Span(_unsafeElements: buf)))
                    }
                    if result != nil { return result }
                    let copy = Array(string.utf8)
                    return parse(StringSpan(copy.span))
                }
            #endif

            /// Formats this IP address into `dst` (dotted-quad for IPv4, canonical RFC 5952
            /// compressed hex for IPv6). Returns bytes written, or `nil` if `dst` is too small.
            public func format(into dst: inout MutableByteSpan) -> Int? {
                switch self {
                case .v4(let addr):
                    var pos = 0
                    let octets: (UInt8, UInt8, UInt8, UInt8) = (
                        UInt8(truncatingIfNeeded: addr >> 24),
                        UInt8(truncatingIfNeeded: addr >> 16),
                        UInt8(truncatingIfNeeded: addr >> 8),
                        UInt8(truncatingIfNeeded: addr)
                    )
                    let arr: InlineArray<4, UInt8> = [octets.0, octets.1, octets.2, octets.3]
                    for idx in 0..<4 {
                        if idx > 0 {
                            guard pos < dst.count else { return nil }
                            dst[pos] = 0x2E  // '.'
                            pos += 1
                        }
                        let v = arr[idx]
                        if v >= 100 {
                            guard pos + 3 <= dst.count else { return nil }
                            dst[pos] = 0x30 &+ (v / 100)
                            dst[pos + 1] = 0x30 &+ ((v / 10) % 10)
                            dst[pos + 2] = 0x30 &+ (v % 10)
                            pos += 3
                        } else if v >= 10 {
                            guard pos + 2 <= dst.count else { return nil }
                            dst[pos] = 0x30 &+ (v / 10)
                            dst[pos + 1] = 0x30 &+ (v % 10)
                            pos += 2
                        } else {
                            guard pos + 1 <= dst.count else { return nil }
                            dst[pos] = 0x30 &+ v
                            pos += 1
                        }
                    }
                    return pos

                case .v6(let octets):
                    var groups: InlineArray<8, UInt16> = InlineArray(repeating: 0)
                    for i in 0..<8 {
                        groups[i] = (UInt16(octets[i * 2]) << 8) | UInt16(octets[i * 2 + 1])
                    }
                    // Find longest run of >= 2 consecutive zero groups (RFC 5952).
                    var bestStart = -1
                    var bestLen = 0
                    var curStart = -1
                    var curLen = 0
                    for i in 0..<8 {
                        if groups[i] == 0 {
                            if curStart == -1 {
                                curStart = i
                                curLen = 1
                            } else {
                                curLen += 1
                            }
                            if curLen > bestLen, curLen >= 2 {
                                bestStart = curStart
                                bestLen = curLen
                            }
                        } else {
                            curStart = -1
                            curLen = 0
                        }
                    }

                    var pos = 0
                    var i = 0
                    while i < 8 {
                        if i == bestStart {
                            guard pos + 2 <= dst.count else { return nil }
                            dst[pos] = 0x3A  // ':'
                            dst[pos + 1] = 0x3A  // ':'
                            pos += 2
                            i += bestLen
                            continue
                        }
                        if i > 0, !(bestStart != -1 && i == bestStart + bestLen) {
                            guard pos < dst.count else { return nil }
                            dst[pos] = 0x3A  // ':'
                            pos += 1
                        }
                        let g = groups[i]
                        var started = false
                        for shift in [12, 8, 4, 0] {
                            let nibble = UInt8((g >> shift) & 0xF)
                            if nibble != 0 || started || shift == 0 {
                                started = true
                                guard pos < dst.count else { return nil }
                                dst[pos] = nibble < 10 ? (0x30 &+ nibble) : (0x61 &+ (nibble &- 10))
                                pos += 1
                            }
                        }
                        i += 1
                    }
                    return pos
                }
            }

            // MARK: - Equatable & Hashable

            public static func == (lhs: Self, rhs: Self) -> Bool {
                switch (lhs, rhs) {
                case (.v4(let a), .v4(let b)):
                    return a == b
                case (.v6(let a), .v6(let b)):
                    for i in 0..<16 {
                        if a[i] != b[i] { return false }
                    }
                    return true
                default:
                    return false
                }
            }

            public func hash(into hasher: inout Hasher) {
                switch self {
                case .v4(let a):
                    hasher.combine(UInt8(4))
                    hasher.combine(a)
                case .v6(let octets):
                    hasher.combine(UInt8(6))
                    for i in 0..<16 {
                        hasher.combine(octets[i])
                    }
                }
            }
        }

        /// A stack-allocated, zero-heap CIDR prefix (`IP` + prefix bit length),
        /// matching Go's `netip.Prefix`.
        @frozen
        public struct Prefix: Sendable, BitwiseCopyable, Equatable, Hashable {
            public let ip: IP
            public let bits: UInt8

            public init?(ip: IP, bits: UInt8) {
                guard bits <= ip.bitLength else { return nil }
                self.ip = ip
                self.bits = bits
            }

            /// Returns the canonical masked prefix with all host bits zeroed.
            public func masked() -> Self {
                switch ip {
                case .v4(let addr):
                    let mask: UInt32 = bits == 0 ? 0 : (~UInt32(0) << (32 - bits))
                    return Self(ip: .v4(addr & mask), bits: bits)!
                case .v6(let octets):
                    var out = octets
                    let fullBytes = Int(bits / 8)
                    let remBits = Int(bits % 8)
                    if fullBytes < 16 {
                        if remBits > 0 {
                            let mask = UInt8(0xFF) << (8 - remBits)
                            out[fullBytes] &= mask
                        }
                        let zeroStart = remBits > 0 ? fullBytes + 1 : fullBytes
                        for i in zeroStart..<16 {
                            out[i] = 0
                        }
                    }
                    return Self(ip: .v6(out), bits: bits)!
                }
            }

            /// Returns `true` if `candidate` falls inside this CIDR prefix.
            public func contains(_ candidate: IP) -> Bool {
                switch (ip, candidate) {
                case (.v4(let net), .v4(let host)):
                    if bits == 0 { return true }
                    let mask: UInt32 = ~UInt32(0) << (32 - bits)
                    return (net & mask) == (host & mask)
                case (.v6(let net), .v6(let host)):
                    let fullBytes = Int(bits / 8)
                    for i in 0..<fullBytes {
                        if net[i] != host[i] { return false }
                    }
                    let remBits = Int(bits % 8)
                    if remBits > 0, fullBytes < 16 {
                        let mask = UInt8(0xFF) << (8 - remBits)
                        return (net[fullBytes] & mask) == (host[fullBytes] & mask)
                    }
                    return true
                default:
                    return false
                }
            }

            /// Returns `true` if this prefix and `other` share at least one IP address.
            public func overlaps(_ other: Self) -> Bool {
                guard ip.isV4 == other.ip.isV4 else { return false }
                if bits <= other.bits {
                    return contains(other.ip)
                }
                return other.contains(ip)
            }

            /// Parses a CIDR string like `"100.64.0.0/10"` or `"fd7a:115c:a1e0::/48"`.
            public static func parse(_ span: StringSpan) -> Self? {
                let bytes = span.bytes
                var slashIndex: Int?
                for i in 0..<bytes.count {
                    if bytes[i] == 0x2F {  // '/'
                        slashIndex = i
                        break
                    }
                }
                guard let slash = slashIndex, slash > 0, slash + 1 < bytes.count else { return nil }
                let ipSpan = StringSpan(bytes.extracting(0..<slash))
                guard let ip = IP.parse(ipSpan) else { return nil }

                var parsedBits: UInt16 = 0
                for i in (slash + 1)..<bytes.count {
                    let b = bytes[i]
                    guard b >= 0x30, b <= 0x39 else { return nil }
                    parsedBits = parsedBits * 10 + UInt16(b - 0x30)
                    if parsedBits > 128 { return nil }
                }
                return Self(ip: ip, bits: UInt8(parsedBits))
            }

            #if !Embedded
                public static func parse(_ string: String) -> Self? {
                    var result: Self?
                    string.utf8.withContiguousStorageIfAvailable { buf in
                        result = parse(StringSpan(Span(_unsafeElements: buf)))
                    }
                    if result != nil { return result }
                    let copy = Array(string.utf8)
                    return parse(StringSpan(copy.span))
                }
            #endif
        }
    }
#endif
