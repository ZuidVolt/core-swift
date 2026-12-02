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
    ///
    /// ### Lifetime contract (read before storing the handle)
    /// The vended `Allocator` borrows this arena by raw address. Two rules apply:
    /// - The arena must **outlive** every use of the handle.
    /// - The arena must **not move** (assignment, capture-by-move, return,
    ///   or any other relocation of this `~Copyable` value) while handles exist.
    /// A move relocates the struct and silently dangles outstanding handles:
    /// allocations through a stale handle succeed into dead storage with no
    /// trap (verified at runtime: context address diverges from the moved
    /// arena, stale alloc returns non-nil, moved arena's offset is untouched).
    /// For long-lived containers prefer the `UnsafeMutablePointer<Arena>`
    /// overloads (`init(in arenaPtr:)`), whose address is caller-stable.
    @inlinable
    public mutating func withAllocator<R, E: Error>(_ body: (Allocator) throws(E) -> R) rethrows -> R {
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
    /// Same lifetime contract as `Arena.withAllocator`: the pointee must
    /// outlive the handle and must not be moved while handles exist.
    @inlinable
    public var allocator: Allocator {
        Allocator(
            proc: arenaAllocatorProc,
            context: UnsafeMutableRawPointer(self)
        )
    }
}
