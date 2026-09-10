// Sources/Core/Memory/Allocator.swift

/// An operation mode for unified procedural memory allocation, matching Odin's `Allocator_Mode`.
public enum AllocatorMode: Int32, Sendable {
    case alloc = 0
    case free = 1
    case freeAll = 2
    case resize = 3
}

/// A lightweight, non-generic 16-byte value handle for procedural memory allocation.
/// Matches the Odin `mem.Allocator` design: avoids generic viral infection (`Container<A: Allocator>`)
/// and Swift existential boxing (`any Allocator`), enabling zero-cost procedural dispatch across all allocators.
public struct Allocator: Copyable {
    /// C-convention allocation procedure pointer: zero ARC, zero heap boxing.
    public typealias Proc =
        @convention(c) (
            _ context: UnsafeMutableRawPointer?,
            _ mode: Int32,
            _ size: Int,
            _ alignment: Int,
            _ oldPtr: UnsafeMutableRawPointer?,
            _ oldSize: Int
        ) -> UnsafeMutableRawPointer?

    public let proc: Proc
    public let context: UnsafeMutableRawPointer?

    @inlinable
    public init(proc: Proc, context: UnsafeMutableRawPointer?) {
        self.proc = proc
        self.context = context
    }

    /// Allocates `bytes` with the specified power-of-two alignment.
    @inlinable
    public func allocate(bytes: Int, alignment: Int = 8) -> UnsafeMutableRawPointer? {
        proc(context, AllocatorMode.alloc.rawValue, bytes, alignment, nil, 0)
    }

    /// Allocates an uninitialized contiguous buffer of `count` elements of type `T`.
    @inlinable
    public func allocate<T: BitwiseCopyable>(
        _ type: T.Type = T.self,
        count: Int = 1
    ) -> UnsafeMutableBufferPointer<T>? {
        allocateTypedBuffer(type, count: count) { bytes, align in
            allocate(bytes: bytes, alignment: align)
        }
    }

    /// Deallocates memory previously allocated by this allocator.
    @inlinable
    public func deallocate(pointer: UnsafeMutableRawPointer, bytes: Int = 0, alignment: Int = 8) {
        _ = proc(context, AllocatorMode.free.rawValue, 0, alignment, pointer, bytes)
    }

    /// Bulk-frees all memory managed by this allocator (supported by Arenas and Pools).
    @inlinable
    public func freeAll() {
        _ = proc(context, AllocatorMode.freeAll.rawValue, 0, 0, nil, 0)
    }

    /// Resizes an allocation in-place or copies to a newly allocated block.
    @inlinable
    public func resize(
        pointer: UnsafeMutableRawPointer,
        oldBytes: Int,
        newBytes: Int,
        alignment: Int = 8
    ) -> UnsafeMutableRawPointer? {
        proc(context, AllocatorMode.resize.rawValue, newBytes, alignment, pointer, oldBytes)
    }
}

/// Helper to allocate an uninitialized contiguous typed buffer using a raw allocation closure.
/// Ensures strict bounds validation, overflow protection, and memory binding.
@inlinable
internal func allocateTypedBuffer<T: BitwiseCopyable>(
    _ type: T.Type = T.self,
    count: Int,
    rawAlloc: (_ bytes: Int, _ alignment: Int) -> UnsafeMutableRawPointer?
) -> UnsafeMutableBufferPointer<T>? {
    guard count > 0 else { return nil }
    let (byteCount, overflow) = MemoryLayout<T>.stride.multipliedReportingOverflow(by: count)
    guard !overflow else { return nil }

    guard let raw = rawAlloc(byteCount, MemoryLayout<T>.alignment) else {
        return nil
    }
    let typed = raw.bindMemory(to: T.self, capacity: count)
    return UnsafeMutableBufferPointer(start: typed, count: count)
}
