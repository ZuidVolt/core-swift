// Sources/Core/DataStructures/Hex.swift
//
// Span-based hexadecimal encoding, decoding, fixed-width formatting, and
// generic unsigned integer parsing. Zero heap allocation, Embedded-safe.

import CoreCxx

public enum Hex {
    public enum DecodeError: Error, Sendable, Equatable {
        case oddLength
        case invalidDigit(offset: Int)
        case outputTooSmall
    }

    @usableFromInline
    static let lower: StaticString = "0123456789abcdef"
    @usableFromInline
    static let upper: StaticString = "0123456789ABCDEF"

    @inline(__always)
    @usableFromInline
    static func value(_ c: UInt8) -> UInt8 {
        let d = c &- 48
        if d < 10 { return d }
        let l = (c | 0x20) &- 97
        if l < 6 { return l &+ 10 }
        return 0xFF
    }

    /// Writes `2 * source.count` hex ASCII bytes into `destination`, returning bytes written.
    public static func encode(
        _ source: ByteSpan,
        into destination: inout MutableByteSpan,
        uppercase: Bool = false
    ) -> Int {
        let need = source.count * 2
        precondition(destination.count >= need, "Hex destination too small")
        guard !source.isEmpty else { return 0 }
        let digits = uppercase ? upper.utf8Start : lower.utf8Start
        source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                if !uppercase {
                    core_bytes_to_hex(
                        s, usize(src.count), UnsafeMutableRawPointer(d).assumingMemoryBound(to: CChar.self))
                    return
                }
                var i = 0
                while i < src.count {
                    let b = s[i]
                    d[2 * i] = digits[Int(b >> 4)]
                    d[2 * i + 1] = digits[Int(b & 15)]
                    i += 1
                }
            }
        }
        return need
    }

    /// Strict hex decode: even length, either case, no `0x` prefix, no whitespace.
    public static func decode(
        _ source: ByteSpan,
        into destination: inout MutableByteSpan
    ) throws(DecodeError) -> Int {
        guard source.count % 2 == 0 else { throw .oddLength }
        let out = source.count / 2
        guard destination.count >= out else { throw .outputTooSmall }
        guard out > 0 else { return 0 }
        let ok: Bool = source.withUnsafeBufferPointer { src in
            destination.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return true }
                var bad: UInt8 = 0
                var i = 0
                while i < out {
                    let h = value(s[2 * i])
                    let l = value(s[2 * i + 1])
                    bad |= h | l
                    d[i] = (h << 4) | (l & 15)
                    i += 1
                }
                return bad & 0xF0 == 0
            }
        }
        if !ok {
            var j = 0
            while j < source.count {
                if value(source[j]) == 0xFF { throw .invalidDigit(offset: j) }
                j += 1
            }
        }
        return out
    }

    // MARK: - Arena-Backed Variants (Zero Global Heap, Embedded-Safe)

    /// Encodes `source` as hex ASCII bytes into bump-allocated storage from `arena`.
    /// Returns `nil` if `2 * source.count` overflows `Int` or `arena` has insufficient capacity.
    public static func encode(
        _ source: ByteSpan,
        into arena: inout Arena,
        uppercase: Bool = false
    ) -> UnsafeBufferPointer<UInt8>? {
        let (need, overflow) = source.count.multipliedReportingOverflow(by: 2)
        guard !overflow else { return nil }
        guard need > 0 else { return UnsafeBufferPointer(start: nil, count: 0) }
        guard let raw = arena.allocateRaw(bytes: need, alignment: 1) else {
            return nil
        }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let buf = UnsafeMutableBufferPointer(start: ptr, count: need)
        var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
        let written = encode(source, into: &span, uppercase: uppercase)
        return UnsafeBufferPointer(start: ptr, count: written)
    }

    /// Decodes `source` hex ASCII bytes into bump-allocated storage from `arena`.
    /// Throws `.outputTooSmall` if `arena` has insufficient capacity.
    public static func decode(
        _ source: ByteSpan,
        into arena: inout Arena
    ) throws(DecodeError) -> UnsafeBufferPointer<UInt8> {
        guard source.count % 2 == 0 else { throw .oddLength }
        let out = source.count / 2
        guard out > 0 else { return UnsafeBufferPointer(start: nil, count: 0) }
        guard let raw = arena.allocateRaw(bytes: out, alignment: 1) else {
            throw .outputTooSmall
        }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)
        let buf = UnsafeMutableBufferPointer(start: ptr, count: out)
        var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
        let written = try decode(source, into: &span)
        return UnsafeBufferPointer(start: ptr, count: written)
    }

    /// Parses all hex digits in `source` as `T`. Returns `nil` on empty input,
    /// non-hex bytes, or overflow. No sign, no `0x` prefix.
    @inlinable
    public static func parse<T: FixedWidthInteger & UnsignedInteger>(
        _ source: ByteSpan,
        as _: T.Type = T.self
    ) -> T? {
        guard !source.isEmpty else { return nil }
        let maxDigits = T.bitWidth / 4
        if source.count > maxDigits {
            let excess = source.count - maxDigits
            var i = 0
            while i < excess {
                if source[i] != 48 { return nil }
                i += 1
            }
        }
        var v: T = 0
        var i = 0
        while i < source.count {
            let n = value(source[i])
            if n == 0xFF { return nil }
            let (shifted, overflow) = v.multipliedReportingOverflow(by: 16)
            if overflow { return nil }
            v = shifted | T(n)
            i += 1
        }
        return v
    }

    /// Fixed-width zero-padded hex formatter: emits exactly `T.bitWidth / 4` ASCII bytes.
    @inlinable
    public static func formatFixed<T: FixedWidthInteger & UnsignedInteger>(
        _ value: T,
        uppercase: Bool = false,
        _ emit: (UInt8) -> Void
    ) {
        let digits = uppercase ? upper.utf8Start : lower.utf8Start
        var shift = T.bitWidth - 4
        while shift >= 0 {
            emit(digits[Int(truncatingIfNeeded: (value >> shift) & 15)])
            shift -= 4
        }
    }
}

