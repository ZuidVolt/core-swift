// Sources/Core/Algorithms/Hashing.swift
//
// Zero-allocation, Embedded-safe cryptographic hashing (SHA-256 & BLAKE2s-256)
// backed by freestanding C++20 kernels in CoreCxx.

import CoreCxx

/// Fixed 32-byte (256-bit) digest value stored inline as 4 `UInt64` words.
/// Zero heap allocations, `BitwiseCopyable`, 4-instruction equality.
public struct Digest256: Sendable, BitwiseCopyable, Equatable, Hashable {
    public var w0: UInt64
    public var w1: UInt64
    public var w2: UInt64
    public var w3: UInt64

    public static let zero = Digest256(w0: 0, w1: 0, w2: 0, w3: 0)

    @inline(__always)
    public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
        self.w0 = w0
        self.w1 = w1
        self.w2 = w2
        self.w3 = w3
    }

    /// Initializes from an exact 32-byte `ByteSpan`. Returns `nil` if `bytes.count != 32`.
    public init?(bytes: ByteSpan) {
        guard bytes.count == 32 else { return nil }
        var d = Digest256.zero
        bytes.withUnsafeBufferPointer { src in
            guard let s = src.baseAddress else { return }
            withUnsafeMutableBytes(of: &d) { dst in
                guard let out = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var i = 0
                while i < 32 {
                    out[i] = s[i]
                    i += 1
                }
            }
        }
        self = d
    }

    /// Constant-time equality comparison (immune to timing side-channels on MAC/digest checks).
    @inline(__always)
    public func constantTimeEquals(_ other: Digest256) -> Bool {
        ((w0 ^ other.w0) | (w1 ^ other.w1) | (w2 ^ other.w2) | (w3 ^ other.w3)) == 0
    }

    /// Borrows the 32 raw digest bytes as a `ByteSpan`.
    @inline(__always)
    public func withByteSpan<R, E: Swift.Error>(_ body: (ByteSpan) throws(E) -> R) throws(E) -> R {
        var copy = self
        let result: Result<R, E> = withUnsafeBytes(of: &copy) { raw in
            Result { () throws(E) -> R in
                let buf = raw.bindMemory(to: UInt8.self)
                return try body(ByteSpan(Span(_unsafeElements: buf)))
            }
        }
        return try result.get()
    }

    /// Writes the 64-byte lowercase (or uppercase) hex representation into `destination`.
    @discardableResult
    public func formatHex(into destination: inout MutableByteSpan, uppercase: Bool = false) -> Int {
        withByteSpan { span in
            Hex.encode(span, into: &destination, uppercase: uppercase)
        }
    }
}

#if !Embedded
    extension Digest256: CustomStringConvertible {
        public func toHex(uppercase: Bool = false) -> String {
            withByteSpan { Hex.encode($0, uppercase: uppercase) }
        }

        public var description: String {
            toHex()
        }
    }
#endif

// MARK: - SHA-256 (FIPS 180-4)

public enum SHA256 {
    public struct Hasher: Sendable, BitwiseCopyable {
        private var ctx: core_sha256_ctx_t

        public init() {
            self.ctx = core_sha256_ctx_t()
            core_sha256_init(&self.ctx)
        }

        public mutating func update(_ bytes: ByteSpan) {
            bytes.withUnsafeBufferPointer { buf in
                core_sha256_update(&ctx, buf.baseAddress, usize(buf.count))
            }
        }

        public mutating func update(_ bytes: UnsafeRawBufferPointer) {
            let ptr = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
            core_sha256_update(&ctx, ptr, usize(bytes.count))
        }

        public consuming func finalize() -> Digest256 {
            var copy = ctx
            var digest = Digest256.zero
            withUnsafeMutableBytes(of: &digest) { raw in
                guard let dst = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                core_sha256_final(&copy, dst)
            }
            return digest
        }
    }

    /// One-shot SHA-256 hash over a `ByteSpan` (zero heap allocation).
    public static func hash(_ bytes: ByteSpan) -> Digest256 {
        var hasher = Hasher()
        hasher.update(bytes)
        return hasher.finalize()
    }

    #if !Embedded
        public static func hash(_ bytes: [UInt8]) -> Digest256 {
            bytes.withByteSpan { hash($0) }
        }

        public static func hash(_ string: String) -> Digest256 {
            var copy = string
            return copy.withUTF8 { utf8 in
                hash(ByteSpan(Span(_unsafeElements: utf8)))
            }
        }
    #endif
}

// MARK: - BLAKE2s-256 (RFC 7693)

public enum BLAKE2s {
    public struct Hasher: Sendable, BitwiseCopyable {
        private var ctx: core_blake2s_ctx_t

        public init() {
            self.ctx = core_blake2s_ctx_t()
            core_blake2s_init(&self.ctx)
        }

        public mutating func update(_ bytes: ByteSpan) {
            bytes.withUnsafeBufferPointer { buf in
                core_blake2s_update(&ctx, buf.baseAddress, usize(buf.count))
            }
        }

        public mutating func update(_ bytes: UnsafeRawBufferPointer) {
            let ptr = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
            core_blake2s_update(&ctx, ptr, usize(bytes.count))
        }

