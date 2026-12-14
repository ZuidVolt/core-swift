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
}
