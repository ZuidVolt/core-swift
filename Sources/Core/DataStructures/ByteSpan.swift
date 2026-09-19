// Sources/Core/DataStructures/ByteSpan.swift
public import CoreCxx

#if !Embedded
    public import Foundation
#endif

/// Endianness specification for multi-byte binary integers.
public enum Endianness: Sendable {
    case little
    case big
}

/// A non-escapable, zero-copy borrowed view over contiguous raw bytes (octets).
/// Layout: Exactly 16 bytes (pointer + length). Safe for Embedded Swift and bare-metal targets.
public struct ByteSpan: ~Escapable, Copyable, BitwiseCopyable, Sendable {
    @usableFromInline
    internal var bytes: Span<UInt8>

    /// Creates an empty ByteSpan with immortal lifetime.
    @inlinable
    @_lifetime(immortal)
    public init() {
        self.bytes = Span()
    }

    /// Creates a ByteSpan wrapping a borrowed `Span<UInt8>`.
    @inlinable
    @_lifetime(copy bytes)
    public init(_ bytes: Span<UInt8>) {
        self.bytes = bytes
    }

    /// Number of bytes in the view.
    @inlinable
    public var count: Int {
        bytes.count
    }

    /// Whether the view contains zero bytes.
    @inlinable
    public var isEmpty: Bool {
        bytes.isEmpty
    }

    /// Returns the underlying raw `Span<UInt8>`.
    @inlinable
    @_lifetime(copy self)
    public func asSpan() -> Span<UInt8> {
        bytes
    }

