// Sources/Core/Memory/PoolAllocator.swift
public import CoreCxx

@usableFromInline
internal func poolAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let ctx = context else { return nil }
    let pool = ctx.assumingMemoryBound(to: PoolAllocator.self)

    switch mode {
    case AllocatorMode.alloc.rawValue:
        // Pool can satisfy an allocation if size <= blockSize and alignment <= blockAlign
        guard size <= pool.pointee.blockSize else { return nil }
        return pool.pointee.allocate()
    case AllocatorMode.free.rawValue:
        if let ptr = oldPtr {
            pool.pointee.deallocate(ptr)
        }
        return nil
    case AllocatorMode.freeAll.rawValue:
        pool.pointee.reset()
        return nil
    case AllocatorMode.resize.rawValue:
        // If oldPtr is already a pool block and requested size fits, keep same block
        if let old = oldPtr, size <= pool.pointee.blockSize {
            return old
        }
        return nil
    default:
        return nil
    }
}

/// A fast, fixed-size block pool allocator with an intrusive free-list.
/// Provides O(1) allocation and O(1) deallocation with zero external fragmentation.
/// Strictly move-only (~Copyable) to ensure exclusive ownership over its backing buffer.
public struct PoolAllocator: ~Copyable {
    @usableFromInline
    internal var cxxPool: CRPool

    @usableFromInline
    internal let isHeapAllocated: Bool

    /// Initializes a PoolAllocator partitioned within memory allocated from an Arena.
    @inlinable
    public init(
        in arena: UnsafeMutablePointer<Arena>,
        blockCount: Int,
        blockSize: Int,
        alignment: Int = 8
    ) {
        precondition(blockCount > 0, "blockCount must be positive")
        precondition(blockSize > 0, "blockSize must be positive")
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "PoolAllocator alignment must be a non-zero power of two (C++ mask math assumes it)"
        )
        let totalBytes = Int(core_pool_required_buffer_size(usize(blockCount), usize(blockSize), usize(alignment)))

        guard let rawPtr = arena.pointee.allocateRaw(bytes: totalBytes, alignment: alignment) else {
            panic("Failed to allocate backing memory for PoolAllocator in Arena")
        }

