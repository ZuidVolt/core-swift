// Sources/Core/OS/Entropy/EntropyBackend.swift
//
// Procedural, Embedded-safe cryptographic entropy backend.
// Mirrors `ClockBackend` and `IO.Backend`:
// - Hosted OS: defaults to `arc4random_buf` (Darwin) / `getrandom(2)` (Linux/Musl).
// - Bare-metal Embedded: starts unconfigured; firmware installs hardware RNG (e.g. ESP32 TRNG / RP2040 ROSC).
// - DST / Tests: `Entropy.Backend.with(_:_:)` scopes a deterministic seeded PRNG per task.

/// C-convention hook filling `count` cryptographically secure random bytes into `dst`.
/// Returns `0` on success, non-zero on failure.
public typealias FillRandomHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeMutableRawPointer?,
        Int
    ) -> Int32

public enum Entropy {
    public enum Error: Swift.Error, Sendable, Equatable {
        case unavailable
    }

    public struct Backend: Copyable, @unchecked Sendable {
        public var fillHook: FillRandomHook
        public var context: UnsafeMutableRawPointer?

        @diagnose(
            ExistentialType, as: ignored,
            reason: "Type-erased owner handle; retains deterministic RNG state across copies")
        public var owner: AnyObject?

        public init(
            fill: FillRandomHook,
            context: UnsafeMutableRawPointer? = nil
        ) {
            self.fillHook = fill
            self.context = context
            self.owner = nil
        }

        #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
            public static nonisolated(unsafe) var defaultBackend = Entropy.Backend(fill: hostFillRandom)
        #else
            public static nonisolated(unsafe) var defaultBackend = Entropy.Backend(fill: unconfiguredFillRandom)
        #endif

        #if !Embedded
            @TaskLocal
            public static var localBackend: Entropy.Backend?
        #endif

        /// The active entropy backend (Task-local override if active, else `defaultBackend`).
        public static var current: Entropy.Backend {
            get {
                #if !Embedded
                    if let local = localBackend {
                        return local
                    }
                #endif
                return defaultBackend
            }
            set {
                defaultBackend = newValue
            }
        }

        /// Temporarily installs a custom entropy backend for the duration of `body`.
        @inlinable
        public static func with<R, E: Swift.Error>(
            _ newBackend: Entropy.Backend,
            _ body: () throws(E) -> R
        ) rethrows -> R {
            #if !Embedded
                return try $localBackend.withValue(newBackend) {
                    try body()
                }
            #else
                let previous = defaultBackend
                defaultBackend = newBackend
                defer { defaultBackend = previous }
                return try body()
            #endif
        }

        #if !Embedded
            /// Asynchronously installs a custom entropy backend for the duration of `body`.
            @inlinable
            public static func with<R, E: Swift.Error>(
                _ newBackend: Entropy.Backend,
                _ body: () async throws(E) -> R
            ) async rethrows -> R {
                try await $localBackend.withValue(newBackend) {
                    try await body()
                }
            }
        #endif

        /// Fills `count` random bytes into `dst`. Returns `0` on success.
        @inline(__always)
        public func fill(_ dst: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
            fillHook(context, dst, count)
        }
    }

    // MARK: - High-Level Helpers

    /// Fills `destination` with random bytes from `Entropy.Backend.current`.
    public static func fill(_ destination: inout MutableByteSpan) throws(Self.Error) {
        guard !destination.isEmpty else { return }
        let rc: Int32 = destination.withUnsafeMutableBufferPointer { buf in
            Self.Backend.current.fill(buf.baseAddress, buf.count)
        }
        guard rc == 0 else { throw .unavailable }
    }

    /// Returns a random `UInt64` from `Entropy.Backend.current`.
    public static func nextUInt64() throws(Self.Error) -> UInt64 {
        var value: UInt64 = 0
        let rc = withUnsafeMutableBytes(of: &value) { raw in
            Self.Backend.current.fill(raw.baseAddress, raw.count)
        }
        guard rc == 0 else { throw .unavailable }
        return value
    }

