// Sources/Core/DataStructures/ByteWriter.swift

/// A sequential stream writer over an exclusive `MutableByteSpan`.
/// Provides zero-allocation serial binary encoding with strict bounds enforcement.
public struct ByteWriter: ~Escapable, ~Copyable {
    @usableFromInline
    internal var span: MutableByteSpan

    @usableFromInline
    internal var offset: Int

    /// Initializes a ByteWriter consuming a MutableByteSpan.
    @inlinable
    @_lifetime(copy span)
    public init(_ span: consuming MutableByteSpan) {
        self.span = span
        self.offset = 0
    }

    /// Number of bytes remaining in the buffer before it is full.
    @inlinable
    public var remaining: Int {
        span.count - offset
    }

    /// Total number of bytes written so far.
    @inlinable
    public var bytesWritten: Int {
        offset
    }

    /// Whether the writer has reached the end of the buffer.
    @inlinable
    public var isFull: Bool {
        offset >= span.count
    }

    // MARK: - Binary Writers

    @inlinable
    public mutating func writeUInt8(_ value: UInt8) {
        precondition(offset < span.count, "ByteWriter buffer overflow")
        span.writeUInt8(value, at: offset)
        offset += 1
    }

    @inlinable
    public mutating func writeInt8(_ value: Int8) {
        writeUInt8(UInt8(bitPattern: value))
    }

    @inlinable
    public mutating func writeUInt16LE(_ value: UInt16) {
        precondition(offset + 2 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt16LE(value, at: offset)
        offset += 2
    }

    @inlinable
    public mutating func writeUInt16BE(_ value: UInt16) {
        precondition(offset + 2 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt16BE(value, at: offset)
        offset += 2
    }

    @inlinable
    public mutating func writeInt16LE(_ value: Int16) {
        writeUInt16LE(UInt16(bitPattern: value))
    }

    @inlinable
    public mutating func writeInt16BE(_ value: Int16) {
        writeUInt16BE(UInt16(bitPattern: value))
    }

    @inlinable
    public mutating func writeUInt32LE(_ value: UInt32) {
        precondition(offset + 4 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt32LE(value, at: offset)
        offset += 4
    }

    @inlinable
    public mutating func writeUInt32BE(_ value: UInt32) {
        precondition(offset + 4 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt32BE(value, at: offset)
        offset += 4
    }

    @inlinable
    public mutating func writeInt32LE(_ value: Int32) {
        writeUInt32LE(UInt32(bitPattern: value))
    }

    @inlinable
    public mutating func writeInt32BE(_ value: Int32) {
        writeUInt32BE(UInt32(bitPattern: value))
    }

    @inlinable
    public mutating func writeUInt64LE(_ value: UInt64) {
        precondition(offset + 8 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt64LE(value, at: offset)
        offset += 8
    }

    @inlinable
    public mutating func writeUInt64BE(_ value: UInt64) {
        precondition(offset + 8 <= span.count, "ByteWriter buffer overflow")
        span.writeUInt64BE(value, at: offset)
        offset += 8
    }

    @inlinable
    public mutating func writeInt64LE(_ value: Int64) {
        writeUInt64LE(UInt64(bitPattern: value))
    }

    @inlinable
    public mutating func writeInt64BE(_ value: Int64) {
        writeUInt64BE(UInt64(bitPattern: value))
    }

    @inlinable
    public mutating func writeFloatLE(_ value: Float) {
        writeUInt32LE(value.bitPattern)
    }

    @inlinable
    public mutating func writeFloatBE(_ value: Float) {
        writeUInt32BE(value.bitPattern)
    }

    @inlinable
    public mutating func writeDoubleLE(_ value: Double) {
        writeUInt64LE(value.bitPattern)
    }

    @inlinable
    public mutating func writeDoubleBE(_ value: Double) {
        writeUInt64BE(value.bitPattern)
    }

    @inlinable
    public mutating func write<T: FixedWidthInteger>(_ value: T, endianness: Endianness = .little) {
        let size = MemoryLayout<T>.size
        precondition(offset + size <= span.count, "ByteWriter buffer overflow")
        span.write(value, at: offset, endianness: endianness)
        offset += size
    }

    /// Writes raw bytes from a ByteSpan into the buffer.
    @inlinable
    public mutating func writeBytes(_ bytes: ByteSpan) {
        precondition(offset + bytes.count <= span.count, "ByteWriter buffer overflow")
        span.copyBytes(from: bytes, at: offset)
        offset += bytes.count
    }

    /// Skips forward by `count` bytes. Negative counts trap: the cursor
    /// only moves forward (mirrors `ByteReader.skip`).
    @inlinable
    public mutating func skip(_ count: Int) {
        precondition(count >= 0 && offset + count <= span.count, "ByteWriter skip overflow")
        offset += count
    }
}
