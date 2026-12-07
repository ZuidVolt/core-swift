import Core
import Testing

@Suite("PRNG (SplitMix64 & Xoshiro256StarStar)")
struct PRNGTests {
    @Test("SplitMix64 matches reference sequence and replays deterministically")
    func splitMix64Determinism() {
        var a = SplitMix64(seed: 0)
        var b = SplitMix64(seed: 0)
        // Reference first output for SplitMix64(seed: 0)
        let first = a.next()
        #expect(first == 0xe220_a839_7b1d_cdaf)
        #expect(b.next() == first)
        for _ in 0..<100 {
            #expect(a.next() == b.next())
        }
        #expect(a == b)
    }

    @Test("Xoshiro256StarStar handles seed 0, replays identically, and jumps cleanly")
    func xoshiro256DeterminismAndJump() {
        var a = Xoshiro256StarStar(seed: 0)
        var b = Xoshiro256StarStar(seed: 0)
        #expect((a.s0 | a.s1 | a.s2 | a.s3) != 0)
        for _ in 0..<100 {
            #expect(a.next() == b.next())
        }

        var jumped = Xoshiro256StarStar(seed: 42)
        var base = Xoshiro256StarStar(seed: 42)
        jumped.jump()
        #expect(jumped != base)
        #expect(jumped.next() != base.next())
    }

    @Test("Both PRNGs conform to Swift RandomNumberGenerator and produce bounded doubles/ints")
    func stdlibRandomNumberGeneratorConformance() {
        var sm = SplitMix64(seed: 12345)
        var xo = Xoshiro256StarStar(seed: 12345)

        let shuffledA = [1, 2, 3, 4, 5, 6, 7, 8].shuffled(using: &sm)
        var sm2 = SplitMix64(seed: 12345)
        let shuffledB = [1, 2, 3, 4, 5, 6, 7, 8].shuffled(using: &sm2)
        #expect(shuffledA == shuffledB)

        for _ in 0..<64 {
            let d1 = sm.nextDouble()
            let d2 = xo.nextDouble()
            #expect(d1 >= 0.0 && d1 < 1.0)
            #expect(d2 >= 0.0 && d2 < 1.0)
            let i1 = sm.nextInt(upperBound: 10)
            let i2 = xo.nextInt(upperBound: 10)
            #expect(i1 >= 0 && i1 < 10)
            #expect(i2 >= 0 && i2 < 10)
        }
    }
}