    /// Accesses the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        precondition(index >= 0 && index < count, "ByteSpan index out of bounds")
        return bytes[index]
    }

    /// Returns a zero-copy sub-view over the specified byte range.
    @inlinable
    @_lifetime(borrow self)
    public subscript(range: Range<Int>) -> Self {
        precondition(
            range.lowerBound >= 0 && range.upperBound <= count,
            "ByteSpan range out of bounds"
        )
        return Self(bytes.extracting(range))
    }

    /// Borrows the underlying buffer pointer within a scoped closure.
    @inlinable
    public func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try bytes.withUnsafeBufferPointer(body)
    }

    /// Borrows the underlying bytes as an UnsafeRawBufferPointer within a scoped closure.
    @inlinable
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try bytes.withUnsafeBufferPointer { buf in
            try body(UnsafeRawBufferPointer(buf))
        }
    }

    /// Returns a sub-view containing up to `maxLength` initial bytes.
    @inlinable
    @_lifetime(borrow self)
    public func prefix(_ maxLength: Int) -> Self {
        let n = min(max(maxLength, 0), count)
        return self[0..<n]
    }

    /// Returns a sub-view containing up to `maxLength` final bytes.
    @inlinable
    @_lifetime(borrow self)
    public func suffix(_ maxLength: Int) -> Self {
        let n = min(max(maxLength, 0), count)
        return self[(count - n)..<count]
    }

    /// Returns a sub-view with the first `k` bytes dropped.
    @inlinable
    @_lifetime(borrow self)
    public func dropFirst(_ k: Int = 1) -> Self {
        let n = min(max(k, 0), count)
        return self[n..<count]
    }

    /// Returns a sub-view with the last `k` bytes dropped.
    @inlinable
    @_lifetime(borrow self)
    public func dropLast(_ k: Int = 1) -> Self {
        let n = min(max(k, 0), count)
        return self[0..<(count - n)]
    }

    /// Python-style slice supporting negative indexing (e.g. `slice(end: -4)` drops the last 4 bytes).
    @inlinable
    @_lifetime(borrow self)
    public func slice(start: Int? = nil, end: Int? = nil) -> Self {
        var s = start ?? 0
        if s < 0 {
            s = max(0, count + s)
        } else {
            s = min(s, count)
        }

        var e = end ?? count
        if e < 0 {
            e = max(0, count + e)
        } else {
            e = min(e, count)
        }

        if s >= e {
            return Self()
        }
        return self[s..<e]
    }

    // MARK: - Fast Trapping Unaligned Readers

    @inlinable
    public func readUInt8(at offset: Int = 0) -> UInt8 {
        precondition(offset >= 0 && offset < count, "ByteSpan readUInt8 out of bounds")
        return bytes[offset]
    }

    @inlinable
    public func readInt8(at offset: Int = 0) -> Int8 {
        Int8(bitPattern: readUInt8(at: offset))
    }

    @inlinable
    public func readUInt16LE(at offset: Int = 0) -> UInt16 {
        precondition(offset >= 0 && offset + 2 <= count, "ByteSpan readUInt16LE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt16(littleEndian: raw.loadUnaligned(as: UInt16.self))
        }
    }

    @inlinable
    public func readUInt16BE(at offset: Int = 0) -> UInt16 {
        precondition(offset >= 0 && offset + 2 <= count, "ByteSpan readUInt16BE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt16(bigEndian: raw.loadUnaligned(as: UInt16.self))
        }
    }

    @inlinable
    public func readInt16LE(at offset: Int = 0) -> Int16 {
        Int16(bitPattern: readUInt16LE(at: offset))
    }

    @inlinable
    public func readInt16BE(at offset: Int = 0) -> Int16 {
        Int16(bitPattern: readUInt16BE(at: offset))
    }

    @inlinable
    public func readUInt32LE(at offset: Int = 0) -> UInt32 {
        precondition(offset >= 0 && offset + 4 <= count, "ByteSpan readUInt32LE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self))
        }
    }

    @inlinable
    public func readUInt32BE(at offset: Int = 0) -> UInt32 {
        precondition(offset >= 0 && offset + 4 <= count, "ByteSpan readUInt32BE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt32(bigEndian: raw.loadUnaligned(as: UInt32.self))
        }
    }

    @inlinable
    public func readInt32LE(at offset: Int = 0) -> Int32 {
        Int32(bitPattern: readUInt32LE(at: offset))
    }

    @inlinable
    public func readInt32BE(at offset: Int = 0) -> Int32 {
        Int32(bitPattern: readUInt32BE(at: offset))
    }

    @inlinable
    public func readUInt64LE(at offset: Int = 0) -> UInt64 {
        precondition(offset >= 0 && offset + 8 <= count, "ByteSpan readUInt64LE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt64(littleEndian: raw.loadUnaligned(as: UInt64.self))
        }
    }

    @inlinable
    public func readUInt64BE(at offset: Int = 0) -> UInt64 {
        precondition(offset >= 0 && offset + 8 <= count, "ByteSpan readUInt64BE out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            return UInt64(bigEndian: raw.loadUnaligned(as: UInt64.self))
        }
    }

    @inlinable
    public func readInt64LE(at offset: Int = 0) -> Int64 {
        Int64(bitPattern: readUInt64LE(at: offset))
    }

    @inlinable
    public func readInt64BE(at offset: Int = 0) -> Int64 {
        Int64(bitPattern: readUInt64BE(at: offset))
    }

    @inlinable
    public func readFloatLE(at offset: Int = 0) -> Float {
        Float(bitPattern: readUInt32LE(at: offset))
    }

    @inlinable
    public func readFloat32LE(at offset: Int = 0) -> Float32 {
        readFloatLE(at: offset)
    }

    @inlinable
    public func readFloatBE(at offset: Int = 0) -> Float {
        Float(bitPattern: readUInt32BE(at: offset))
    }

    @inlinable
    public func readFloat32BE(at offset: Int = 0) -> Float32 {
        readFloatBE(at: offset)
    }

    @inlinable
    public func readDoubleLE(at offset: Int = 0) -> Double {
        Double(bitPattern: readUInt64LE(at: offset))
    }

    @inlinable
    public func readFloat64LE(at offset: Int = 0) -> Float64 {
        readDoubleLE(at: offset)
    }

    @inlinable
    public func readDoubleBE(at offset: Int = 0) -> Double {
        Double(bitPattern: readUInt64BE(at: offset))
    }

    @inlinable
    public func readFloat64BE(at offset: Int = 0) -> Float64 {
        readDoubleBE(at: offset)
    }

    // MARK: - Fallible Non-Trapping Readers

    @inlinable
    public func tryReadUInt8(at offset: Int = 0) -> UInt8? {
        guard offset >= 0, offset < count else { return nil }
        return bytes[offset]
    }

    @inlinable
    public func tryReadInt8(at offset: Int = 0) -> Int8? {
        tryReadUInt8(at: offset).map { Int8(bitPattern: $0) }
    }

    @inlinable
    public func tryReadUInt16LE(at offset: Int = 0) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return readUInt16LE(at: offset)
    }

    @inlinable
    public func tryReadUInt16BE(at offset: Int = 0) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return readUInt16BE(at: offset)
    }

    @inlinable
    public func tryReadInt16LE(at offset: Int = 0) -> Int16? {
        tryReadUInt16LE(at: offset).map { Int16(bitPattern: $0) }
    }

    @inlinable
    public func tryReadInt16BE(at offset: Int = 0) -> Int16? {
        tryReadUInt16BE(at: offset).map { Int16(bitPattern: $0) }
    }

    @inlinable
    public func tryReadUInt32LE(at offset: Int = 0) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return readUInt32LE(at: offset)
    }

    @inlinable
    public func tryReadUInt32BE(at offset: Int = 0) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return readUInt32BE(at: offset)
    }

    @inlinable
    public func tryReadInt32LE(at offset: Int = 0) -> Int32? {
        tryReadUInt32LE(at: offset).map { Int32(bitPattern: $0) }
    }

    @inlinable
    public func tryReadInt32BE(at offset: Int = 0) -> Int32? {
        tryReadUInt32BE(at: offset).map { Int32(bitPattern: $0) }
    }

    @inlinable
    public func tryReadUInt64LE(at offset: Int = 0) -> UInt64? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        return readUInt64LE(at: offset)
    }

    @inlinable
    public func tryReadUInt64BE(at offset: Int = 0) -> UInt64? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        return readUInt64BE(at: offset)
    }

    @inlinable
    public func tryReadInt64LE(at offset: Int = 0) -> Int64? {
        tryReadUInt64LE(at: offset).map { Int64(bitPattern: $0) }
    }

    @inlinable
    public func tryReadInt64BE(at offset: Int = 0) -> Int64? {
        tryReadUInt64BE(at: offset).map { Int64(bitPattern: $0) }
    }

    @inlinable
    public func tryReadFloatLE(at offset: Int = 0) -> Float? {
        tryReadUInt32LE(at: offset).map { Float(bitPattern: $0) }
    }

    @inlinable
    public func tryReadFloatBE(at offset: Int = 0) -> Float? {
        tryReadUInt32BE(at: offset).map { Float(bitPattern: $0) }
    }

    @inlinable
    public func tryReadDoubleLE(at offset: Int = 0) -> Double? {
        tryReadUInt64LE(at: offset).map { Double(bitPattern: $0) }
    }

    @inlinable
    public func tryReadDoubleBE(at offset: Int = 0) -> Double? {
        tryReadUInt64BE(at: offset).map { Double(bitPattern: $0) }
    }

    // MARK: - Generic Reader Helper

    @inlinable
    public func read<T: FixedWidthInteger>(_ type: T.Type, at offset: Int = 0, endianness: Endianness = .little) -> T {
        let size = MemoryLayout<T>.size
        precondition(offset >= 0 && offset + size <= count, "ByteSpan read<T> out of bounds")
        return withUnsafeBufferPointer { buf in
            let raw = UnsafeRawPointer(buf.baseAddress! + offset)
            let val = raw.loadUnaligned(as: T.self)
            return endianness == .little ? T(littleEndian: val) : T(bigEndian: val)
        }
    }

    @inlinable
    public func tryRead<T: FixedWidthInteger>(_ type: T.Type, at offset: Int = 0, endianness: Endianness = .little)
        -> T?
    {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= count else { return nil }
        return read(type, at: offset, endianness: endianness)
    }

    // MARK: - Searches & Checksums

    /// Finds the first index of `target` byte in the span using SIMD acceleration.
    @inlinable
    public func firstIndex(of target: UInt8) -> Int? {
        withUnsafeBufferPointer { buf in
            let idx = core_bytes_find_byte(buf.baseAddress, usize(buf.count), target)
            return idx >= 0 ? Int(idx) : nil
        }
    }

    /// Whether the span contains the specified byte.
    @inlinable
    public func contains(_ byte: UInt8) -> Bool {
        firstIndex(of: byte) != nil
    }

    /// Whether this span starts with the specified prefix.
    @inlinable
    public func starts(with prefixSpan: Self) -> Bool {
        guard count >= prefixSpan.count else { return false }
        return prefix(prefixSpan.count) == prefixSpan
    }

    /// Whether this span ends with the specified suffix.
    @inlinable
    public func ends(with suffixSpan: Self) -> Bool {
        guard count >= suffixSpan.count else { return false }
        return suffix(suffixSpan.count) == suffixSpan
    }

    /// Computes the IEEE 802.3 CRC32 checksum over this byte span.
    @inlinable
    public func crc32(seed: UInt32 = 0) -> UInt32 {
        withUnsafeBufferPointer { buf in
            core_bytes_crc32(seed, buf.baseAddress, usize(buf.count))
        }
    }

    // MARK: - String & Hex Interoperability

    /// Validates the byte sequence and returns a zero-copy StringSpan if valid UTF-8/ASCII.
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan? {
        let isValidAscii = withUnsafeBufferPointer { buf in
            core_simd_is_ascii(buf.baseAddress, usize(buf.count)) != 0
        }
        if isValidAscii {
            return StringSpan(self.bytes)
        }
        // General UTF-8 validation fallback
        var isValidUtf8 = true
        withUnsafeBufferPointer { buf in
            var i = 0
            while i < buf.count {
                let b0 = buf[i]
                if b0 < 0x80 {
                    i += 1
                } else if (b0 & 0xE0) == 0xC0 {
                    guard i + 1 < buf.count, (buf[i + 1] & 0xC0) == 0x80 else {
                        isValidUtf8 = false
                        break
                    }
                    i += 2
                } else if (b0 & 0xF0) == 0xE0 {
                    guard i + 2 < buf.count, (buf[i + 1] & 0xC0) == 0x80, (buf[i + 2] & 0xC0) == 0x80 else {
                        isValidUtf8 = false
                        break
                    }
                    i += 3
                } else if (b0 & 0xF8) == 0xF0 {
                    guard i + 3 < buf.count, (buf[i + 1] & 0xC0) == 0x80, (buf[i + 2] & 0xC0) == 0x80,
                        (buf[i + 3] & 0xC0) == 0x80
                    else {
                        isValidUtf8 = false
                        break
                    }
                    i += 4
                } else {
                    isValidUtf8 = false
                    break
                }
            }
        }
        return isValidUtf8 ? StringSpan(self.bytes) : nil
    }

    /// Formats the binary bytes as hexadecimal into the provided FixedString.
    @inlinable
    public func toHex<let N: Int>(into target: inout InlineString<N>) {
        withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress, !buf.isEmpty else { return }
            let needed = buf.count * 2
            precondition(target.count + needed <= N, "FixedString capacity exceeded during toHex")
            for i in 0..<buf.count {
                let b = base[i]
                target.append(hexChar((b >> 4) & 0x0F))
                target.append(hexChar(b & 0x0F))
            }
        }
    }
}

