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
///
/// Unchecked `Sendable` like `IO.Backend`: copying the handle across domains is
/// always memory-safe, but the backing store must tolerate it — `.system` is
/// thread-safe, while an `Arena` handle must not be shared across concurrent tasks.
public struct Allocator: Copyable, @unchecked Sendable {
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
    ///
    /// Backend contract (load-bearing — `List` growth relies on it):
    /// - On success, the first `min(oldBytes, newBytes)` bytes are preserved
    ///   and the old allocation is consumed (do not free it yourself).
    /// - On failure (`nil`), the old allocation is left completely untouched.
    /// Backends that cannot resize (fixed pools) return `nil` unless the
    /// request fits the existing block, in which case they may return it as-is.
    @inlinable
    public func resize(
        pointer: UnsafeMutableRawPointer,
        oldBytes: Int,
        newBytes: Int,
        alignment: Int = 8
    ) -> UnsafeMutableRawPointer? {
        proc(context, AllocatorMode.resize.rawValue, newBytes, alignment, pointer, oldBytes)
    }

    /// Global system procedural allocator backed by `UnsafeMutableRawPointer.allocate/deallocate`.
    public static var system: Self {
        Self(proc: systemAllocatorProc, context: nil)
    }

    // MARK: - Global & Default Allocator Architecture

    #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// The active default allocator for dynamic memory allocations.
        ///
        /// On standard platforms (macOS/Linux), this defaults to `Allocator.system` (libc `malloc`/`free`).
        ///
        /// ### Global Allocator Pattern (Zig "Juicy Main" Style)
        /// In embedded environments or at application startup, set `Allocator.default` once
        /// during system initialization (e.g., in `main.swift` or your hardware `Reset_Handler`):
        /// ```swift
        /// // 1. Allocate a global bump arena or memory pool
        /// var appArena = Arena(capacity: 64 * 1024)
        /// Allocator.default = appArena.allocator()
        ///
        /// // 2. All collections now allocate from appArena automatically without passing an allocator:
        /// var buffer = ByteBuffer(capacity: 128)
        /// var array = FixedList<16, Int>()
        /// var map = HashMap<Int, Int>(capacity: 32)
        /// ```
        ///
        /// ### File-Private Allocator Pattern
        /// To scope an allocator to a specific subsystem or file without passing it manually,
        /// use a file-private convenience extension in that file:
        /// ```swift
        /// // In Sensors.swift:
        /// fileprivate var sensorArena = Arena(capacity: 4096)
        ///
        /// fileprivate extension ByteBuffer {
        ///     init(capacity: Int = 32) {
        ///         self.init(capacity: capacity, allocator: sensorArena.allocator())
        ///     }
        /// }
        ///
        /// func readSensorData() {
        ///     var buf = ByteBuffer() // Automatically allocated in sensorArena!
        /// }
        /// ```
        public static nonisolated(unsafe) var `default`: Allocator = .system
    #else
        /// The active default allocator for dynamic memory allocations on embedded platforms.
        ///
        /// On embedded platforms, `Allocator.default` begins unconfigured as `Allocator.uninitialized`.
        /// You must assign an explicit allocator (such as an `Arena` or hardware pool) during device boot:
        /// ```swift
        /// // In main.swift:
        /// var heapArena = Arena(capacity: 32 * 1024)
        /// Allocator.default = heapArena.allocator()
        /// ```
        public static nonisolated(unsafe) var `default`: Allocator = .uninitialized
    #endif

    /// A sentinel uninitialized allocator that traps if an allocation is attempted before configuration.
    public static var uninitialized: Self {
        Self(proc: uninitializedAllocatorProc, context: nil)
    }

    /// Temporarily overrides `Allocator.default` within the scope of the provided closure.
    ///
    /// The previous default allocator is guaranteed to be restored when the closure exits.
    ///
    /// ### Scoped Temporary Allocator Pattern (Odin `context.allocator` Style)
    /// ```swift
    /// var scratchArena = Arena(capacity: 8192)
    /// Allocator.withDefault(scratchArena.allocator()) {
    ///     var tempBuffer = ByteBuffer(capacity: 64) // uses scratchArena!
    ///     var tempMap = HashMap<Int, Int>()          // uses scratchArena!
    /// }
    /// // Allocator.default is automatically restored here
    /// ```
    @inlinable
    public static func withDefault<R, E: Error>(
        _ newDefault: Self,
        _ body: () throws(E) -> R
    ) rethrows -> R {
        let previous = Self.default
        Self.default = newDefault
        defer { Self.default = previous }
        return try body()
    }
}

@usableFromInline
internal func uninitializedAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    panic("Allocator.default was accessed before being configured; host defaults are disabled")
}

@usableFromInline
internal func systemAllocatorProc(
    context: UnsafeMutableRawPointer?,
    mode: Int32,
    size: Int,
    alignment: Int,
    oldPtr: UnsafeMutableRawPointer?,
    oldSize: Int
) -> UnsafeMutableRawPointer? {
    switch mode {
    case AllocatorMode.alloc.rawValue:
        guard size > 0 else { return nil }
        return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
    case AllocatorMode.free.rawValue:
        if let ptr = oldPtr {
            ptr.deallocate()
        }
        return nil
    case AllocatorMode.freeAll.rawValue:
        return nil
    case AllocatorMode.resize.rawValue:
        guard size > 0 else {
            if let ptr = oldPtr { ptr.deallocate() }
            return nil
        }
        let newPtr = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
        if let old = oldPtr, oldSize > 0 {
            let copyBytes = min(oldSize, size)
            newPtr.copyMemory(from: old, byteCount: copyBytes)
            old.deallocate()
        }
        return newPtr
    default:
        return nil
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
