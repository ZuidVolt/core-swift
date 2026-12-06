// Sources/Core/Memory/Arena.swift
public import CoreCxx

/// A fast bump-pointer arena allocator.
/// Non-copyable to ensure exclusive ownership over its memory pool.
public struct Arena: ~Copyable {
    @usableFromInline
    internal enum Backing: BitwiseCopyable {
        case virtualMemory
        case heap
        case borrowed
    }

    @usableFromInline
    internal var cxxArena: CRArena

    @usableFromInline
    internal let memory: UnsafeMutableRawBufferPointer

    @usableFromInline
    internal let backing: Backing

    /// Initializes an Arena backed by OS virtual memory pages (mmap / VirtualAlloc).
    @inlinable
    public init(virtualReservation bytes: Int) {
        let size = max(bytes, 1)
        self.init(virtualReservation: size, resolvedReservation: core_virtual_reserve(usize(size)))
    }

    @inlinable
    internal init(virtualReservation bytes: Int, resolvedReservation: UnsafeMutableRawPointer?) {
        let size = max(bytes, 1)
        let pointer: UnsafeMutableRawPointer
        if let resolvedReservation {
            pointer = resolvedReservation
            self.backing = .virtualMemory
        } else {
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                pointer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
                self.backing = .heap
            #else
                panic(
                    "Arena virtual reservation failed and heap fallback is disabled; use Arena(buffer:) for static backing"
                )
            #endif
        }
        self.memory = UnsafeMutableRawBufferPointer(start: pointer, count: size)
        self.cxxArena = CRArena(
            buffer: pointer.assumingMemoryBound(to: UInt8.self),
            capacity: usize(size),
            offset: 0
        )
    }

    /// Initializes an Arena over a caller-supplied static, stack, or preallocated memory buffer.
    /// Safe for bare-metal Embedded Swift: zero system calls, zero dynamic deallocation.
    @inlinable
    public init(buffer: UnsafeMutableRawBufferPointer) {
        precondition(buffer.baseAddress != nil, "Arena buffer baseAddress cannot be nil")
        self.memory = buffer
        self.cxxArena = CRArena(
            buffer: buffer.baseAddress!.assumingMemoryBound(to: UInt8.self),
            capacity: usize(buffer.count),
            offset: 0
        )
        self.backing = .borrowed
    }

    /// Convenience initializer using virtual memory reservation.
    @inlinable
    public init(capacity: Int) {
        self.init(virtualReservation: capacity)
    }

    deinit {
        switch backing {
        case .virtualMemory:
            if let base = memory.baseAddress {
                core_virtual_free(base, usize(memory.count))
            }
        case .heap:
            memory.baseAddress?.deallocate()
        case .borrowed:
            break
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
        var arena = cxxArena
        return Int(core_arena_remaining(&arena))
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
        guard let ptr = core_arena_alloc(&cxxArena, usize(bytes), usize(alignment)) else {
            return nil
        }
        return ptr
    }

    /// Resets the bump pointer to zero without releasing underlying virtual memory.
    @inlinable
    public mutating func reset() {
        core_arena_reset(&cxxArena)
    }

    /// Rewinds the bump pointer to a previous checkpoint.
    @inlinable
    public mutating func rewind(to checkpoint: Int) {
        precondition(checkpoint >= 0 && checkpoint <= Int(cxxArena.capacity), "Invalid checkpoint offset")
        cxxArena.offset = usize(checkpoint)
    }

    /// Executes a scoped closure with automatic checkpoint rewind on exit (Odin's `Arena_Temp`).
    @inlinable
    public mutating func withTemporaryScope<R, E: Error>(_ body: (inout Self) throws(E) -> R) rethrows -> R {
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