// MARK: - Equatable & Hashable

extension ByteSpan: Equatable {
    @inlinable
    public static func == (lhs: ByteSpan, rhs: ByteSpan) -> Bool {
        guard lhs.count == rhs.count else { return false }
        if lhs.isEmpty { return true }
        return lhs.withUnsafeBufferPointer { lbuf in
            rhs.withUnsafeBufferPointer { rbuf in
                core_bytes_equal(lbuf.baseAddress, rbuf.baseAddress, usize(lbuf.count))
            }
        }
    }
}

extension ByteSpan: Comparable {
    @inlinable
    public static func < (lhs: ByteSpan, rhs: ByteSpan) -> Bool {
        let minLen = min(lhs.count, rhs.count)
        for i in 0..<minLen {
            let lb = lhs[i]
            let rb = rhs[i]
            if lb != rb {
                return lb < rb
            }
        }
        return lhs.count < rhs.count
    }
}

extension ByteSpan: Hashable {
    @inlinable
    public func hash(into hasher: inout Hasher) {
        withUnsafeBufferPointer { buf in
            hasher.combine(bytes: UnsafeRawBufferPointer(buf))
        }
    }
}

// MARK: - Internal Hex Helper

@usableFromInline
internal func hexChar(_ nibble: UInt8) -> UInt8 {
    if nibble < 10 {
        return 0x30 + nibble  // '0'...'9'
    }
    return 0x61 + (nibble - 10)
}

