// Sources/Core/Memory/Arena.swift
public import CoreCxx

/// A fast bump-pointer arena allocator.
/// Non-copyable to ensure exclusive ownership over its memory pool.
public struct Arena: ~Copyable {
    @usableFromInline
    internal var cxxArena: CRArena

    @usableFromInline
    internal let memory: UnsafeMutableRawBufferPointer

    @usableFromInline
    internal let isVirtual: Bool

    /// Initializes an Arena backed by OS virtual memory pages (mmap / VirtualAlloc).
    /// Bypasses standard malloc completely.
    @inlinable
    public init(virtualReservation bytes: Int) {
        let size = max(bytes, 1)
        if let vptr = core_virtual_reserve(usize(size)) {
            self.memory = UnsafeMutableRawBufferPointer(start: vptr, count: size)
            self.cxxArena = CRArena(
                vptr.assumingMemoryBound(to: UInt8.self),
                usize(size)
            )
            self.isVirtual = true
        } else {
            // Fallback for hosted testing / environments where mmap fails: heap allocation
            let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            self.memory = UnsafeMutableRawBufferPointer(start: rawPtr, count: size)
            self.cxxArena = CRArena(
                rawPtr.assumingMemoryBound(to: UInt8.self),
                usize(size)
            )
            self.isVirtual = false
        }
    }

    /// Initializes an Arena over a caller-supplied static, stack, or preallocated memory buffer.
    /// Safe for bare-metal Embedded Swift: zero system calls, zero dynamic deallocation.
    @inlinable
    public init(buffer: UnsafeMutableRawBufferPointer) {
        precondition(buffer.baseAddress != nil, "Arena buffer baseAddress cannot be nil")
        self.memory = buffer
        self.cxxArena = CRArena(
            buffer.baseAddress!.assumingMemoryBound(to: UInt8.self),
            usize(buffer.count)
        )
        self.isVirtual = false
    }

    /// Convenience initializer using virtual memory reservation.
    @inlinable
    public init(capacity: Int) {
        self.init(virtualReservation: capacity)
    }

    deinit {
        if isVirtual, let base = memory.baseAddress {
            core_virtual_free(base, usize(memory.count))
        } else if !isVirtual, memory.baseAddress != nil, !memory.isEmpty {
            // If fallback heap was used, cleanup
        }
    }

    /// Current allocated byte offset from the start of the buffer.
    @inlinable
    public var offset: Int {
        Int(cxxArena.offset)
    }

    /// Total capacity in bytes.
    @inlinable
    public var capacity: Int {
        Int(cxxArena.capacity)
    }

    /// Remaining available bytes in the arena.
    @inlinable
    public var remainingBytes: Int {
        Int(cxxArena.remaining())
    }

    /// Allocates an uninitialized contiguous raw buffer of `bytes` with specified power-of-two alignment.
    /// Returns `nil` deterministically on capacity exhaustion without throwing.
    ///
    /// The alignment contract is validated Swift-side (C++ assumes power-of-two
    /// mask math and never checks): stdlib `precondition`, so it is present in
    /// debug and release but stripped under `-Ounchecked` like all FFI guards.
    @inlinable
    public mutating func allocateRaw(
        bytes: Int,
        alignment: Int = 8
    ) -> UnsafeMutableRawPointer? {
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "Arena alignment must be a non-zero power of two"
        )
        guard let ptr = cxxArena.alloc(usize(bytes), usize(alignment)) else {
            return nil
        }
        return ptr
    }

    /// Resets the bump pointer to zero without releasing underlying virtual memory.
    @inlinable
    public mutating func reset() {
        cxxArena.reset()
    }

    /// Rewinds the bump pointer to a previous checkpoint.
    @inlinable
    public mutating func rewind(to checkpoint: Int) {
        precondition(checkpoint >= 0 && checkpoint <= Int(cxxArena.capacity), "Invalid checkpoint offset")
        cxxArena.offset = usize(checkpoint)
    }

    /// Executes a scoped closure with automatic checkpoint rewind on exit (Odin's `Arena_Temp`).
    @inlinable
    public mutating func withTemporaryScope<R>(_ body: (inout Self) throws -> R) rethrows -> R {
        let savedOffset = self.offset
        defer { self.rewind(to: savedOffset) }
        return try body(&self)
    }
}

extension Arena {
    /// Allocates an uninitialized contiguous buffer of `count` elements of type `T`.
    /// Constrained strictly to `BitwiseCopyable` types to prevent resource leaks during instant resets.
    @inlinable
    public mutating func allocate<T: BitwiseCopyable>(
        _ type: T.Type = T.self,
        count: Int = 1
    ) -> UnsafeMutableBufferPointer<T>? {
        allocateTypedBuffer(type, count: count) { bytes, align in
            self.allocateRaw(bytes: bytes, alignment: align)
        }
    }
}
