// Sources/Core/DataStructures/Base64.swift
//
// RFC 4648 §4 (standard) and §5 (URL-safe) Base64 codec.
// Span-in / span-out, zero heap allocation, Embedded-safe.
//
// Canonical decode: non-zero trailing pad bits are rejected (§3.5) so every
// byte string has a unique accepted encoding. No whitespace skipping.

import CoreCxx

public enum Base64 {
    public enum Alphabet: Sendable {
        /// RFC 4648 §4 (`+`, `/`).
        case standard
        /// RFC 4648 §5 (`-`, `_`).
        case urlSafe
    }

    public enum Padding: Sendable {
        /// Encode emits `=`; decode requires `=` padding (`length % 4 == 0`).
        case required
        /// Encode omits `=`; decode rejects any `=`.
        case omitted
        /// Encode emits `=`; decode accepts padded or unpadded input.
        case optional
    }

    public enum DecodeError: Error, Sendable, Equatable {
        case invalidByte(offset: Int)
        case invalidLength
        case invalidPadding
        case nonCanonicalTrailingBits
        case outputTooSmall
    }

    // MARK: - Sizing

    /// Exact encoded byte count for `byteCount` input bytes, or `nil` on overflow.
    @inlinable
    public static func encodedCount(forByteCount n: Int, padding: Padding = .required) -> Int? {
        guard n >= 0 else { return nil }
        let full = n / 3
        let rem = n - full * 3
        let (q, o1) = full.multipliedReportingOverflow(by: 4)
        if o1 { return nil }
        let tail: Int
        if rem == 0 {
            tail = 0
        } else if padding == .omitted {
            tail = rem + 1
        } else {
            tail = 4
        }
        let (total, o2) = q.addingReportingOverflow(tail)
        return o2 ? nil : total
    }

    /// Upper bound on decoded byte count for `charCount` Base64 characters.
    @inlinable
    public static func maxDecodedCount(forCharCount n: Int) -> Int {
        n <= 0 ? 0 : (n / 4) * 3 + (n % 4 == 0 ? 0 : 2)
    }

    // MARK: - Tables

    @usableFromInline
    static let standardChars: StaticString = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    @usableFromInline
    static let urlChars: StaticString = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

    @usableFromInline
    static func chars(_ a: Alphabet) -> UnsafePointer<UInt8> {
        a == .standard ? standardChars.utf8Start : urlChars.utf8Start
    }

    @inline(__always)
    @usableFromInline
    static func sextet(_ c: UInt8, _ a: Alphabet) -> UInt32 {
        let upper = c &- 65
        if upper < 26 { return UInt32(upper) }
        let lower = c &- 97
        if lower < 26 { return UInt32(lower) + 26 }
        let digit = c &- 48
        if digit < 10 { return UInt32(digit) + 52 }
        switch (a, c) {
        case (.standard, 43), (.urlSafe, 45): return 62
        case (.standard, 47), (.urlSafe, 95): return 63
        default: return 0x100
        }
    }

    // MARK: - Encode

