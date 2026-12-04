// Sources/Core/DataStructures/ByteReader.swift

/// A zero-overhead sequential parsing cursor over a non-escapable `ByteSpan`.
/// Provides Python `struct.unpack`-style ergonomics with compile-time bounds checking and zero heap allocations.
public struct ByteReader: ~Escapable {
    @usableFromInline
    internal var span: ByteSpan

    @usableFromInline
    internal var offset: Int

    /// Initializes a ByteReader pointing to the start of the given ByteSpan.
    @inlinable
    @_lifetime(copy span)
    public init(_ span: ByteSpan) {
        self.span = span
        self.offset = 0
    }

    /// Number of bytes remaining to be read.
    @inlinable
    public var remaining: Int {
        span.count - offset
    }

    /// Whether all bytes in the span have been read.
    @inlinable
    public var isAtEnd: Bool {
        offset >= span.count
    }

    /// Total number of bytes read so far.
    @inlinable
    public var bytesRead: Int {
        offset
    }

    // MARK: - Trapping Readers

    @inlinable
    public mutating func readUInt8() -> UInt8 {
        precondition(offset < span.count, "ByteReader: Unexpected end of buffer")
        let b = span[offset]
        offset += 1
        return b
    }

    @inlinable
    public mutating func readInt8() -> Int8 {
        Int8(bitPattern: readUInt8())
    }

    @inlinable
    public mutating func readUInt16LE() -> UInt16 {
        let val = span.readUInt16LE(at: offset)
        offset += 2
        return val
    }

    @inlinable
    public mutating func readUInt16BE() -> UInt16 {
        let val = span.readUInt16BE(at: offset)
        offset += 2
        return val
    }

    @inlinable
    public mutating func readInt16LE() -> Int16 {
        Int16(bitPattern: readUInt16LE())
    }

    @inlinable
    public mutating func readInt16BE() -> Int16 {
        Int16(bitPattern: readUInt16BE())
    }

    @inlinable
    public mutating func readUInt32LE() -> UInt32 {
        let val = span.readUInt32LE(at: offset)
        offset += 4
        return val
    }

    @inlinable
    public mutating func readUInt32BE() -> UInt32 {
        let val = span.readUInt32BE(at: offset)
        offset += 4
        return val
    }

    @inlinable
    public mutating func readInt32LE() -> Int32 {
        Int32(bitPattern: readUInt32LE())
    }

    @inlinable
    public mutating func readInt32BE() -> Int32 {
        Int32(bitPattern: readUInt32BE())
    }

    @inlinable
    public mutating func readUInt64LE() -> UInt64 {
        let val = span.readUInt64LE(at: offset)
        offset += 8
        return val
    }

    @inlinable
    public mutating func readUInt64BE() -> UInt64 {
        let val = span.readUInt64BE(at: offset)
        offset += 8
        return val
    }

    @inlinable
    public mutating func readInt64LE() -> Int64 {
        Int64(bitPattern: readUInt64LE())
    }

    @inlinable
    public mutating func readInt64BE() -> Int64 {
        Int64(bitPattern: readUInt64BE())
    }

    @inlinable
    public mutating func readFloatLE() -> Float {
        Float(bitPattern: readUInt32LE())
    }

    @inlinable
    public mutating func readFloatBE() -> Float {
        Float(bitPattern: readUInt32BE())
    }

    @inlinable
    public mutating func readDoubleLE() -> Double {
        Double(bitPattern: readUInt64LE())
    }

    @inlinable
    public mutating func readDoubleBE() -> Double {
        Double(bitPattern: readUInt64BE())
    }

    /// Reads `count` bytes as a sub-span, advancing the cursor.
    /// Negative counts trap (fail closed; the range would otherwise trap
    /// with a generic bounds message or, via `tryReadBytes`, trap at all).
    @inlinable
    @_lifetime(copy self)
    public mutating func readBytes(_ count: Int) -> ByteSpan {
        precondition(count >= 0 && offset + count <= span.count, "ByteReader readBytes out of bounds")
        let sub = span[offset..<(offset + count)]
        offset += count
        return sub
    }

    // MARK: - Fallible Non-Trapping Readers

    @inlinable
    public mutating func tryReadUInt8() -> UInt8? {
        guard offset < span.count else { return nil }
        let b = span[offset]
        offset += 1
        return b
    }

