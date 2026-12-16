// Sources/Core/DataStructures/UUID.swift
//
// Zero-allocation, Embedded-safe RFC 9562 UUID (v4 random, v7 Unix-epoch sortable).
// Stored inline as two big-endian UInt64 words (16 bytes, BitwiseCopyable) so
// `<` is strictly lexicographic byte-order (making UUID.v7() naturally time-sortable).

public struct UUID: Sendable, BitwiseCopyable, Equatable, Hashable, Comparable {
    /// Most-significant 64 bits (bytes 0...7 in big-endian order).
    public var high: UInt64
    /// Least-significant 64 bits (bytes 8...15 in big-endian order).
    public var low: UInt64

    public static let zero = Self(high: 0, low: 0)

    @inline(__always)
    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// Initializes from an exact 16-byte big-endian `ByteSpan`. Returns `nil` if `bytes.count != 16`.
    public init?(bytes: ByteSpan) {
        guard bytes.count == 16 else { return nil }
        var hi: UInt64 = 0
        var lo: UInt64 = 0
        bytes.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            hi =
                (UInt64(p[0]) << 56) | (UInt64(p[1]) << 48) | (UInt64(p[2]) << 40) | (UInt64(p[3]) << 32)
                | (UInt64(p[4]) << 24) | (UInt64(p[5]) << 16) | (UInt64(p[6]) << 8) | UInt64(p[7])
            lo =
                (UInt64(p[8]) << 56) | (UInt64(p[9]) << 48) | (UInt64(p[10]) << 40) | (UInt64(p[11]) << 32)
                | (UInt64(p[12]) << 24) | (UInt64(p[13]) << 16) | (UInt64(p[14]) << 8) | UInt64(p[15])
        }
        self.high = hi
        self.low = lo
    }

    @inline(__always)
    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.high != rhs.high { return lhs.high < rhs.high }
        return lhs.low < rhs.low
    }

    // MARK: - Generators

    /// Generates an RFC 9562 Version 4 (random) UUID using `Entropy.Backend.current`.
    public static func v4() throws(Entropy.Error) -> Self {
        let r0 = try Entropy.nextUInt64()
        let r1 = try Entropy.nextUInt64()
        // Version 4: bits 48..51 (high nibble of byte 6 = bits 12..15 of `high`) = 0100
        let hi = (r0 & 0xFFFF_FFFF_FFFF_0FFF) | 0x0000_0000_0000_4000
        // Variant 1 (RFC 9562): top 2 bits of byte 8 (bits 62..63 of `low`) = 10
        let lo = (r1 & 0x3FFF_FFFF_FFFF_FFFF) | 0x8000_0000_0000_0000
        return Self(high: hi, low: lo)
    }

    /// Generates an RFC 9562 Version 7 (Unix-epoch millisecond sortable) UUID
    /// using `WallClock.now()` and `Entropy.Backend.current`.
    public static func v7() throws(Entropy.Error) -> Self {
        let unixMs = UInt64(max(0, WallClock.now().epochNanos / 1_000_000))
        return try v7(unixMilliseconds: unixMs)
    }

    /// Generates an RFC 9562 Version 7 UUID for an explicit Unix millisecond timestamp.
    public static func v7(unixMilliseconds: UInt64) throws(Entropy.Error) -> Self {
        let r0 = try Entropy.nextUInt64()
        let r1 = try Entropy.nextUInt64()
        // Top 48 bits: unix_ts_ms, next 4 bits: version 7 (0x7), bottom 12 bits: rand_a
        let hi = ((unixMilliseconds & 0xFFFF_FFFF_FFFF) << 16) | 0x7000 | (r0 & 0x0FFF)
        // Top 2 bits: variant 10, bottom 62 bits: rand_b
        let lo = (r1 & 0x3FFF_FFFF_FFFF_FFFF) | 0x8000_0000_0000_0000
        return Self(high: hi, low: lo)
    }

    /// RFC 9562 version nibble (e.g. `4` for v4, `7` for v7).
    @inline(__always)
    public var version: UInt8 {
        UInt8((high >> 12) & 0x0F)
    }

    /// Extracts the 48-bit Unix millisecond timestamp from a Version 7 UUID.
    @inline(__always)
    public var v7UnixMilliseconds: UInt64 {
        high >> 16
    }

    // MARK: - Formatting & Parsing (Zero-Alloc)

    /// Writes the 36-byte canonical lowercase UUID (`xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`)
    /// into `destination`, returning `36`.
    @discardableResult
    public func format(into destination: inout MutableByteSpan) -> Int {
        precondition(destination.count >= 36, "UUID format destination must be at least 36 bytes")
        let digits = Hex.lower.utf8Start
        let hi = high
        let lo = low
        destination.withUnsafeMutableBufferPointer { dst in
            guard let d = dst.baseAddress else { return }
            @inline(__always)
            func writeHex(_ word: UInt64, shift: Int, at idx: Int) {
                let b = Int((word >> shift) & 0xFF)
                d[idx] = digits[b >> 4]
                d[idx + 1] = digits[b & 0x0F]
            }
            writeHex(hi, shift: 56, at: 0)
            writeHex(hi, shift: 48, at: 2)
            writeHex(hi, shift: 40, at: 4)
            writeHex(hi, shift: 32, at: 6)
            d[8] = 45  // '-'
            writeHex(hi, shift: 24, at: 9)
            writeHex(hi, shift: 16, at: 11)
            d[13] = 45
            writeHex(hi, shift: 8, at: 14)
            writeHex(hi, shift: 0, at: 16)
            d[18] = 45
            writeHex(lo, shift: 56, at: 19)
            writeHex(lo, shift: 48, at: 21)
            d[23] = 45
            writeHex(lo, shift: 40, at: 24)
            writeHex(lo, shift: 32, at: 26)
            writeHex(lo, shift: 24, at: 28)
            writeHex(lo, shift: 16, at: 30)
            writeHex(lo, shift: 8, at: 32)
            writeHex(lo, shift: 0, at: 34)
        }
        return 36
    }

    /// Parses a canonical 36-byte hyphenated UUID (`8-4-4-4-12`, either case).
    public static func parse(_ span: ByteSpan) -> Self? {
        guard span.count == 36 else { return nil }
        guard span[8] == 45, span[13] == 45, span[18] == 45, span[23] == 45 else { return nil }

        @inline(__always)
        func parseByte(_ offset: Int, bad: inout UInt8) -> UInt64 {
            let h = Hex.value(span[offset])
            let l = Hex.value(span[offset + 1])
            bad |= h | l
            return UInt64((h << 4) | (l & 0x0F))
        }

        var bad: UInt8 = 0
        let hi =
            (parseByte(0, bad: &bad) << 56) | (parseByte(2, bad: &bad) << 48)
            | (parseByte(4, bad: &bad) << 40) | (parseByte(6, bad: &bad) << 32)
            | (parseByte(9, bad: &bad) << 24) | (parseByte(11, bad: &bad) << 16)
            | (parseByte(14, bad: &bad) << 8) | parseByte(16, bad: &bad)
        let lo =
            (parseByte(19, bad: &bad) << 56) | (parseByte(21, bad: &bad) << 48)
            | (parseByte(24, bad: &bad) << 40) | (parseByte(26, bad: &bad) << 32)
            | (parseByte(28, bad: &bad) << 24) | (parseByte(30, bad: &bad) << 16)
            | (parseByte(32, bad: &bad) << 8) | parseByte(34, bad: &bad)

        guard (bad & 0xF0) == 0 else { return nil }
        return Self(high: hi, low: lo)
    }
}

#if !Embedded
    extension UUID: CustomStringConvertible {
        public var description: String {
            String(unsafeUninitializedCapacity: 36) { buf in
                var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
                return format(into: &span)
            }
        }

        public init?(_ string: String) {
            var copy = string
            guard
                let parsed = copy.withUTF8({ utf8 in
                    Self.parse(ByteSpan(Span(_unsafeElements: utf8)))
                })
            else {
                return nil
            }
            self = parsed
        }
    }
#endif
