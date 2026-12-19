// Sources/Core/DataStructures/ByteBuffer.swift
import CoreCxx

#if FoundationInterop && !Embedded
    public import Foundation
#endif

/// The single immortal byte addressed by an empty `ByteBuffer`'s storage
/// pointer. It is never read or written; see the storage invariant on
/// `ByteBuffer`.
@usableFromInline
nonisolated(unsafe) var byteBufferEmptyStorage: UInt8 = 0

/// A dynamic, growable byte buffer backed by an explicit or default procedural `Allocator`.
/// Layout: Move-only (`~Copyable`), deterministic lifecycle, zero ARC.
///
/// ### Storage invariant
/// `_capacity == 0` exactly when this buffer owns no storage. In that state
/// `storage` points at `byteBufferEmptyStorage`, a single immortal byte that
/// is never read, written, advanced or freed: every path that accesses
/// `storage` memory first establishes `_capacity > 0` (or `_count > 0`, which
/// implies it). Forming an empty `Span`/`MutableSpan` over the sentinel is
/// allowed and touches no memory. The first append or reserve installs a real
/// allocation of at least 16 bytes, and releasing capacity returns to the
/// empty state.
public struct ByteBuffer: ~Copyable {
    @usableFromInline
    internal var storage: UnsafeMutablePointer<UInt8>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _capacity: Int

    @usableFromInline
    internal var allocator: Allocator

    /// Initializes an empty ByteBuffer with the requested initial capacity using the active default allocator.
    ///
    /// A capacity of 0 (or less) allocates nothing: storage is acquired on the
    /// first append or reserve. Positive capacities round up to the 16-byte minimum.
    @inlinable
    public init(capacity: Int = 32, allocator: Allocator = .default) {
        self._count = 0
        self.allocator = allocator
        if capacity > 0 {
            let cap = max(16, capacity)
            guard let raw = allocator.allocate(bytes: cap, alignment: 16) else {
                panic("ByteBuffer allocation failed")
            }
            self.storage = raw.bindMemory(to: UInt8.self, capacity: cap)
            self._capacity = cap
        } else {
            self.storage = withUnsafeMutablePointer(to: &byteBufferEmptyStorage) { $0 }
            self._capacity = 0
        }
    }

    /// Number of active bytes currently in the buffer.
    @inlinable
    public var count: Int {
        _count
    }

    /// Allocated capacity of the buffer; 0 when no storage is owned.
    @inlinable
    public var capacity: Int {
        _capacity
    }

    /// Whether the buffer contains zero bytes.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Reserves capacity for at least `minimumCapacity` bytes.
    @inlinable
    public mutating func reserveCapacity(_ minimumCapacity: Int) {
        guard minimumCapacity > _capacity else { return }
        var newCap = max(16, _capacity)
        while newCap < minimumCapacity {
            newCap *= 2
        }
        guard let newRaw = allocator.allocate(bytes: newCap, alignment: 16) else {
            panic("ByteBuffer reallocation failed")
        }
        let newStorage = newRaw.bindMemory(to: UInt8.self, capacity: newCap)
        if _count > 0 {
            newStorage.update(from: storage, count: _count)
        }
        if _capacity > 0 {
            allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
        }
        self.storage = newStorage
        self._capacity = newCap
    }

    /// Appends a single byte.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        if _count == _capacity {
            reserveCapacity(_count + 1)
        }
        storage[_count] = byte
        _count += 1
    }

    /// Appends all bytes from a borrowed ByteSpan.
    @inlinable
    public mutating func append(bytes: ByteSpan) {
        if bytes.isEmpty { return }
        if _count + bytes.count > _capacity {
            reserveCapacity(_count + bytes.count)
        }
        bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            (storage + _count).update(from: base, count: bytes.count)
        }
        _count += bytes.count
    }

    /// Appends a 16-bit unsigned integer in Little-Endian format.
    /// Uses memcpy (not storeBytes): the append point is unaligned whenever
    /// _count is odd, which HardFaults strict-alignment ARM (see MutableByteSpan).
    @inlinable
    public mutating func appendUInt16LE(_ value: UInt16) {
        if _count + 2 > _capacity { reserveCapacity(_count + 2) }
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 2)
        }
        _count += 2
    }

    /// Appends a 16-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt16BE(_ value: UInt16) {
        if _count + 2 > _capacity { reserveCapacity(_count + 2) }
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 2)
        }
        _count += 2
    }

    /// Appends a 32-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt32LE(_ value: UInt32) {
        if _count + 4 > _capacity { reserveCapacity(_count + 4) }
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 4)
        }
        _count += 4
    }

    /// Appends a 32-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt32BE(_ value: UInt32) {
        if _count + 4 > _capacity { reserveCapacity(_count + 4) }
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 4)
        }
        _count += 4
    }

    /// Appends a 64-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt64LE(_ value: UInt64) {
        if _count + 8 > _capacity { reserveCapacity(_count + 8) }
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 8)
        }
        _count += 8
    }

    /// Appends a 64-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt64BE(_ value: UInt64) {
        if _count + 8 > _capacity { reserveCapacity(_count + 8) }
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { src in
            UnsafeMutableRawPointer(storage + _count).copyMemory(from: src.baseAddress!, byteCount: 8)
        }
        _count += 8
    }

    /// Resets the buffer count to zero, optionally releasing allocated memory.
    ///
    /// When releasing, all owned storage is returned to the allocator in one
    /// free and the buffer returns to the unallocated state (`capacity == 0`);
    /// the next append or reserve allocates again. With `keepingCapacity: true`
    /// the storage is retained and reused.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _count = 0
        guard !keepingCapacity, _capacity > 0 else { return }
        allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
        self.storage = withUnsafeMutablePointer(to: &byteBufferEmptyStorage) { $0 }
        self._capacity = 0
    }

    /// Lends a non-escapable read-only ByteSpan over the active bytes tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> ByteSpan {
        ByteSpan(Span(_unsafeStart: storage, count: _count))
    }

    /// Lends an exclusive MutableByteSpan over the active bytes tied to self's mutable lifetime.
    @inlinable
    @_lifetime(&self)
    public mutating func asMutableSpan() -> MutableByteSpan {
        MutableByteSpan(MutableSpan(_unsafeStart: storage, count: _count))
    }

    deinit {
        if _capacity > 0 {
            allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
        }
    }
}

#if FoundationInterop && !Embedded
    extension ByteBuffer {
        /// Copies the active bytes into a Foundation Data object.
        public var asData: Foundation.Data {
            if _count == 0 { return Foundation.Data() }
            return Foundation.Data(bytes: storage, count: _count)
        }

        /// Initializes a ByteBuffer copying the contents of a Foundation Data.
        public init(data: Foundation.Data, allocator: Allocator = Allocator.system) {
            self.init(capacity: data.count, allocator: allocator)
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress, !data.isEmpty {
                    let buf = base.bindMemory(to: UInt8.self, capacity: data.count)
                    storage.update(from: buf, count: data.count)
                    self._count = data.count
                }
            }
        }
    }
#endif