    @inlinable
    public mutating func tryReadInt8() -> Int8? {
        tryReadUInt8().map { Int8(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadUInt16LE() -> UInt16? {
        guard let val = span.tryReadUInt16LE(at: offset) else { return nil }
        offset += 2
        return val
    }

    @inlinable
    public mutating func tryReadUInt16BE() -> UInt16? {
        guard let val = span.tryReadUInt16BE(at: offset) else { return nil }
        offset += 2
        return val
    }

    @inlinable
    public mutating func tryReadInt16LE() -> Int16? {
        tryReadUInt16LE().map { Int16(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadInt16BE() -> Int16? {
        tryReadUInt16BE().map { Int16(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadUInt32LE() -> UInt32? {
        guard let val = span.tryReadUInt32LE(at: offset) else { return nil }
        offset += 4
        return val
    }

    @inlinable
    public mutating func tryReadUInt32BE() -> UInt32? {
        guard let val = span.tryReadUInt32BE(at: offset) else { return nil }
        offset += 4
        return val
    }

    @inlinable
    public mutating func tryReadInt32LE() -> Int32? {
        tryReadUInt32LE().map { Int32(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadInt32BE() -> Int32? {
        tryReadUInt32BE().map { Int32(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadUInt64LE() -> UInt64? {
        guard let val = span.tryReadUInt64LE(at: offset) else { return nil }
        offset += 8
        return val
    }

    @inlinable
    public mutating func tryReadUInt64BE() -> UInt64? {
        guard let val = span.tryReadUInt64BE(at: offset) else { return nil }
        offset += 8
        return val
    }

    @inlinable
    public mutating func tryReadInt64LE() -> Int64? {
        tryReadUInt64LE().map { Int64(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadInt64BE() -> Int64? {
        tryReadUInt64BE().map { Int64(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadFloatLE() -> Float? {
        tryReadUInt32LE().map { Float(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadFloatBE() -> Float? {
        tryReadUInt32BE().map { Float(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadDoubleLE() -> Double? {
        tryReadUInt64LE().map { Double(bitPattern: $0) }
    }

    @inlinable
    public mutating func tryReadDoubleBE() -> Double? {
        tryReadUInt64BE().map { Double(bitPattern: $0) }
    }

    /// Reads up to `count` bytes as a sub-span, or returns nil if insufficient bytes remain.
    /// Negative counts return nil (fail closed, mirroring `trySkip`).
    @inlinable
    @_lifetime(copy self)
    public mutating func tryReadBytes(_ count: Int) -> ByteSpan? {
        guard count >= 0, offset + count <= span.count else { return nil }
        return readBytes(count)
    }

    // MARK: - Generic Reader Helper

    @inlinable
    public mutating func read<T: FixedWidthInteger>(_ type: T.Type, endianness: Endianness = .little) -> T {
        let size = MemoryLayout<T>.size
        let val = span.read(type, at: offset, endianness: endianness)
        offset += size
        return val
    }

    @inlinable
    public mutating func tryRead<T: FixedWidthInteger>(_ type: T.Type, endianness: Endianness = .little) -> T? {
        let size = MemoryLayout<T>.size
        guard offset + size <= span.count else { return nil }
        return read(type, endianness: endianness)
    }

    // MARK: - Navigation

    /// Peeks at the next byte without advancing the offset. Returns nil if at end of buffer.
    @inlinable
    public func peekUInt8() -> UInt8? {
        guard offset < span.count else { return nil }
        return span[offset]
    }

    /// Advances the cursor by `count` bytes. Traps if out of bounds.
    /// Negative counts trap: the cursor only moves forward; there is no
    /// rewind (a negative skip previously wrapped the cursor backward).
    @inlinable
    public mutating func skip(_ count: Int) {
        precondition(count >= 0 && offset + count <= span.count, "ByteReader skip out of bounds")
        offset += count
    }

    /// Attempts to advance the cursor by `count` bytes. Returns false if out
    /// of bounds (including negative counts, which never advance).
    @inlinable
    public mutating func trySkip(_ count: Int) -> Bool {
        guard count >= 0, offset + count <= span.count else { return false }
        offset += count
        return true
    }
}
