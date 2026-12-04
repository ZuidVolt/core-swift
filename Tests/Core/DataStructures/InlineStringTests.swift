import Core
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Testing

@Suite("InlineString Unit Tests")
struct InlineStringUnitTests {

    @Test("Literal initialization and capacity properties")
    func testLiteralAndCapacity() {
        let s: InlineString<32> = "Hello, World!"
        #expect(s.count == 13)
        #expect(s.capacity == 31)
        #expect(s.totalStorageBytes == 32)
        #expect(s.remainingCapacity == 18)
        #expect(!s.isEmpty)
        #expect(!s.isFull)
        #expect(s.toString() == "Hello, World!")
        #expect(s.description == "Hello, World!")
    }

    @Test("Value semantics and copy independence")
    func testValueSemantics() {
        let original: InlineString<16> = "Alpha"
        var copy = original

        "Beta".withStringSpan { span in
            copy.writeString(span)
        }
        #expect(original.toString() == "Alpha")
        #expect(copy.toString() == "AlphaBeta")
    }

    @Test("TextOutputStream string interpolation")
    func testTextOutputStream() {
        var s = InlineString<64>()
        let temp = 24
        let status = 0xAA
        print("Temp: \(temp)C, Status: 0x\(String(status, radix: 16))", to: &s)
        #expect(s.toString() == "Temp: 24C, Status: 0xaa\n")
    }

    @Test("Bounds checking and tryAppend / tryWriteString")
    func testBoundsChecking() {
        var s = InlineString<8>()  // capacity is 7
        let wrote = s.tryWriteString("12345")
        #expect(wrote)
        #expect(s.count == 5)
        #expect(s.remainingCapacity == 2)

        // "678" has length 3, exceeding remainingCapacity of 2
        let fits = s.tryWriteString("678")
        #expect(!fits)
        #expect(s.count == 5)

        // Try single bytes
        let a1 = s.tryAppend(UInt8(ascii: "6"))
        #expect(a1)
        let a2 = s.tryAppend(UInt8(ascii: "7"))
        #expect(a2)
        let full = s.isFull
        #expect(full)
        let a3 = s.tryAppend(UInt8(ascii: "8"))
        #expect(!a3)
    }

    @Test("Byte literals bind to the byte overload, never integer formatting")
    func testByteLiteralDisambiguation() {
        // Regression: append(_ value: Int) / tryAppend(_ value: Int) used to
        // exist alongside the UInt8 overloads, and bare literals (0x2F, 0x20)
        // silently bound to integer formatting ("47", "32"). The Int overloads
        // are removed; this test pins the disambiguation — it fails to compile
        // if a same-name integer overload ever returns.
        var s = InlineString<16>()
        let wroteSpace = s.tryAppend(0x20)
        #expect(wroteSpace)
        #expect(s.count == 1)
        #expect(s[0] == 0x20)
        s.append(0x2F)
        #expect(s.count == 2)
        #expect(s[1] == 0x2F)
        s.withCString { ptr in
            #expect(strcmp(ptr, " /") == 0)
        }
        // Integer formatting remains available under its explicit name.
        var n = InlineString<16>()
        let wroteInt = n.tryAppendFormatted(42)
        #expect(wroteInt)
        n.withCString { ptr in
            #expect(strcmp(ptr, "42") == 0)
        }
    }

    @Test("C-string null-termination interop")
    func testCStringInterop() {
        let s: InlineString<32> = "ZeroCopyCString"
        s.withCString { ptr in
            #expect(strlen(ptr) == 15)
            #expect(strcmp(ptr, "ZeroCopyCString") == 0)
        }
    }

    @Test("Subscripts, popping, and clearing")
    func testSubscriptsAndMutations() {
        var s: InlineString<16> = "abcdef"
        #expect(s[0] == UInt8(ascii: "a"))
        #expect(s[5] == UInt8(ascii: "f"))

        do {
            let slice = s[1..<4]
            #expect(slice.toString() == "bcd")
        }

        let popped = s.popLast()
        #expect(popped == UInt8(ascii: "f"))
        #expect(s.toString() == "abcde")

        s.clear()
        #expect(s.isEmpty)
        #expect(s.count == 0)
        s.withCString { ptr in
            #expect(strlen(ptr) == 0)
        }
    }

