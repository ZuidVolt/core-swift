// Sources/Core/DataStructures/MutableByteSpan.swift

/// An exclusive mutable slice over contiguous raw bytes.
/// Layout: Exactly 16 bytes. Conforms to `~Escapable` and `~Copyable`, strictly enforcing the Law of Exclusivity.
public struct MutableByteSpan: ~Escapable, ~Copyable {
    @usableFromInline
    internal var bytes: MutableSpan<UInt8>

    /// Creates a MutableByteSpan wrapping a consumed MutableSpan.
    @inlinable
    @_lifetime(copy bytes)
    public init(_ bytes: consuming MutableSpan<UInt8>) {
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

    /// Accesses or modifies the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        get {
            precondition(index >= 0 && index < count, "MutableByteSpan index out of bounds")
            return bytes[index]
        }
        set {
            precondition(index >= 0 && index < count, "MutableByteSpan index out of bounds")
            bytes[index] = newValue
        }
    }

    /// Executes a closure with an unsafe mutable buffer pointer over the elements.
    @inlinable
    public mutating func withUnsafeMutableBufferPointer<R, E: Error>(
        _ body: (UnsafeMutableBufferPointer<UInt8>) throws(E) -> R
    ) throws(E) -> R {
        try bytes.withUnsafeMutableBufferPointer(body)
    }

    // MARK: - Binary In-Place Writers

    @inlinable
    public mutating func writeUInt8(_ value: UInt8, at offset: Int = 0) {
        precondition(offset >= 0 && offset < count, "MutableByteSpan writeUInt8 out of bounds")
        bytes[offset] = value
    }

    @inlinable
    public mutating func writeInt8(_ value: Int8, at offset: Int = 0) {
        writeUInt8(UInt8(bitPattern: value), at: offset)
    }

    // NOTE: All multi-byte writers below use copyMemory (memcpy), NEVER
    // storeBytes(of:as:). storeBytes requires naturally-aligned destinations;
    // after a 1-byte header/tag write any offset can be odd, which HardFaults
    // bare-metal ARM (Cortex-M0 always, M3/M4 with UNALIGN_TRP). memcpy of
    // 2/4/8 bytes compiles to the identical store on arm64/x86.

    @inlinable
    public mutating func writeUInt16LE(_ value: UInt16, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 2 <= count, "MutableByteSpan writeUInt16LE out of bounds")
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 2)
            }
        }
    }

    @inlinable
    public mutating func writeUInt16BE(_ value: UInt16, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 2 <= count, "MutableByteSpan writeUInt16BE out of bounds")
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 2)
            }
        }
    }

    @inlinable
    public mutating func writeInt16LE(_ value: Int16, at offset: Int = 0) {
        writeUInt16LE(UInt16(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeInt16BE(_ value: Int16, at offset: Int = 0) {
        writeUInt16BE(UInt16(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeUInt32LE(_ value: UInt32, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 4 <= count, "MutableByteSpan writeUInt32LE out of bounds")
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 4)
            }
        }
    }

    @inlinable
    public mutating func writeUInt32BE(_ value: UInt32, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 4 <= count, "MutableByteSpan writeUInt32BE out of bounds")
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 4)
            }
        }
    }

    @inlinable
    public mutating func writeInt32LE(_ value: Int32, at offset: Int = 0) {
        writeUInt32LE(UInt32(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeInt32BE(_ value: Int32, at offset: Int = 0) {
        writeUInt32BE(UInt32(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeUInt64LE(_ value: UInt64, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 8 <= count, "MutableByteSpan writeUInt64LE out of bounds")
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 8)
            }
        }
    }

    @inlinable
    public mutating func writeUInt64BE(_ value: UInt64, at offset: Int = 0) {
        precondition(offset >= 0 && offset + 8 <= count, "MutableByteSpan writeUInt64BE out of bounds")
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: 8)
            }
        }
    }

    @inlinable
    public mutating func writeInt64LE(_ value: Int64, at offset: Int = 0) {
        writeUInt64LE(UInt64(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeInt64BE(_ value: Int64, at offset: Int = 0) {
        writeUInt64BE(UInt64(bitPattern: value), at: offset)
    }

    @inlinable
    public mutating func writeFloatLE(_ value: Float, at offset: Int = 0) {
        writeUInt32LE(value.bitPattern, at: offset)
    }

    @inlinable
    public mutating func writeFloatBE(_ value: Float, at offset: Int = 0) {
        writeUInt32BE(value.bitPattern, at: offset)
    }

    @inlinable
    public mutating func writeDoubleLE(_ value: Double, at offset: Int = 0) {
        writeUInt64LE(value.bitPattern, at: offset)
    }

    @inlinable
    public mutating func writeDoubleBE(_ value: Double, at offset: Int = 0) {
        writeUInt64BE(value.bitPattern, at: offset)
    }

    @inlinable
    public mutating func write<T: FixedWidthInteger>(_ value: T, at offset: Int = 0, endianness: Endianness = .little) {
        let size = MemoryLayout<T>.size
        precondition(offset >= 0 && offset + size <= count, "MutableByteSpan write<T> out of bounds")
        var val = endianness == .little ? value.littleEndian : value.bigEndian
        withUnsafeBytes(of: &val) { src in
            withUnsafeMutableBufferPointer { buf in
                UnsafeMutableRawPointer(buf.baseAddress! + offset).copyMemory(
                    from: src.baseAddress!, byteCount: size)
            }
        }
    }

    /// Copies bytes from a read-only ByteSpan into this mutable slice.
    @inlinable
    public mutating func copyBytes(from source: ByteSpan, at offset: Int = 0) {
        precondition(offset >= 0 && offset + source.count <= count, "MutableByteSpan copyBytes out of bounds")
        if source.isEmpty { return }
        withUnsafeMutableBufferPointer { dstBuf in
            source.withUnsafeBufferPointer { srcBuf in
                guard let dst = dstBuf.baseAddress, let src = srcBuf.baseAddress else { return }
                (dst + offset).update(from: src, count: source.count)
            }
        }
    }

    /// Borrows this mutable slice as a read-only ByteSpan.
    @inlinable
    @_lifetime(borrow self)
    public func asReadOnlySpan() -> ByteSpan {
        ByteSpan(bytes.span)
    }
}
