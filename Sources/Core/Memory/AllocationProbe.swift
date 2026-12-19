// Sources/Core/Memory/AllocationProbe.swift

/// Running counters for an instrumented allocator.
///
/// Accounting contract: `allocations` counts `alloc` requests that returned
/// storage, `resizes` counts successful `resize` requests (which may move
/// storage), `frees` counts `free` requests, and `deniedAfterSeal` counts
/// requests refused after `AllocationProbe.seal`. `bytesAllocated`/`bytesFreed`
/// sum requested sizes (resize contributes its new and old sizes), and
/// `liveBytes`/`peakBytes` track the net.
///
/// `liveBytes` assumes matched allocation/free pairs through the same probe;
/// freeing memory the probe did not allocate drives it negative rather than
/// lying.
///
/// `freeAll` is a bulk release: after forwarding to the backing allocator it
/// zeroes `liveBytes` (every allocation the probe tracked is gone), while
/// `peakBytes` keeps the high-water mark. It is not counted as a `free`
/// because it has no single size; `allocations`, `frees`, `bytesAllocated`
/// and `bytesFreed` keep their per-request totals. `Arena.reset()` invoked
/// directly on the arena bypasses allocator handles entirely, so only resets
/// that arrive as `Allocator.freeAll()` are visible to the probe.
public struct AllocationStatistics: BitwiseCopyable, Sendable {
    public var allocations: Int = 0
    public var resizes: Int = 0
    public var frees: Int = 0
    public var bytesAllocated: Int = 0
    public var bytesFreed: Int = 0
    public var liveBytes: Int = 0
    public var peakBytes: Int = 0
    public var deniedAfterSeal: Int = 0

    public init() {}
}

/// Control block for `Allocator.probing`.
///
/// The allocator handle vended to the body points at this block, so the probe
/// must not move or escape the call. Use it to measure real byte traffic and to
/// enforce the allocate-up-front domain (`seal`).
public struct AllocationProbe: ~Copyable {
    @usableFromInline
    internal var _statistics = AllocationStatistics()

    /// The running counters.
    ///
    /// The getter is an opaque (non-inlinable) call on purpose: the allocator
    /// updates the counters through a raw context pointer, and in optimized
    /// builds a direct stored-property load can be forwarded across those
    /// allocator calls, returning stale counts (measured: release reported one
    /// allocation after two). The accessor is `mutating` as well as
    /// non-inlinable: a read-only borrow may be hoisted or sunk across the
    /// allocator's writes (measured: per-operation deltas inflated 25x), while
    /// an `inout self` call must be assumed to write the probe.
    @inline(never)
    public var statistics: AllocationStatistics {
        mutating get { _statistics }
    }

    public private(set) var isSealed = false
    public private(set) var trapsWhenSealed = false
    var base: Allocator

    public init(base: Allocator) {
        self.base = base
    }

    /// Refuses any further allocation or resize; frees stay allowed. With
    /// `trapping: true` a violation calls `panic` instead of returning nil, for
    /// safety-critical code where allocating after setup is unrecoverable.
    public mutating func seal(trapping: Bool = false) {
        isSealed = true
        trapsWhenSealed = trapping
    }
}

extension Allocator {
    /// Runs `body` with an allocator that forwards to `self` and records
    /// statistics into the probe.
    ///
    /// ```swift
    /// var buffer = InlineByteBuffer<256>()
    /// Allocator.probing(over: .system) { allocator, probe in
    ///     // setup...
    ///     probe.seal()
    ///     // steady state: any heap request is denied (or traps)
    /// }
    /// ```
    public static func probing<R>(
        over base: Allocator,
        _ body: (Allocator, inout AllocationProbe) -> R
    ) -> R {
        var probe = AllocationProbe(base: base)
        return withUnsafeMutablePointer(to: &probe) { pointer in
            let allocator = Allocator(
                proc: probingAllocatorProc,
                context: UnsafeMutableRawPointer(pointer)
            )
            return body(allocator, &pointer.pointee)
        }
    }
}

@inline(never)
internal func probingAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    guard let context else { return nil }
    let probe = context.assumingMemoryBound(to: AllocationProbe.self)
    let base = probe.pointee.base
    switch mode {
    case AllocatorMode.alloc.rawValue:
        if probe.pointee.isSealed {
            probe.pointee._statistics.deniedAfterSeal += 1
            if probe.pointee.trapsWhenSealed { panic("AllocationProbe: allocation after seal") }
            return nil
        }
        guard let pointer = base.allocate(bytes: size, alignment: alignment) else { return nil }
        probe.pointee._statistics.allocations += 1
        probe.pointee._statistics.bytesAllocated += size
        probe.pointee._statistics.liveBytes += size
        probe.pointee._statistics.peakBytes = max(
            probe.pointee._statistics.peakBytes, probe.pointee._statistics.liveBytes)
        return pointer
    case AllocatorMode.free.rawValue:
        guard let oldPtr else { return nil }
        base.deallocate(pointer: oldPtr, bytes: oldSize, alignment: alignment)
        probe.pointee._statistics.frees += 1
        probe.pointee._statistics.bytesFreed += oldSize
        probe.pointee._statistics.liveBytes -= oldSize
        return nil
    case AllocatorMode.resize.rawValue:
        guard let oldPtr else { return nil }
        if probe.pointee.isSealed {
            probe.pointee._statistics.deniedAfterSeal += 1
            if probe.pointee.trapsWhenSealed { panic("AllocationProbe: resize after seal") }
            return nil
        }
        guard
            let pointer = base.resize(
                pointer: oldPtr, oldBytes: oldSize, newBytes: size, alignment: alignment)
        else { return nil }
        probe.pointee._statistics.resizes += 1
        probe.pointee._statistics.bytesAllocated += size
        probe.pointee._statistics.bytesFreed += oldSize
        probe.pointee._statistics.liveBytes += size - oldSize
        probe.pointee._statistics.peakBytes = max(
            probe.pointee._statistics.peakBytes, probe.pointee._statistics.liveBytes)
        return pointer
    case AllocatorMode.freeAll.rawValue:
        base.freeAll()
        // Bulk release: every allocation tracked so far is gone. Keep the
        // peak (high-water mark) but drop the live count to zero.
        probe.pointee._statistics.liveBytes = 0
        return nil
    default:
        return nil
    }
}
