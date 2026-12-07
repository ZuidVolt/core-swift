/// Deterministic 64-bit SplitMix64 PRNG (Steele, Lea, Flood 2014).
///
/// Suitable for seeded deterministic simulation testing, property-based testing,
/// and seeding wider generators such as `Xoshiro256StarStar`.
public struct SplitMix64: RandomNumberGenerator, Sendable, Equatable, Hashable {
    public var state: UInt64

    @inlinable
    public init(seed: UInt64) {
        self.state = seed
    }

    @inlinable
    public mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    @inlinable
    public mutating func nextUInt64() -> UInt64 {
        next()
    }

    @inlinable
    public mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(next() % UInt64(upperBound))
    }

    /// Uniform `Double` in `[0.0, 1.0)` using the top 53 bits.
    @inlinable
    public mutating func nextDouble() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    @inlinable
    public mutating func nextBool() -> Bool {
        (next() & 1) == 1
    }
}

/// Deterministic 256-bit Xoshiro256** PRNG (Blackman & Vigna 2018),
/// seeded via `SplitMix64` so every `UInt64` seed (including `0`) yields a
/// well-distributed non-zero 256-bit state.
public struct Xoshiro256StarStar: RandomNumberGenerator, Sendable, Equatable, Hashable {
    public var s0: UInt64
    public var s1: UInt64
    public var s2: UInt64
    public var s3: UInt64

    @inlinable
    public init(seed: UInt64) {
        var mixer = SplitMix64(seed: seed)
        self.s0 = mixer.next()
        self.s1 = mixer.next()
        self.s2 = mixer.next()
        self.s3 = mixer.next()
    }

    @inlinable
    public init(s0: UInt64, s1: UInt64, s2: UInt64, s3: UInt64) {
        self.s0 = s0
        self.s1 = s1
        self.s2 = s2
        self.s3 = s3
    }

    @inlinable
    public mutating func next() -> UInt64 {
        let result = Self.rotl(s1 &* 5, 7) &* 9
        let t = s1 << 17

        s2 ^= s0
        s3 ^= s1
        s1 ^= s2
        s0 ^= s3

        s2 ^= t
        s3 = Self.rotl(s3, 45)
        return result
    }

    @inlinable
    public mutating func nextUInt64() -> UInt64 {
        next()
    }

    @inlinable
    public mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(next() % UInt64(upperBound))
    }

    /// Uniform `Double` in `[0.0, 1.0)` using the top 53 bits.
    @inlinable
    public mutating func nextDouble() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    @inlinable
    public mutating func nextBool() -> Bool {
        (next() & 1) == 1
    }

    /// Equivalent to `2^128` calls to `next()`, useful for generating
    /// non-overlapping sub-streams in parallel simulations.
    @inlinable
    public mutating func jump() {
        let j0: UInt64 = 0x180e_c6d3_3cfd_0aba
        let j1: UInt64 = 0xd5a6_1266_f0c9_392c
        let j2: UInt64 = 0xa958_2618_e03f_c9aa
        let j3: UInt64 = 0x39ab_dc45_29b1_661c

        var n0: UInt64 = 0
        var n1: UInt64 = 0
        var n2: UInt64 = 0
        var n3: UInt64 = 0

        let jumps = (j0, j1, j2, j3)
        Self.applyJumpWord(jumps.0, rng: &self, n0: &n0, n1: &n1, n2: &n2, n3: &n3)
        Self.applyJumpWord(jumps.1, rng: &self, n0: &n0, n1: &n1, n2: &n2, n3: &n3)
        Self.applyJumpWord(jumps.2, rng: &self, n0: &n0, n1: &n1, n2: &n2, n3: &n3)
        Self.applyJumpWord(jumps.3, rng: &self, n0: &n0, n1: &n1, n2: &n2, n3: &n3)

        s0 = n0
        s1 = n1
        s2 = n2
        s3 = n3
    }

    @inlinable
    static func applyJumpWord(
        _ word: UInt64,
        rng: inout Xoshiro256StarStar,
        n0: inout UInt64,
        n1: inout UInt64,
        n2: inout UInt64,
        n3: inout UInt64
    ) {
        for bit in 0..<64 {
            if (word & (UInt64(1) << bit)) != 0 {
                n0 ^= rng.s0
                n1 ^= rng.s1
                n2 ^= rng.s2
                n3 ^= rng.s3
            }
            _ = rng.next()
        }
    }

    @inlinable
    static func rotl(_ x: UInt64, _ k: Int) -> UInt64 {
        (x << k) | (x >> (64 - k))
    }
}