    /// `RandomNumberGenerator` adapter backed by `Entropy.Backend.current`.
    /// Automatically becomes 100% deterministic inside `Entropy.Backend.with(_:_:)` / `Entropy.withSeed(_:_:)`.
    public struct Generator: RandomNumberGenerator, Sendable {
        public init() {}

        public mutating func next() -> UInt64 {
            do {
                return try Entropy.nextUInt64()
            } catch {
                panic("Entropy.Generator: active Entropy.Backend failed")
            }
        }
    }

    #if !Embedded
        /// Scopes a deterministic `DeterministicSource(seed:)` for the duration of `body`.
        public static func withSeed<R, E: Swift.Error>(
            _ seed: UInt64,
            _ body: () throws(E) -> R
        ) rethrows -> R {
            let source = DeterministicSource(seed: seed)
            return try Backend.with(source.makeBackend(), body)
        }

        /// Asynchronously scopes a deterministic `DeterministicSource(seed:)` for the duration of `body`.
        public static func withSeed<R, E: Swift.Error>(
            _ seed: UInt64,
            _ body: () async throws(E) -> R
        ) async rethrows -> R {
            let source = DeterministicSource(seed: seed)
            return try await Backend.with(source.makeBackend(), body)
        }
    #endif

    #if !Embedded
        /// Deterministic seeded entropy source for simulation testing (DST).
        /// Uses `Xoshiro256StarStar` seeded via `SplitMix64`.
        public final class DeterministicSource: @unchecked Sendable {
            private var prng: Xoshiro256StarStar

            public init(seed: UInt64) {
                self.prng = Xoshiro256StarStar(seed: seed)
            }

            public func fillBytes(_ dst: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
                guard count > 0 else { return 0 }
                guard let dst else { return -1 }
                let out = dst.assumingMemoryBound(to: UInt8.self)
                var i = 0
                while i + 8 <= count {
                    let word = prng.next()
                    out[i] = UInt8(truncatingIfNeeded: word)
                    out[i + 1] = UInt8(truncatingIfNeeded: word >> 8)
                    out[i + 2] = UInt8(truncatingIfNeeded: word >> 16)
                    out[i + 3] = UInt8(truncatingIfNeeded: word >> 24)
                    out[i + 4] = UInt8(truncatingIfNeeded: word >> 32)
                    out[i + 5] = UInt8(truncatingIfNeeded: word >> 40)
                    out[i + 6] = UInt8(truncatingIfNeeded: word >> 48)
                    out[i + 7] = UInt8(truncatingIfNeeded: word >> 56)
                    i += 8
                }
                if i < count {
                    var word = prng.next()
                    while i < count {
                        out[i] = UInt8(truncatingIfNeeded: word)
                        word >>= 8
                        i += 1
                    }
                }
                return 0
            }

            /// Builds an `Entropy.Backend` retaining this source.
            public func makeBackend() -> Entropy.Backend {
                var backend = Entropy.Backend(
                    fill: { ctx, dst, count in
                        guard let ctx else { return -1 }
                        let src = Unmanaged<DeterministicSource>.fromOpaque(ctx).takeUnretainedValue()
                        return src.fillBytes(dst, count)
                    },
                    context: Unmanaged.passUnretained(self).toOpaque()
                )
                backend.owner = self
                return backend
            }
        }
    #endif
}

#if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
    @_silgen_name("core_host_random_bytes")
    private func core_host_random_bytes(_ buf: UnsafeMutableRawPointer?, _ len: Int) -> Int32

    @usableFromInline
    internal func hostFillRandom(
        _: UnsafeMutableRawPointer?,
        _ dst: UnsafeMutableRawPointer?,
        _ count: Int
    ) -> Int32 {
        core_host_random_bytes(dst, count)
    }
#else
    @usableFromInline
    internal func unconfiguredFillRandom(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutableRawPointer?,
        _: Int
    ) -> Int32 {
        panic("Entropy.Backend unconfigured")
    }
#endif
