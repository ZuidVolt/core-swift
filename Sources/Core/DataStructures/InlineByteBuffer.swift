// Sources/Core/DataStructures/InlineByteBuffer.swift

/// An inline, fixed-capacity byte buffer allocated 100% on the stack or in BSS.
/// Zero dynamic heap allocations. Safe for bare-metal embedded microcontrollers.
public struct InlineByteBuffer<let Capacity: Int>: ~Copyable {
    @usableFromInline
    internal var storage: InlineArray<Capacity, UInt8>

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty InlineByteBuffer with zero heap allocation.
    @inlinable
    public init() {
        self.storage = InlineArray(repeating: 0)
        self._count = 0
    }

    /// Number of active bytes currently stored in the buffer.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of bytes this buffer can hold inline.
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Whether the buffer contains zero active bytes.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the buffer has reached its maximum compile-time capacity.
    @inlinable
    public var isFull: Bool {
        _count == Capacity
    }

    /// Number of bytes remaining before buffer is full.
    @inlinable
    public var remainingCapacity: Int {
        Capacity - _count
    }

    /// Appends a single byte. Traps if capacity is exceeded.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        precondition(_count < Capacity, "InlineByteBuffer capacity exceeded")
        storage[_count] = byte
        _count += 1
    }

    /// Attempts to append a byte. Returns false if capacity is exceeded.
    @inlinable
    public mutating func tryAppend(_ byte: UInt8) -> Bool {
        guard _count < Capacity else { return false }
        storage[_count] = byte
        _count += 1
        return true
    }

    /// Appends all bytes from a borrowed ByteSpan. Traps if capacity is exceeded.
    @inlinable
    public mutating func append(bytes: ByteSpan) {
        precondition(_count + bytes.count <= Capacity, "InlineByteBuffer capacity exceeded")
        guard !bytes.isEmpty else { return }
        let cur = _count
        bytes.withUnsafeBufferPointer { src in
            withUnsafeMutableBytes(of: &storage) { dst in
                (dst.baseAddress! + cur).copyMemory(from: src.baseAddress!, byteCount: bytes.count)
            }
        }
        _count = cur + bytes.count
    }

    /// Appends a 16-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt16LE(_ value: UInt16) {
        precondition(_count + 2 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        storage[cur] = UInt8(truncatingIfNeeded: value)
        storage[cur + 1] = UInt8(truncatingIfNeeded: value >> 8)
        _count = cur + 2
    }

    /// Appends a 16-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt16BE(_ value: UInt16) {
        precondition(_count + 2 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        storage[cur] = UInt8(truncatingIfNeeded: value >> 8)
        storage[cur + 1] = UInt8(truncatingIfNeeded: value)
        _count = cur + 2
    }

    /// Appends a 32-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt32LE(_ value: UInt32) {
        precondition(_count + 4 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        storage[cur] = UInt8(truncatingIfNeeded: value)
        storage[cur + 1] = UInt8(truncatingIfNeeded: value >> 8)
        storage[cur + 2] = UInt8(truncatingIfNeeded: value >> 16)
        storage[cur + 3] = UInt8(truncatingIfNeeded: value >> 24)
        _count = cur + 4
    }

    /// Appends a 32-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt32BE(_ value: UInt32) {
        precondition(_count + 4 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        storage[cur] = UInt8(truncatingIfNeeded: value >> 24)
        storage[cur + 1] = UInt8(truncatingIfNeeded: value >> 16)
        storage[cur + 2] = UInt8(truncatingIfNeeded: value >> 8)
        storage[cur + 3] = UInt8(truncatingIfNeeded: value)
        _count = cur + 4
    }

    /// Appends a 64-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt64LE(_ value: UInt64) {
        precondition(_count + 8 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        for i in 0..<8 {
            storage[cur + i] = UInt8(truncatingIfNeeded: value >> (i * 8))
        }
        _count = cur + 8
    }

    /// Appends a 64-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt64BE(_ value: UInt64) {
        precondition(_count + 8 <= Capacity, "InlineByteBuffer capacity exceeded")
        let cur = _count
        for i in 0..<8 {
            storage[cur + i] = UInt8(truncatingIfNeeded: value >> ((7 - i) * 8))
        }
        _count = cur + 8
    }

    /// Resets the buffer active count to zero.
    @inlinable
    public mutating func removeAll() {
        _count = 0
    }

    /// Lends a non-escapable read-only ByteSpan over the active bytes tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> ByteSpan {
        ByteSpan(storage.span.extracting(0..<_count))
    }

    /// Executes a closure with an exclusive MutableByteSpan over the active bytes.
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableByteSpan) throws(E) -> R
    ) rethrows -> R {
        var fullSpan = storage.mutableSpan
        var activeSpan = MutableByteSpan(fullSpan._mutatingExtracting(0..<_count))
        return try body(&activeSpan)
    }
}
