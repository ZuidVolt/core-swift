import Testing

@testable import Core

@Suite("PathSpan ASCII fold and case-insensitive equality verification")
struct PathSpanVerificationTests: VerifiedSuite {
    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "VERIF-ASCII-FOLD-01",
                behavior: "foldASCII matches ASCII lowercase specification for all 256 byte values",
                evidenceCount: { evidenceCount() }
            )
        ]
    }

    static func evidenceCount() -> Int {
        256
    }

    @Test("Exhaustive 256-byte proof: foldASCII matches ASCII lowercase specification")
    func testExhaustiveASCIIFold() {
        for val in 0...255 {
            let byte = UInt8(val)
            let folded = foldASCII(byte)
            if byte >= 0x41 && byte <= 0x5A {
                #expect(folded == byte + 32, "Uppercase ASCII byte \(byte) must fold to \(byte + 32)")
            } else {
                #expect(folded == byte, "Non-uppercase ASCII byte \(byte) must remain unchanged")
            }
        }
    }

    @Test("PathSpan case-insensitive equality agrees across arbitrary casing combinations")
    func testCaseInsensitiveEquality() {
        let pairs: [(StaticString, StaticString, Bool)] = [
            ("foo/bar", "FOO/BAR", true),
            ("/usr/local/bin", "/USR/LOCAL/BIN", true),
            ("MixEd/CaSe/Path.txt", "mixed/case/path.TXT", true),
            ("hello_world_123", "HELLO_WORLD_123", true),
            ("different", "DIFFERENZ", false),
            ("short", "longer_path", false),
        ]

        for (p1, p2, expected) in pairs {
            p1.withUTF8Buffer { buf1 in
                p2.withUTF8Buffer { buf2 in
                    let s1 = StringSpan(Span(_unsafeStart: buf1.baseAddress!, count: buf1.count))
                    let s2 = StringSpan(Span(_unsafeStart: buf2.baseAddress!, count: buf2.count))
                    let path1 = PathSpan(s1)
                    let path2 = PathSpan(s2)
                    #expect(path1.equalsFolded(path2) == expected)
                }
            }
        }
    }
}
