import Core
import Testing

@Suite("Entropy, UUID, SHA-256, and BLAKE2s-256")
struct EntropyAndHashingTests {
    // MARK: - SHA-256 (NIST FIPS 180-4)

    @Test("SHA-256 NIST FIPS 180-4 test vectors")
    func sha256TestVectors() {
        #expect(
            SHA256.hash("").toHex()
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        #expect(
            SHA256.hash("abc").toHex()
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        #expect(
            SHA256.hash("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq").toHex()
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }

    @Test("SHA-256 streaming matches one-shot across arbitrary chunk boundaries")
    func sha256Streaming() {
        let data = Array(repeating: UInt8(0x61), count: 1000)  // 1000 x 'a'
        let expected = SHA256.hash(data)

        for chunkSize in [1, 7, 13, 63, 64, 65, 128] {
            var hasher = SHA256.Hasher()
            var i = 0
            while i < data.count {
                let end = min(i + chunkSize, data.count)
                let slice = Array(data[i..<end])
                slice.withByteSpan { hasher.update($0) }
                i = end
            }
            #expect(hasher.finalize() == expected)
        }
    }

    // MARK: - BLAKE2s-256 (RFC 7693)

    @Test("BLAKE2s-256 RFC 7693 test vectors")
    func blake2sTestVectors() {
        // RFC 7693 Appendix A: empty string
        #expect(
            BLAKE2s.hash("").toHex()
                == "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9"
        )
        // RFC 7693 Appendix A: "abc"
        #expect(
            BLAKE2s.hash("abc").toHex()
                == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982"
        )
    }

    @Test("BLAKE2s-256 streaming matches one-shot across exact 64-byte block boundaries")
    func blake2sStreaming() {
        // Test 64, 65, 128, 129 bytes specifically (BLAKE2s final-block flag edge cases!)
        for totalLen in [63, 64, 65, 128, 129, 500] {
            let data = (0..<totalLen).map { UInt8($0 & 0xFF) }
            let expected = BLAKE2s.hash(data)

            for chunkSize in [1, 17, 64, 65] {
                var hasher = BLAKE2s.Hasher()
                var i = 0
                while i < data.count {
                    let end = min(i + chunkSize, data.count)
                    let slice = Array(data[i..<end])
                    slice.withByteSpan { hasher.update($0) }
                    i = end
                }
                #expect(hasher.finalize() == expected)
            }
        }
    }

    // MARK: - EntropyBackend & UUID (v4 & v7)

    @Test("Host EntropyBackend produces non-zero random bytes and valid UUID.v4 / v7")
    func hostEntropyAndUUID() throws {
        let u1 = try UUID.v4()
        let u2 = try UUID.v4()
        #expect(u1 != u2)
        #expect(u1.version == 4)
        #expect((u1.low >> 62) == 0b10)

        let v7a = try UUID.v7(unixMilliseconds: 1_700_000_000_000)
        let v7b = try UUID.v7(unixMilliseconds: 1_700_000_000_001)
        #expect(v7a.version == 7)
        #expect(v7a.v7UnixMilliseconds == 1_700_000_000_000)
        #expect(v7a < v7b)

        // Format and parse round-trip
        let str = u1.description
        #expect(str.count == 36)
        #expect(UUID(str) == u1)
        #expect(UUID("not-a-uuid") == nil)
    }

    @Test("DeterministicSource + Entropy.Backend.with produces bit-identical UUIDs for DST")
    func deterministicEntropyDST() throws {
        let srcA = Entropy.DeterministicSource(seed: 0xDEAD_BEEF_CAFE_BABE)
        let srcB = Entropy.DeterministicSource(seed: 0xDEAD_BEEF_CAFE_BABE)

        let seqA = try Entropy.Backend.with(srcA.makeBackend()) {
            (try UUID.v4(), try UUID.v4(), try UUID.v7(unixMilliseconds: 42_000))
        }
        let seqB = try Entropy.Backend.with(srcB.makeBackend()) {
            (try UUID.v4(), try UUID.v4(), try UUID.v7(unixMilliseconds: 42_000))
        }
        #expect(seqA.0 == seqB.0)
        #expect(seqA.1 == seqB.1)
        #expect(seqA.2 == seqB.2)
    }

    @Test("Entropy.withSeed + Entropy.Generator makes stdlib random deterministic")
    func entropyGeneratorDeterministic() {
        let a: [Int] = Entropy.withSeed(12345) {
            var g = Entropy.Generator()
            return (0..<8).map { _ in Int.random(in: 0..<1000, using: &g) }
        }
        let b: [Int] = Entropy.withSeed(12345) {
            var g = Entropy.Generator()
            return (0..<8).map { _ in Int.random(in: 0..<1000, using: &g) }
        }
        #expect(a == b)
    }

    // MARK: - Squares Counter-Based PRNG

    @Test("Squares CBPRNG O(1) random access matches sequential next() and 2D stream coordinates")
    func squaresCBPRNG() {
        var rng = Squares(seed: 0x1234_5678_9ABC_DEF0)
        for i: UInt64 in 0..<64 {
            let expected = rng.at(i)
            #expect(rng.next() == expected)
        }
        // 2D stream coordinate is independent of call order
        #expect(rng.at(stream: 7, index: 42) == rng.at(stream: 7, index: 42))
        #expect(rng.at(stream: 7, index: 42) != rng.at(stream: 8, index: 42))
    }

    // MARK: - Ascon-Hash256 (NIST SP 800-232)

    @Test("Ascon-Hash256 NIST SP 800-232 test vectors and streaming parity")
    func asconHash256VectorsAndStreaming() {
        // NIST SP 800-232 official empty-message vector:
        #expect(
            AsconHash256.hash("").toHex()
                == "0b3be5850f2f6b98caf29f8fdea89b64a1fa70aa249b8f839bd53baa304d92b2"
        )
        let abc = AsconHash256.hash("abc")
        #expect(abc != AsconHash256.hash(""))

        // Streaming across arbitrary chunk sizes matches one-shot
        let data = (0..<137).map { UInt8($0 & 0xFF) }
        let expected = AsconHash256.hash(data)
        for chunkSize in [1, 3, 7, 8, 9, 32] {
            var hasher = AsconHash256.Hasher()
            var i = 0
            while i < data.count {
                let end = min(i + chunkSize, data.count)
                Array(data[i..<end]).withByteSpan { hasher.update($0) }
                i = end
            }
            #expect(hasher.finalize() == expected)
        }
    }

    // MARK: - rapidhash

    @Test("RapidHash covers all length regimes and seed sensitivity")
    func rapidHashTest() {
        let lengths = [0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 32, 33, 48, 49, 100, 1024]
        var seen: [UInt64] = []
        for len in lengths {
            let data = (0..<len).map { UInt8(($0 * 37 + 11) & 0xFF) }
            let h0 = RapidHash.hash(data, seed: 0)
            let h1 = RapidHash.hash(data, seed: 1)
            #expect(h0 != h1)
            #expect(!seen.contains(h0))
            seen.append(h0)
        }
    }

    // MARK: - HMAC-SHA256 (RFC 4231) & Constant-Time Equality

    @Test("HMAC-SHA256 RFC 4231 test vectors and Digest256.constantTimeEquals")
    func hmacSha256AndConstantTimeEquals() {
        // RFC 4231 Test Case 1: key = 20 x 0x0b, data = "Hi There"
        let key1 = Array(repeating: UInt8(0x0b), count: 20)
        let msg1 = Array("Hi There".utf8)
        let mac1 = HMAC.sha256(key: key1, message: msg1)
        #expect(
            mac1.toHex()
                == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        )

        // RFC 4231 Test Case 2: key = "Jefe", data = "what do ya want for nothing?"
        let mac2 = HMAC.sha256(key: "Jefe", message: "what do ya want for nothing?")
        #expect(
            mac2.toHex()
                == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
        )

        // RFC 4231 Test Case 6 (long key > 64 bytes): key = 131 x 0xaa
        let key6 = Array(repeating: UInt8(0xaa), count: 131)
        let msg6 = Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)
        let mac6 = HMAC.sha256(key: key6, message: msg6)
        #expect(
            mac6.toHex()
                == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
        )

        #expect(mac1.constantTimeEquals(mac1))
        #expect(!mac1.constantTimeEquals(mac2))
    }
}