        self.init(
            buffer: UnsafeMutableRawBufferPointer(start: rawPtr, count: totalBytes),
            blockSize: blockSize,
            alignment: alignment
        )
    }

    /// Initializes a PoolAllocator over a caller-supplied static, stack, or preallocated memory buffer.
    /// Safe for bare-metal Embedded Swift: zero system calls, zero dynamic deallocation.
    @inlinable
    public init(
        buffer: UnsafeMutableRawBufferPointer,
        blockSize: Int,
        alignment: Int = 8
    ) {
        precondition(buffer.baseAddress != nil, "Pool buffer baseAddress cannot be nil")
        precondition(blockSize > 0, "blockSize must be positive")
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "PoolAllocator alignment must be a non-zero power of two (C++ mask math assumes it)"
        )
        let align = max(alignment, MemoryLayout<UnsafeRawPointer>.size)

        self.isHeapAllocated = false
        self.cxxPool = CRPool()
        core_pool_init(
            &self.cxxPool,
            buffer.baseAddress!.assumingMemoryBound(to: UInt8.self),
            usize(buffer.count),
            usize(blockSize),
            usize(align)
        )
    }

    /// Initializes a PoolAllocator using an independently heap-allocated buffer (hosted testing fallback).
    @inlinable
    public init(
        capacityBytes: Int,
        blockSize: Int,
        alignment: Int = 8
    ) {
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "PoolAllocator alignment must be a non-zero power of two (C++ mask math assumes it)"
        )
        let size = max(capacityBytes, 64)
        let align = max(alignment, MemoryLayout<UnsafeRawPointer>.size)
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: align)

        self.isHeapAllocated = true
        self.cxxPool = CRPool()
        core_pool_init(
            &self.cxxPool,
            rawPtr.assumingMemoryBound(to: UInt8.self),
            usize(size),
            usize(blockSize),
            usize(align)
        )
    }

    deinit {
        if isHeapAllocated, let base = cxxPool.buffer {
            UnsafeMutableRawPointer(base).deallocate()
        }
    }

    /// Allocates a single fixed-size block from the pool in O(1) time.
    /// Returns `nil` when all blocks in the pool are currently allocated.
    @inlinable
    public mutating func allocate() -> UnsafeMutableRawPointer? {
        core_pool_alloc(&cxxPool)
    }

    /// Allocates an uninitialized block typed as `Element`.
    /// Traps if `Element` exceeds the pool's block size or alignment requirements.
    @inlinable
    public mutating func allocate<T>(_ type: T.Type = T.self) -> UnsafeMutablePointer<T>? {
        precondition(
            MemoryLayout<T>.size <= blockSize,
            "Type size exceeds PoolAllocator block size"
        )
        precondition(
            MemoryLayout<T>.alignment <= blockAlign,
            "Type alignment exceeds PoolAllocator block alignment"
        )
        guard let raw = allocate() else { return nil }
        return raw.assumingMemoryBound(to: T.self)
    }

    /// Deallocates a single block back to the pool in O(1) time, prepending it to the free-list.
    @inlinable
    public mutating func deallocate(_ pointer: UnsafeMutableRawPointer) {
        core_pool_dealloc(&cxxPool, pointer)
    }

    /// Deallocates a typed block back to the pool in O(1) time.
    @inlinable
    public mutating func deallocate<T>(_ pointer: UnsafeMutablePointer<T>) {
        deallocate(UnsafeMutableRawPointer(pointer))
    }

    /// Resets the pool free-list to initial state, reclaiming all blocks instantly.
    @inlinable
    public mutating func reset() {
        core_pool_reset(&cxxPool)
    }

    /// Validates whether the given pointer belongs to a valid block inside this pool.
    @inlinable
    public func owns(_ pointer: UnsafeRawPointer) -> Bool {
        var pool = cxxPool
        return core_pool_owns(&pool, pointer)
    }

    /// Usable payload size of each block in bytes (aligned to block alignment).
    @inlinable
    public var blockSize: Int {
        Int(cxxPool.actual_block_size)
    }

    /// Alignment boundary of each block in bytes.
    @inlinable
    public var blockAlign: Int {
        Int(cxxPool.block_align)
    }

    /// Total number of blocks available in the pool.
    @inlinable
    public var totalBlocks: Int {
        Int(cxxPool.total_blocks)
    }

    /// Number of blocks currently allocated and active.
    @inlinable
    public var allocatedBlocks: Int {
        Int(cxxPool.allocated_count)
    }

    /// Number of blocks remaining and available for allocation.
    @inlinable
    public var remainingBlocks: Int {
        var pool = cxxPool
        return Int(core_pool_remaining_blocks(&pool))
    }

    /// Whether all blocks in the pool are currently free.
    @inlinable
    public var isEmpty: Bool {
        cxxPool.allocated_count == 0
    }

    /// Whether all blocks in the pool are currently allocated.
    @inlinable
    public var isFull: Bool {
        var pool = cxxPool
        return core_pool_remaining_blocks(&pool) == 0
    }

    /// Executes a closure with a unified procedural Allocator handle pointing to this PoolAllocator.
    @inlinable
    public mutating func withAllocator<R, E: Error>(_ body: (Allocator) throws(E) -> R) rethrows -> R {
        try withUnsafeMutablePointer(to: &self) { ptr in
            let alloc = Allocator(
                proc: poolAllocatorProc,
                context: UnsafeMutableRawPointer(ptr)
            )
            return try body(alloc)
        }
    }
}

extension UnsafeMutablePointer where Pointee == PoolAllocator {
    /// Returns a unified procedural Allocator handle pointing to this PoolAllocator.
    @inlinable
    public var allocator: Allocator {
        Allocator(
            proc: poolAllocatorProc,
            context: UnsafeMutableRawPointer(self)
        )
    }
}