#if !Embedded
    extension Hex {
        /// Decodes a hex `String` into an owned byte array.
        /// Encodes `source` into an owned hex `String` (single exact-size allocation).
        public static func encode(_ source: ByteSpan, uppercase: Bool = false) -> String {
            let (need, overflow) = source.count.multipliedReportingOverflow(by: 2)
            precondition(!overflow, "Hex encoded length overflows Int")
            guard need > 0 else { return "" }
            return String(unsafeUninitializedCapacity: need) { buf in
                var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
                return encode(source, into: &span, uppercase: uppercase)
            }
        }

        /// Encodes `bytes` into an owned hex `String`.
        public static func encode(_ bytes: [UInt8], uppercase: Bool = false) -> String {
            bytes.withByteSpan { encode($0, uppercase: uppercase) }
        }

        @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Hosted convenience; owned decoded bytes are the point")
        public static func decode(_ text: String) throws(DecodeError) -> [UInt8] {
            var copy = text
            let result: Result<[UInt8], DecodeError> = copy.withUTF8 { utf8 in
                Result { () throws(DecodeError) -> [UInt8] in
                    guard utf8.count % 2 == 0 else { throw .oddLength }
                    let outLen = utf8.count / 2
                    guard outLen > 0 else { return [] }
                    var out = [UInt8](repeating: 0, count: outLen)
                    let src = ByteSpan(Span(_unsafeElements: utf8))
                    _ = try out.withMutableByteSpan { (dst) throws(DecodeError) -> Int in
                        try decode(src, into: &dst)
                    }
                    return out
                }
            }
            return try result.get()
        }
    }
#endif