    /// Encodes `source` into the front of `destination`, returning bytes written.
    /// Precondition: `destination.count >= encodedCount(forByteCount: source.count, padding: padding)`.
    public static func encode(
        _ source: ByteSpan,
        into destination: inout MutableByteSpan,
        alphabet: Alphabet = .standard,
        padding: Padding = .required
    ) -> Int {
        guard let need = encodedCount(forByteCount: source.count, padding: padding) else {
            preconditionFailure("Base64 encoded length overflows Int")
        }
        precondition(destination.count >= need, "Base64 destination too small")
        let a = chars(alphabet)
        return source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return 0 }
                let n = src.count
                let i = Int(core_bytes_b64_encode_blocks(s, usize(n), d, a))
                var o = (i / 3) * 4
                let rem = n - i
                if rem > 0 {
                    let b0 = UInt32(s[i])
                    let b1: UInt32 = rem == 2 ? UInt32(s[i + 1]) : 0
                    let v = (b0 << 16) | (b1 << 8)
                    d[o] = a[Int((v >> 18) & 63)]
                    d[o + 1] = a[Int((v >> 12) & 63)]
                    o += 2
                    if rem == 2 {
                        d[o] = a[Int((v >> 6) & 63)]
                        o += 1
                    } else if padding != .omitted {
                        d[o] = 61
                        o += 1
                    }
                    if padding != .omitted {
                        d[o] = 61
                        o += 1
                    }
                }
                return o
            }
        }
    }

    // MARK: - Decode

    /// Decodes `source` into the front of `destination`, returning bytes written.
    /// Fails closed on any malformed input or non-canonical trailing bits.
    public static func decode(
        _ source: ByteSpan,
        into destination: inout MutableByteSpan,
        alphabet: Alphabet = .standard,
        padding: Padding = .required
    ) throws(DecodeError) -> Int {
        return try source.withUnsafeBufferPointer { (src) throws(DecodeError) -> Int in
            try destination.withUnsafeMutableBufferPointer { (dst) throws(DecodeError) -> Int in
                var n = src.count
                if n == 0 { return 0 }
                guard let s = src.baseAddress, let d = dst.baseAddress else { throw .outputTooSmall }
                var pads = 0
                if s[n - 1] == 61 {
                    pads = 1
                    if n >= 2 && s[n - 2] == 61 { pads = 2 }
                }
                switch padding {
                case .required:
                    guard n % 4 == 0 else { throw .invalidLength }
                case .omitted:
                    guard pads == 0 else { throw .invalidPadding }
                case .optional:
                    if pads > 0 { guard n % 4 == 0 else { throw .invalidPadding } }
                }
                n -= pads
                let rem = n % 4
                guard rem != 1 else { throw .invalidLength }
                let full = n - rem
                let out = (full / 4) * 3 + (rem == 0 ? 0 : rem - 1)
                guard dst.count >= out else { throw .outputTooSmall }

                let consumed = core_bytes_b64_decode_blocks(s, usize(full), d, alphabet == .urlSafe)
                if consumed != usize(full) {
                    var j = 0
                    while j < full {
                        if sextet(s[j], alphabet) > 63 { throw .invalidByte(offset: j) }
                        j += 1
                    }
                    throw .invalidByte(offset: 0)
                }
                if rem > 0 {
                    let c0 = sextet(s[full], alphabet)
                    let c1 = sextet(s[full + 1], alphabet)
                    let c2: UInt32 = rem == 3 ? sextet(s[full + 2], alphabet) : 0
                    if (c0 | c1 | c2) > 63 {
                        if c0 > 63 { throw .invalidByte(offset: full) }
                        if c1 > 63 { throw .invalidByte(offset: full + 1) }
                        throw .invalidByte(offset: full + 2)
                    }
                    let v = (c0 << 18) | (c1 << 12) | (c2 << 6)
                    var o = (full / 4) * 3
                    d[o] = UInt8(truncatingIfNeeded: v >> 16)
                    o += 1
                    if rem == 3 {
                        d[o] = UInt8(truncatingIfNeeded: v >> 8)
                        guard v & 0xFF == 0 else { throw .nonCanonicalTrailingBits }
                    } else {
                        guard v & 0xFFFF == 0 else { throw .nonCanonicalTrailingBits }
                    }
                }
                return out
            }
        }
    }

    // MARK: - Arena-Backed Variants (Zero Global Heap, Embedded-Safe)

    /// Encodes `source` into bump-allocated storage from `arena`.
    /// Returns `nil` if the encoded length overflows `Int` or `arena` has insufficient capacity.
    public static func encode(
        _ source: ByteSpan,
        into arena: inout Arena,
        alphabet: Alphabet = .standard,
        padding: Padding = .required
    ) -> UnsafeBufferPointer<UInt8>? {
        guard let n = encodedCount(forByteCount: source.count, padding: padding) else {
            return nil
        }
        guard n > 0 else { return UnsafeBufferPointer(start: nil, count: 0) }
        guard let raw = arena.allocateRaw(bytes: n, alignment: 1) else {
            return nil
        }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let buf = UnsafeMutableBufferPointer(start: ptr, count: n)
        var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
        let written = encode(source, into: &span, alphabet: alphabet, padding: padding)
        return UnsafeBufferPointer(start: ptr, count: written)
    }

    /// Decodes `source` into bump-allocated storage from `arena`.
    /// Throws `.outputTooSmall` if `arena` has insufficient capacity.
    public static func decode(
        _ source: ByteSpan,
        into arena: inout Arena,
        alphabet: Alphabet = .standard,
        padding: Padding = .required
    ) throws(DecodeError) -> UnsafeBufferPointer<UInt8> {
        let maxOut = maxDecodedCount(forCharCount: source.count)
        guard maxOut > 0 else {
            var empty = MutableByteSpan(
                MutableSpan(_unsafeElements: UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0))
            )
            _ = try decode(source, into: &empty, alphabet: alphabet, padding: padding)
            return UnsafeBufferPointer(start: nil, count: 0)
        }
        guard let raw = arena.allocateRaw(bytes: maxOut, alignment: 1) else {
            throw .outputTooSmall
        }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let buf = UnsafeMutableBufferPointer(start: ptr, count: maxOut)
        var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
        let written = try decode(source, into: &span, alphabet: alphabet, padding: padding)
        return UnsafeBufferPointer(start: ptr, count: written)
    }
}

#if !Embedded
    extension Base64 {
        /// Encodes `source` into an owned `String` (single exact-size allocation).
        public static func encode(
            _ source: ByteSpan,
            alphabet: Alphabet = .standard,
            padding: Padding = .required
        ) -> String {
            guard let n = encodedCount(forByteCount: source.count, padding: padding) else {
                preconditionFailure("Base64 encoded length overflows Int")
            }
            guard n > 0 else { return "" }
            return String(unsafeUninitializedCapacity: n) { buf in
                var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
                return encode(source, into: &span, alphabet: alphabet, padding: padding)
            }
        }

        /// Encodes `bytes` into an owned `String`.
        public static func encode(
            _ bytes: [UInt8],
            alphabet: Alphabet = .standard,
            padding: Padding = .required
        ) -> String {
            bytes.withByteSpan { encode($0, alphabet: alphabet, padding: padding) }
        }

        /// Decodes `text` into an owned byte array.
        @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Hosted convenience; owned decoded bytes are the point")
        public static func decode(
            _ text: String,
            alphabet: Alphabet = .standard,
            padding: Padding = .required
        ) throws(DecodeError) -> [UInt8] {
            var copy = text
            let result: Result<[UInt8], DecodeError> = copy.withUTF8 { utf8 in
                Result { () throws(DecodeError) -> [UInt8] in
                    let maxOut = maxDecodedCount(forCharCount: utf8.count)
                    guard maxOut > 0 else { return [] }
                    var out = [UInt8](repeating: 0, count: maxOut)
                    let src = ByteSpan(Span(_unsafeElements: utf8))
                    let written = try out.withMutableByteSpan { (dst) throws(DecodeError) -> Int in
                        try decode(src, into: &dst, alphabet: alphabet, padding: padding)
                    }
                    if written < out.count {
                        out.removeLast(out.count - written)
                    }
                    return out
                }
            }
            return try result.get()
        }
    }
#endif
