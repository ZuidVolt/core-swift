// Tests/Support/AllocationHelpers.swift
//
// Shared test helpers: a C-convention counting allocator that records every
// alloc/free it serves (lets any heap/allocation suite prove exact allocation
// costs without duplicating the proc), plus single-call VirtualIO probe
// writes (chunking-sensitive handlers keep their explicit write loops).

import Core

/// Mutable counters threaded through `countingAllocProc` as opaque context.
///
/// Byte accounting is exact whenever callers report true sizes (all Core
/// containers pass real byte counts to allocate/deallocate; callers that pass
/// `bytes: 0` are counted as operations only).
struct CountBox {
    var allocs: Int = 0
    var frees: Int = 0
    var bytesAllocated: Int = 0
    var bytesFreed: Int = 0
}

/// A test-only explicit allocator proc that counts allocations and frees,
/// then forwards to direct heap allocation. Install via:
///
/// ```swift
/// var box = CountBox()
/// withUnsafeMutablePointer(to: &box) { boxPtr in
///     let alloc = Allocator(proc: countingAllocProc, context: UnsafeMutableRawPointer(boxPtr))
///     ...
/// }
/// ```
func countingAllocProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let ctx = context else { return nil }
    let box = ctx.assumingMemoryBound(to: CountBox.self)
    switch mode {
    case AllocatorMode.alloc.rawValue:
        guard size > 0 else { return nil }
        box.pointee.allocs += 1
        box.pointee.bytesAllocated += size
        return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
    case AllocatorMode.free.rawValue:
        if let ptr = oldPtr {
            box.pointee.frees += 1
            box.pointee.bytesFreed += oldSize
            ptr.deallocate()
        }
        return nil
    case AllocatorMode.freeAll.rawValue:
        return nil
    case AllocatorMode.resize.rawValue:
        guard size > 0 else {
            if let ptr = oldPtr {
                box.pointee.frees += 1
                box.pointee.bytesFreed += oldSize
                ptr.deallocate()
            }
            return nil
        }
        box.pointee.allocs += 1
        box.pointee.bytesAllocated += size
        let fresh = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
        if let old = oldPtr, oldSize > 0 {
            fresh.copyMemory(from: old, byteCount: min(oldSize, size))
            old.deallocate()
            box.pointee.frees += 1
            box.pointee.bytesFreed += oldSize
        }
        return fresh
    default:
        return nil
    }
}

/// Writes text to a VirtualIO descriptor in one call. For probe handlers
/// emitting canned output; negative fds are ignored so callers skip the
/// `fd >= 0` guard.
func writeText(_ text: String, to fd: Int32, on io: VirtualIO) {
    guard fd >= 0 else { return }
    let bytes = Array(text.utf8)
    bytes.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
            _ = io.write(fd: fd, buf: base, count: raw.count)
        }
    }
}
