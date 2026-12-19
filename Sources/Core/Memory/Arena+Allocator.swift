// Sources/Core/Memory/Arena+Allocator.swift
import CoreCxx

/// Procedural allocator trampoline for an `Arena`.
///
/// The context is the arena's `CRArena` bump state, not the `Arena` wrapper:
/// every arena flavour (borrowed, heap, virtual) shares that C layout, so this
/// proc keeps working if `Arena`'s ownership representation changes. All modes
/// touch only the bump state (alloc/resize move the offset, freeAll resets it).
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
    let bump = ctx.assumingMemoryBound(to: CRArena.self)

    switch mode {
    case AllocatorMode.alloc.rawValue:
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "Arena alignment must be a non-zero power of two"
        )
        return core_arena_alloc(bump, usize(size), usize(alignment))
    case AllocatorMode.free.rawValue:
        // Bump arenas do not support individual frees
        return nil
    case AllocatorMode.freeAll.rawValue:
        core_arena_reset(bump)
        return nil
    case AllocatorMode.resize.rawValue:
        precondition(
            alignment > 0 && (alignment & (alignment - 1)) == 0,
            "Arena alignment must be a non-zero power of two"
        )
        guard let newPtr = core_arena_alloc(bump, usize(size), usize(alignment)) else {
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
    /// The vended `Allocator` borrows this arena's bump state by raw address. Two rules apply:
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
        try withUnsafeMutablePointer(to: &self.cxxArena) { ptr in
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
        let context = withUnsafeMutablePointer(to: &self.pointee.cxxArena) {
            UnsafeMutableRawPointer($0)
        }
        return Allocator(proc: arenaAllocatorProc, context: context)
    }
}