// MARK: - Hosted Foundation Interoperability

#if !Embedded
    extension ByteSpan {
        public var debugDescription: String {
            "ByteSpan(count: \(count), hex: \"\(toHex())\")"
        }

        /// Formats the byte span as a lowercase hexadecimal String.
        public func toHex() -> String {
            var s = ""
            s.reserveCapacity(count * 2)
            withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for i in 0..<buf.count {
                    let b = base[i]
                    s.append(Character(UnicodeScalar(hexChar((b >> 4) & 0x0F))))
                    s.append(Character(UnicodeScalar(hexChar(b & 0x0F))))
                }
            }
            return s
        }

        /// Zero-copy bridging to Foundation Data.
        public var asData: Foundation.Data {
            withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress, !buf.isEmpty else {
                    return Foundation.Data()
                }
                return Foundation.Data(
                    bytesNoCopy: UnsafeMutableRawPointer(mutating: base),
                    count: buf.count,
                    deallocator: .none
                )
            }
        }
    }

    extension Foundation.Data {
        /// Borrows the contiguous bytes of this Data as a zero-copy ByteSpan within a scoped closure.
        @inlinable
        public func withByteSpan<R>(_ body: (ByteSpan) throws -> R) rethrows -> R {
            try withUnsafeBytes { raw in
                let buf = raw.bindMemory(to: UInt8.self)
                return try body(ByteSpan(Span(_unsafeElements: buf)))
            }
        }
    }
#endif
