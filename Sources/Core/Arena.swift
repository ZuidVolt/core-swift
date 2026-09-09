// Sources/Core/Arena.swift
public import CoreCxx

/// A bump allocator wrapping the freestanding C++ CoreArena.
/// Non-copyable to prevent duplicating allocator state.
public struct Arena: ~Copyable {
    @usableFromInline
    internal var cxxArena: CRArena

    @usableFromInline
    internal let memory: UnsafeMutableRawBufferPointer

    @inlinable
    public init(capacity: Int) {
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: capacity,
            alignment: 16
        )
        self.memory = UnsafeMutableRawBufferPointer(start: rawPtr, count: capacity)
        self.cxxArena = CRArena(
            rawPtr.assumingMemoryBound(to: UInt8.self),
            UInt(capacity)
        )
    }

    deinit {
        memory.deallocate()
    }

    /// Allocates an uninitialized contiguous buffer of `count` elements.
    /// Fails deterministically returning `nil` on out-of-memory.
    @inlinable
    public mutating func allocateRaw(
        bytes: Int,
        alignment: Int = 8
    ) -> UnsafeMutableRawPointer? {
        guard let ptr = cxxArena.alloc(UInt(bytes), UInt(alignment)) else {
            return nil
        }
        return ptr
    }

    /// Resets the bump pointer to zero without releasing underlying virtual memory.
    @inlinable
    public mutating func reset() {
        cxxArena.reset()
    }

    /// Remaining available bytes in the arena.
    @inlinable
    public var remainingBytes: Int {
        Int(cxxArena.remaining())
    }
}

extension Arena {
    /// Allocates an uninitialized contiguous buffer of `count` elements of type `T`.
    /// Respects the type's memory alignment and stride automatically.
    @inlinable
    public mutating func allocate<T>(
        _ type: T.Type = T.self,
        count: Int = 1
    ) -> UnsafeMutableBufferPointer<T>? {
        guard count > 0 else { return nil }

        let (byteCount, overflow) = MemoryLayout<T>.stride.multipliedReportingOverflow(by: count)
        guard !overflow else { return nil }

        guard
            let rawPtr = allocateRaw(
                bytes: byteCount,
                alignment: MemoryLayout<T>.alignment
            )
        else {
            return nil
        }

        let typedPtr = rawPtr.bindMemory(to: T.self, capacity: count)
        return UnsafeMutableBufferPointer(start: typedPtr, count: count)
    }
}
