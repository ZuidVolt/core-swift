// Sources/Core/Memory/BufferArena.swift

import CoreCxx

/// A deterministic, zero-heap pointer-bumping arena backed by a static or pre-allocated memory buffer.
///
/// Designed specifically for embedded microcontrollers and freestanding systems where dynamic heap allocations
/// (`malloc`/`free`) are undesirable, forbidden, or unavailable. Can be backed by static SRAM BSS buffers,
/// stack arrays, or memory-mapped hardware regions.
///
/// ### Characteristics
/// - **Zero Heap**: Never requests pages from kernel or libc heap; all storage is caller-provided.
/// - **Deterministic Bump Allocation**: O(1) pointer-bumping with strict power-of-two alignment.
/// - **Bulk Reset**: O(1) `reset()` reclaims all allocated memory instantly.
/// - **Unified Procedural Allocator**: Vends standard `Allocator` handles for collections (`ByteBuffer`, `List`).
public struct BufferArena: ~Copyable {
    @usableFromInline
    internal var _offset: Int
    public let capacity: Int
    public let basePointer: UnsafeMutableRawPointer

    @inlinable
    public var offset: Int {
        _offset
    }

    /// Initializes a bump arena over the provided contiguous raw memory buffer.
    ///
    /// - Parameter buffer: The mutable backing memory buffer.
    @inlinable
    public init(buffer: UnsafeMutableRawBufferPointer) {
        if let base = buffer.baseAddress, !buffer.isEmpty {
            self.basePointer = base
            self.capacity = buffer.count
        } else {
            self.basePointer = UnsafeMutableRawPointer(bitPattern: 1)!
            self.capacity = 0
        }
        self._offset = 0
    }

    /// Allocates `bytes` with the specified power-of-two alignment.
    ///
    /// Returns `nil` if the requested bytes exceed remaining buffer capacity or if `bytes <= 0`.
    @inlinable
    public mutating func allocate(bytes: Int, alignment: Int = 8) -> UnsafeMutableRawPointer? {
        guard bytes > 0 else { return nil }
        precondition(alignment > 0 && (alignment & (alignment - 1)) == 0, "Alignment must be a power of two")

        let currentAddr = UInt(bitPattern: basePointer) + UInt(_offset)
        let mask = UInt(alignment - 1)
        let alignedAddr = (currentAddr + mask) & ~mask
        let alignedOffset = Int(alignedAddr - UInt(bitPattern: basePointer))
        let newOffset = alignedOffset + bytes

        guard newOffset <= capacity else { return nil }
        self._offset = newOffset
        return UnsafeMutableRawPointer(bitPattern: alignedAddr)
    }

    /// Allocates an uninitialized contiguous buffer of `count` elements of type `T`.
    @inlinable
    public mutating func allocate<T: BitwiseCopyable>(
        _ type: T.Type = T.self,
        count: Int = 1
    ) -> UnsafeMutableBufferPointer<T>? {
        guard count > 0 else { return nil }
        let (byteCount, overflow) = MemoryLayout<T>.stride.multipliedReportingOverflow(by: count)
        guard !overflow else { return nil }

        guard let raw = allocate(bytes: byteCount, alignment: MemoryLayout<T>.alignment) else {
            return nil
        }
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return UnsafeMutableBufferPointer(start: typed, count: count)
    }

    /// Resets the bump pointer to 0, reclaiming all allocated memory instantly.
    @inlinable
    public mutating func reset() {
        self._offset = 0
    }

    /// Number of remaining bytes available in the backing buffer.
    @inlinable
    public var remainingBytes: Int {
        max(0, capacity - _offset)
    }

    /// Executes `body` with a procedural `Allocator` handle pointing to this arena.
    ///
    /// ### Lifetime Contract
    /// The vended `Allocator` borrows this `BufferArena` by raw address. The arena must
    /// outlive every use of the handle and must not be relocated during handle usage.
    @inlinable
    public mutating func withAllocator<R, E: Error>(_ body: (Allocator) throws(E) -> R) rethrows -> R {
        try withUnsafeMutablePointer(to: &self) { ptr in
            let alloc = Allocator(
                proc: bufferArenaAllocatorProc,
                context: UnsafeMutableRawPointer(ptr)
            )
            return try body(alloc)
        }
    }
}

@usableFromInline
internal func bufferArenaAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let ctx = context else { return nil }
    let arena = ctx.assumingMemoryBound(to: BufferArena.self)

    switch mode {
    case AllocatorMode.alloc.rawValue:
        return arena.pointee.allocate(bytes: size, alignment: alignment)
    case AllocatorMode.free.rawValue:
        // Bump arenas do not support individual deallocations
        return nil
    case AllocatorMode.freeAll.rawValue:
        arena.pointee.reset()
        return nil
    case AllocatorMode.resize.rawValue:
        guard let newPtr = arena.pointee.allocate(bytes: size, alignment: alignment) else {
            return nil
        }
        if let old = oldPtr, oldSize > 0 {
            let copyBytes = min(oldSize, size)
            newPtr.copyMemory(from: old, byteCount: copyBytes)
        }
        return newPtr
    default:
        return nil
    }
}

extension UnsafeMutablePointer where Pointee == BufferArena {
    /// Returns a unified procedural `Allocator` handle pointing to this `BufferArena`.
    ///
    /// The pointee must outlive the handle and must not be relocated while handles exist.
    @inlinable
    public var allocator: Allocator {
        Allocator(
            proc: bufferArenaAllocatorProc,
            context: UnsafeMutableRawPointer(self)
        )
    }
}
