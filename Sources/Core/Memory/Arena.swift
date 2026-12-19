// Sources/Core/Memory/Arena.swift
public import CoreCxx

/// A fast bump-pointer arena allocator.
/// Non-copyable to ensure exclusive ownership over its memory pool.
///
/// The owning initializers (`init(capacity:)`, `init(virtualReservation:)`) are
/// only compiled where the target can actually provide storage: a hosted OS with
/// virtual memory or a heap. On freestanding / Embedded targets an `Arena` can
/// only borrow caller memory (`init(buffer:)`), so requesting an owned arena is
/// a compile-time error instead of a runtime trap. Use `BufferArena` with static
/// storage on bare metal.
///
/// ### Allocator handles
/// `withAllocator` vends a procedural `Allocator` whose context points at the
/// bump state, not at the `Arena` wrapper. The handle is valid only while the
/// arena is alive and has not moved; using it after the arena relocates is a
/// dangling-pointer bug the optimizer can expose at `-O`. For handles that
/// outlive a scoped closure, pin the arena first:
/// `withUnsafeMutablePointer(to: &arena) { $0.allocator }`.
public struct Arena: ~Copyable {
    @usableFromInline
    internal var cxxArena: CRArena

    #if CORE_HAS_VIRTUAL_MEM || CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        private enum Backing: BitwiseCopyable {
            case virtualMemory
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                case heap
            #endif
            case borrowed
        }

        private let backing: Backing

        /// Initializes an Arena backed by OS virtual memory pages (mmap / VirtualAlloc).
        public init(virtualReservation bytes: Int) {
            let size = max(bytes, 1)
            self.init(virtualReservation: size, resolvedReservation: core_virtual_reserve(usize(size)))
        }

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
            self.cxxArena = CRArena(
                buffer: pointer.assumingMemoryBound(to: UInt8.self),
                capacity: usize(size),
                offset: 0
            )
        }

        /// Convenience initializer using virtual memory reservation.
        public init(capacity: Int) {
            self.init(virtualReservation: capacity)
        }

        deinit {
            switch backing {
            case .virtualMemory:
                if let base = cxxArena.buffer {
                    core_virtual_free(UnsafeMutableRawPointer(base), cxxArena.capacity)
                }
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                case .heap:
                    if let base = cxxArena.buffer {
                        UnsafeMutableRawPointer(base).deallocate()
                    }
            #endif
            case .borrowed:
                break
            }
        }
    #else
        /// Unavailable on freestanding targets: there is no heap or virtual memory to own.
        @available(
            *,
            unavailable,
            message:
                "Arena(capacity:) needs virtual memory or a heap; on freestanding targets use Arena(buffer:) or BufferArena"
        )
        @inlinable
        public init(capacity: Int) {
            panic("unreachable: Arena(capacity:) is unavailable on freestanding targets")
        }

        /// Unavailable on freestanding targets: there is no virtual memory to reserve.
        @available(
            *,
            unavailable,
            message:
                "Arena(virtualReservation:) needs virtual memory; on freestanding targets use Arena(buffer:) or BufferArena"
        )
        @inlinable
        public init(virtualReservation bytes: Int) {
            panic("unreachable: Arena(virtualReservation:) is unavailable on freestanding targets")
        }
    #endif

    /// Initializes an Arena over a caller-supplied static, stack, or preallocated memory buffer.
    /// Safe for bare-metal Embedded Swift: zero system calls, zero dynamic deallocation.
    public init(buffer: UnsafeMutableRawBufferPointer) {
        precondition(buffer.baseAddress != nil, "Arena buffer baseAddress cannot be nil")
        self.cxxArena = CRArena(
            buffer: buffer.baseAddress!.assumingMemoryBound(to: UInt8.self),
            capacity: usize(buffer.count),
            offset: 0
        )
        #if CORE_HAS_VIRTUAL_MEM || CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
            self.backing = .borrowed
        #endif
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