    // Release-only WMO miscompile on Xcode 6.4 beta (InlineString span compare reads back wrong; same span-view bucket as NetURLTests failures). Passes on debug. Re-enable after toolchain fix.
    // Debug-only until the toolchain is fixed.
#if DEBUG
    @Test("Equality and comparable conformance")
    func testComparison() {
        let s1: InlineString<16> = "apple"
        let s2: InlineString<16> = "apple"
        let s3: InlineString<16> = "banana"

        #expect(s1 == s2)
        #expect(s1 != s3)
        #expect(s1 < s3)
    }
#endif

    @Test("Integer and hexadecimal formatting ergonomics")
    func testIntegerAndHexFormatting() {
        var s = InlineString<32>()

        s.appendFormatted(42)
        s.append(UInt8(ascii: " "))
        s.appendFormatted(-123)
        s.append(UInt8(ascii: " "))
        s.appendHex(0xDEAD_BEEF, prefix: true, uppercase: true)

        #expect(s.toString() == "42 -123 0XDEADBEEF")

        // Integer formatting uses its explicit name (bare literals always
        // bind to the byte overload — see testByteLiteralDisambiguation).
        var s2 = InlineString<16>()
        s2.writeString("Val:")
        s2.appendFormatted(999)
        #expect(s2.toString() == "Val:999")

        // Capacity bounds rollback on overflow
        var sSmall = InlineString<4>()
        sSmall.writeString("12")
        let overflow = sSmall.tryAppendFormatted(12345)
        #expect(!overflow)
        #expect(sSmall.toString() == "12")
    }
}

@Suite("Freestanding Formatters Unit Tests")
struct StringFormatterUnitTests {

    @Test("formatInt64 edge cases (Int64.min, 0, Int64.max)")
    func testInt64EdgeCases() {
        var s = InlineString<64>()

        s.writeInt(Int64.min)
        #expect(s.toString() == "-9223372036854775808")

        s.clear()
        s.writeInt(0)
        #expect(s.toString() == "0")

        s.clear()
        s.writeInt(Int64.max)
        #expect(s.toString() == "9223372036854775807")
    }

    @Test("formatHex options (prefix, uppercase, lowercase)")
    func testHexOptions() {
        var s = InlineString<32>()

        s.writeHex(0xBEEF, prefix: true, uppercase: true)
        #expect(s.toString() == "0XBEEF")

        s.clear()
        s.writeHex(0xBEEF, prefix: true, uppercase: false)
        #expect(s.toString() == "0xbeef")

        s.clear()
        s.writeHex(0x1234, prefix: false, uppercase: false)
        #expect(s.toString() == "1234")
    }

    @Test("formatRune (Unicode scalars)")
    func testRuneEncoding() {
        var s = InlineString<32>()

        s.writeRune("A".unicodeScalars.first!)  // 1-byte ASCII
        s.writeRune("é".unicodeScalars.first!)  // 2-byte Latin
        s.writeRune("中".unicodeScalars.first!)  // 3-byte CJK
        s.writeRune("🚀".unicodeScalars.first!)  // 4-byte Emoji

        #expect(s.toString() == "Aé中🚀")
    }

    @Test("formatQuotedString escaping")
    func testQuotedStringEscaping() {
        var s = InlineString<64>()
        "hello\n\t\"world\"\\".withStringSpan { span in
            s.writeQuotedString(span)
        }
        #expect(s.toString() == "\"hello\\n\\t\\\"world\\\"\\\\\"")
    }

    @Test("toString preserves interior NUL and repairs invalid UTF-8")
    func testToStringBoundaryBytes() {
        var s = InlineString<16>()
        let okA = s.tryAppend(UInt8(ascii: "a"))
        let okNul = s.tryAppend(0)
        let okB = s.tryAppend(UInt8(ascii: "b"))
        #expect(okA && okNul && okB)
        #expect(s.count == 3)
        #expect(s.toString() == "a\0b")  // count-based: no C-string truncation
        #expect(s.description == "a\0b")
        var bad = InlineString<16>()
        let okBad = bad.tryAppend(0xFF)
        #expect(okBad)
        #expect(bad.toString() == "�")  // fail-soft repair, same as before
    }
}