        public consuming func finalize() -> Digest256 {
            var copy = ctx
            var digest = Digest256.zero
            withUnsafeMutableBytes(of: &digest) { raw in
                guard let dst = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                core_blake2s_final(&copy, dst)
            }
            return digest
        }
    }

    /// One-shot BLAKE2s-256 hash over a `ByteSpan` (zero heap allocation).
    public static func hash(_ bytes: ByteSpan) -> Digest256 {
        var hasher = Hasher()
        hasher.update(bytes)
        return hasher.finalize()
    }

    #if !Embedded
        public static func hash(_ bytes: [UInt8]) -> Digest256 {
            bytes.withByteSpan { hash($0) }
        }

        public static func hash(_ string: String) -> Digest256 {
            var copy = string
            return copy.withUTF8 { utf8 in
                hash(ByteSpan(Span(_unsafeElements: utf8)))
            }
        }
    #endif
}

// MARK: - Ascon-Hash256 (NIST SP 800-232)

public enum AsconHash256 {
    public struct Hasher: Sendable, BitwiseCopyable {
        private var ctx: core_ascon256_ctx_t

        public init() {
            self.ctx = core_ascon256_ctx_t()
            core_ascon256_init(&self.ctx)
        }

        public mutating func update(_ bytes: ByteSpan) {
            bytes.withUnsafeBufferPointer { buf in
                core_ascon256_update(&ctx, buf.baseAddress, usize(buf.count))
            }
        }

        public mutating func update(_ bytes: UnsafeRawBufferPointer) {
            let ptr = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self)
            core_ascon256_update(&ctx, ptr, usize(bytes.count))
        }

        public consuming func finalize() -> Digest256 {
            var copy = ctx
            var digest = Digest256.zero
            withUnsafeMutableBytes(of: &digest) { raw in
                guard let dst = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                core_ascon256_final(&copy, dst)
            }
            return digest
        }
    }

    /// One-shot Ascon-Hash256 (NIST SP 800-232) over a `ByteSpan` (zero heap allocation).
    public static func hash(_ bytes: ByteSpan) -> Digest256 {
        var hasher = Hasher()
        hasher.update(bytes)
        return hasher.finalize()
    }

    #if !Embedded
        public static func hash(_ bytes: [UInt8]) -> Digest256 {
            bytes.withByteSpan { hash($0) }
        }

        public static func hash(_ string: String) -> Digest256 {
            var copy = string
            return copy.withUTF8 { utf8 in
                hash(ByteSpan(Span(_unsafeElements: utf8)))
            }
        }
    #endif
}

// MARK: - rapidhash (Non-Cryptographic, SMHasher3 #1)

public enum RapidHash {
    /// Fast, portable 64-bit non-cryptographic hash over a `ByteSpan` (zero heap allocation).
    @inline(__always)
    public static func hash(_ bytes: ByteSpan, seed: UInt64 = 0) -> UInt64 {
        bytes.withUnsafeBufferPointer { buf in
            UInt64(core_rapidhash(buf.baseAddress, usize(buf.count), u64(seed)))
        }
    }

    #if !Embedded
        public static func hash(_ bytes: [UInt8], seed: UInt64 = 0) -> UInt64 {
            bytes.withByteSpan { hash($0, seed: seed) }
        }

        public static func hash(_ string: String, seed: UInt64 = 0) -> UInt64 {
            var copy = string
            return copy.withUTF8 { utf8 in
                hash(ByteSpan(Span(_unsafeElements: utf8)), seed: seed)
            }
        }
    #endif
}

// MARK: - HMAC-SHA256 (RFC 2104 / RFC 4231)

public enum HMAC {
    /// Computes HMAC-SHA256 over `key` and `message` (zero heap allocation, Embedded-safe).
    public static func sha256(key: ByteSpan, message: ByteSpan) -> Digest256 {
        var keyBlock = InlineArray<64, UInt8>(repeating: 0)
        if key.count > 64 {
            let hashed = SHA256.hash(key)
            hashed.withByteSpan { span in
                for i in 0..<32 { keyBlock[i] = span[i] }
            }
        } else {
            for i in 0..<key.count { keyBlock[i] = key[i] }
        }

        var ipad = InlineArray<64, UInt8>(repeating: 0)
        var opad = InlineArray<64, UInt8>(repeating: 0)
        for i in 0..<64 {
            ipad[i] = keyBlock[i] ^ 0x36
            opad[i] = keyBlock[i] ^ 0x5C
        }

        var inner = SHA256.Hasher()
        withUnsafeBytes(of: ipad) { inner.update($0) }
        inner.update(message)
        let innerDigest = inner.finalize()

        var outer = SHA256.Hasher()
        withUnsafeBytes(of: opad) { outer.update($0) }
        innerDigest.withByteSpan { outer.update($0) }
        return outer.finalize()
    }

    #if !Embedded
        public static func sha256(key: [UInt8], message: [UInt8]) -> Digest256 {
            key.withByteSpan { k in
                message.withByteSpan { m in
                    sha256(key: k, message: m)
                }
            }
        }

        public static func sha256(key: String, message: String) -> Digest256 {
            var kCopy = key
            var mCopy = message
            return kCopy.withUTF8 { k in
                mCopy.withUTF8 { m in
                    sha256(
                        key: ByteSpan(Span(_unsafeElements: k)),
                        message: ByteSpan(Span(_unsafeElements: m))
                    )
                }
            }
        }
    #endif
}
