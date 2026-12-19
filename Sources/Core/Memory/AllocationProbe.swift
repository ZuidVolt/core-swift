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
    public var statistics = AllocationStatistics()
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
            probe.pointee.statistics.deniedAfterSeal += 1
            if probe.pointee.trapsWhenSealed { panic("AllocationProbe: allocation after seal") }
            return nil
        }
        guard let pointer = base.allocate(bytes: size, alignment: alignment) else { return nil }
        probe.pointee.statistics.allocations += 1
        probe.pointee.statistics.bytesAllocated += size
        probe.pointee.statistics.liveBytes += size
        probe.pointee.statistics.peakBytes = max(
            probe.pointee.statistics.peakBytes, probe.pointee.statistics.liveBytes)
        return pointer
    case AllocatorMode.free.rawValue:
        guard let oldPtr else { return nil }
        base.deallocate(pointer: oldPtr, bytes: oldSize, alignment: alignment)
        probe.pointee.statistics.frees += 1
        probe.pointee.statistics.bytesFreed += oldSize
        probe.pointee.statistics.liveBytes -= oldSize
        return nil
    case AllocatorMode.resize.rawValue:
        guard let oldPtr else { return nil }
        if probe.pointee.isSealed {
            probe.pointee.statistics.deniedAfterSeal += 1
            if probe.pointee.trapsWhenSealed { panic("AllocationProbe: resize after seal") }
            return nil
        }
        guard
            let pointer = base.resize(
                pointer: oldPtr, oldBytes: oldSize, newBytes: size, alignment: alignment)
        else { return nil }
        probe.pointee.statistics.resizes += 1
        probe.pointee.statistics.bytesAllocated += size
        probe.pointee.statistics.bytesFreed += oldSize
        probe.pointee.statistics.liveBytes += size - oldSize
        probe.pointee.statistics.peakBytes = max(
            probe.pointee.statistics.peakBytes, probe.pointee.statistics.liveBytes)
        return pointer
    case AllocatorMode.freeAll.rawValue:
        base.freeAll()
        return nil
    default:
        return nil
    }
}
