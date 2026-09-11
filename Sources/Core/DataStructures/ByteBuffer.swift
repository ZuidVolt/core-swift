// Sources/Core/DataStructures/ByteBuffer.swift
import CoreCxx

#if !Embedded
    public import Foundation
#endif

/// A dynamic, growable byte buffer backed by an explicit or default procedural `Allocator`.
/// Layout: Move-only (`~Copyable`), deterministic lifecycle, zero ARC.
public struct ByteBuffer: ~Copyable {
    @usableFromInline
    internal var storage: UnsafeMutablePointer<UInt8>

    @usableFromInline
    internal var _count: Int

    @usableFromInline
    internal var _capacity: Int

    @usableFromInline
    internal var allocator: Allocator

    #if !Embedded
        /// Initializes an empty ByteBuffer with the requested initial capacity.
        /// Defaults to `Allocator.system` in hosted environments.
        @inlinable
        public init(capacity: Int = 32, allocator: Allocator = Allocator.system) {
            let cap = max(16, capacity)
            guard let raw = allocator.allocate(bytes: cap, alignment: 16) else {
                fatalError("ByteBuffer allocation failed")
            }
            self.storage = raw.bindMemory(to: UInt8.self, capacity: cap)
            self._count = 0
            self._capacity = cap
            self.allocator = allocator
        }
    #else
        /// Initializes an empty ByteBuffer with an explicit Allocator on embedded targets.
        @inlinable
        public init(capacity: Int, allocator: Allocator) {
            let cap = max(16, capacity)
            guard let raw = allocator.allocate(bytes: cap, alignment: 16) else {
                fatalError("ByteBuffer allocation failed")
            }
            self.storage = raw.bindMemory(to: UInt8.self, capacity: cap)
            self._count = 0
            self._capacity = cap
            self.allocator = allocator
        }
    #endif

    /// Number of active bytes currently in the buffer.
    @inlinable
    public var count: Int {
        _count
    }

    /// Allocated capacity of the buffer.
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
        var newCap = _capacity * 2
        while newCap < minimumCapacity {
            newCap *= 2
        }
        guard let newRaw = allocator.allocate(bytes: newCap, alignment: 16) else {
            fatalError("ByteBuffer reallocation failed")
        }
        let newStorage = newRaw.bindMemory(to: UInt8.self, capacity: newCap)
        if _count > 0 {
            newStorage.update(from: storage, count: _count)
        }
        allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
        self.storage = newStorage
        self._capacity = newCap
    }

    /// Appends a single byte.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        if _count == _capacity {
            reserveCapacity(_capacity * 2)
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
    @inlinable
    public mutating func appendUInt16LE(_ value: UInt16) {
        if _count + 2 > _capacity { reserveCapacity(_count + 2) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.littleEndian, as: UInt16.self)
        _count += 2
    }

    /// Appends a 16-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt16BE(_ value: UInt16) {
        if _count + 2 > _capacity { reserveCapacity(_count + 2) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.bigEndian, as: UInt16.self)
        _count += 2
    }

    /// Appends a 32-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt32LE(_ value: UInt32) {
        if _count + 4 > _capacity { reserveCapacity(_count + 4) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.littleEndian, as: UInt32.self)
        _count += 4
    }

    /// Appends a 32-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt32BE(_ value: UInt32) {
        if _count + 4 > _capacity { reserveCapacity(_count + 4) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.bigEndian, as: UInt32.self)
        _count += 4
    }

    /// Appends a 64-bit unsigned integer in Little-Endian format.
    @inlinable
    public mutating func appendUInt64LE(_ value: UInt64) {
        if _count + 8 > _capacity { reserveCapacity(_count + 8) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.littleEndian, as: UInt64.self)
        _count += 8
    }

    /// Appends a 64-bit unsigned integer in Big-Endian format.
    @inlinable
    public mutating func appendUInt64BE(_ value: UInt64) {
        if _count + 8 > _capacity { reserveCapacity(_count + 8) }
        let raw = UnsafeMutableRawPointer(storage + _count)
        raw.storeBytes(of: value.bigEndian, as: UInt64.self)
        _count += 8
    }

    /// Resets the buffer count to zero, optionally releasing allocated memory.
    @inlinable
    public mutating func removeAll(keepingCapacity: Bool = false) {
        _count = 0
        if !keepingCapacity, _capacity > 16 {
            allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
            self._capacity = 16
            guard let raw = allocator.allocate(bytes: 16, alignment: 16) else {
                fatalError("ByteBuffer reset allocation failed")
            }
            self.storage = raw.bindMemory(to: UInt8.self, capacity: 16)
        }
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
        allocator.deallocate(pointer: UnsafeMutableRawPointer(storage), bytes: _capacity, alignment: 16)
    }
}

#if !Embedded
    extension ByteBuffer {
        /// Zero-copy conversion of the active bytes into a Foundation Data object.
        public var asData: Foundation.Data {
            if _count == 0 { return Foundation.Data() }
            return Foundation.Data(bytes: storage, count: _count)
        }

        /// Initializes a ByteBuffer copying the contents of a Foundation Data.
        public init(data: Foundation.Data, allocator: Allocator = Allocator.system) {
            self.init(capacity: max(16, data.count), allocator: allocator)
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
