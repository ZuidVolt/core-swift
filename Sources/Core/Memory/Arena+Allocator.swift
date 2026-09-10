// Sources/Core/Memory/Arena+Allocator.swift
import CoreCxx

@usableFromInline
internal func arenaAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let ctx = context else { return nil }
    let arena = ctx.assumingMemoryBound(to: Arena.self)

    switch mode {
    case AllocatorMode.alloc.rawValue:
        return arena.pointee.allocateRaw(bytes: size, alignment: alignment)
    case AllocatorMode.free.rawValue:
        // Bump arenas do not support individual frees
        return nil
    case AllocatorMode.freeAll.rawValue:
        arena.pointee.reset()
        return nil
    case AllocatorMode.resize.rawValue:
        guard let newPtr = arena.pointee.allocateRaw(bytes: size, alignment: alignment) else {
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

extension Arena {
    /// Executes a closure with a unified procedural Allocator handle pointing to this Arena.
    @inlinable
    public mutating func withAllocator<R>(_ body: (Allocator) throws -> R) rethrows -> R {
        try withUnsafeMutablePointer(to: &self) { ptr in
            let alloc = Allocator(
                proc: arenaAllocatorProc,
                context: UnsafeMutableRawPointer(ptr)
            )
            return try body(alloc)
        }
    }
}

extension UnsafeMutablePointer where Pointee == Arena {
    /// Returns a unified procedural Allocator handle pointing to this Arena.
    @inlinable
    public var allocator: Allocator {
        Allocator(
            proc: arenaAllocatorProc,
            context: UnsafeMutableRawPointer(self)
        )
    }
}
