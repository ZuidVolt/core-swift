// Tests/Core/DataStructures/CodecTests.swift

import Core
import Testing

@Suite("Base64, Hex, and ASCII codecs")
struct CodecTests {
    // MARK: - Base64

    @Test("Base64 RFC 4648 §10 test vectors")
    func base64Vectors() throws {
        let vectors: [(String, String)] = [
            ("", ""),
            ("f", "Zg=="),
            ("fo", "Zm8="),
            ("foo", "Zm9v"),
            ("foob", "Zm9vYg=="),
            ("fooba", "Zm9vYmE="),
            ("foobar", "Zm9vYmFy"),
        ]
        for (plain, encoded) in vectors {
            let bytes = Array(plain.utf8)
            #expect(Base64.encode(bytes) == encoded)
            let decoded = try Base64.decode(encoded)
            #expect(decoded == bytes)
        }
    }

    @Test("Base64 URL-safe alphabet and padding policies")
    func base64UrlSafeAndPadding() throws {
        let raw: [UInt8] = [0xFB, 0xFF, 0xBF, 0xFE]
        let std = Base64.encode(raw, alphabet: .standard, padding: .required)
        let url = Base64.encode(raw, alphabet: .urlSafe, padding: .omitted)
        #expect(std == "+/+//g==")
        #expect(url == "-_-__g")
        #expect(try Base64.decode(url, alphabet: .urlSafe, padding: .omitted) == raw)
        #expect(try Base64.decode(url, alphabet: .urlSafe, padding: .optional) == raw)
        #expect(try Base64.decode(std, alphabet: .standard, padding: .optional) == raw)
        #expect(throws: Base64.DecodeError.invalidPadding) {
            _ = try Base64.decode(std, alphabet: .standard, padding: .omitted)
        }
    }

    @Test("Base64 rejects non-canonical trailing bits and malformed input")
    func base64StrictRejection() {
        // "Zh==" has non-zero trailing bits in the 2nd sextet (canonical is "Zg==")
        #expect(throws: Base64.DecodeError.nonCanonicalTrailingBits) {
            _ = try Base64.decode("Zh==")
        }
        #expect(throws: Base64.DecodeError.invalidLength) {
            _ = try Base64.decode("Zg")
        }
        #expect(throws: Base64.DecodeError.invalidByte(offset: 1)) {
            _ = try Base64.decode("Z!==")
        }
        #expect(throws: Base64.DecodeError.invalidByte(offset: 0)) {
            _ = try Base64.decode("====")
        }
    }

    // MARK: - Hex

    @Test("Hex encode/decode round-trip and error cases")
    func hexRoundTripAndErrors() throws {
        let raw: [UInt8] = [0x00, 0x0F, 0x10, 0xAB, 0xCD, 0xEF, 0xFF]
        let lower = raw.withByteSpan { $0.toHex() }
        #expect(lower == "000f10abcdefff")
        #expect(try Hex.decode(lower) == raw)
        #expect(try Hex.decode("000F10ABCDEFFF") == raw)

        #expect(throws: Hex.DecodeError.oddLength) {
            _ = try Hex.decode("abc")
        }
        #expect(throws: Hex.DecodeError.invalidDigit(offset: 2)) {
            _ = try Hex.decode("abgz")
        }
    }

    @Test("Hex.parse and Hex.formatFixed")
    func hexParseAndFormatFixed() {
        let parsed: UInt32? = Array("deadBEEF".utf8).withByteSpan { Hex.parse($0) }
        #expect(parsed == 0xDEAD_BEEF)

        let padded: UInt32? = Array("0000000000ab".utf8).withByteSpan { Hex.parse($0) }
        #expect(padded == 0xAB)

        let overflow: UInt32? = Array("100000000".utf8).withByteSpan { Hex.parse($0) }
        #expect(overflow == nil)

        var out: [UInt8] = []
        Hex.formatFixed(UInt32(0xAB)) { out.append($0) }
        #expect(String(decoding: out, as: UTF8.self) == "000000ab")
    }

    // MARK: - ASCII

    @Test("asciiUpper mirrors asciiLower and preserves non-ASCII UTF-8")
    func asciiUpperTest() {
        #expect(asciiUpper("café magnet: 123!") == "CAFé MAGNET: 123!")
        #expect(asciiLower(asciiUpper("Hello_World")) == "hello_world")
    }

    // MARK: - IO.Error

    @Test("IO.Error.crossDevice and static description")
    func ioErrorCrossDeviceAndDescription() {
        let err = IO.Error.fromErrno(18)
        #expect(err == .crossDevice)
        #expect(err.description == "Cross-device link")
        #expect(IO.Error.other(999).description == "I/O error (999)")
    }
}
