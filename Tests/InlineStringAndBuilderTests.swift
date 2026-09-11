import Core
import Darwin
import PropertyBased
import Testing

@Suite("FixedString Unit Tests")
struct FixedStringUnitTests {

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

    @Test("Equality and comparable conformance")
    func testComparison() {
        let s1: InlineString<16> = "apple"
        let s2: InlineString<16> = "apple"
        let s3: InlineString<16> = "banana"

        #expect(s1 == s2)
        #expect(s1 != s3)
        #expect(s1 < s3)
    }

    @Test("Integer and hexadecimal formatting ergonomics")
    func testIntegerAndHexFormatting() {
        var s = InlineString<32>()

        s.appendFormatted(42)
        s.append(UInt8(ascii: " "))
        s.appendFormatted(-123)
        s.append(UInt8(ascii: " "))
        s.appendHex(0xDEAD_BEEF, prefix: true, uppercase: true)

        #expect(s.toString() == "42 -123 0XDEADBEEF")

        // Overload ergonomics: append(Int) and tryAppend(Int)
        var s2 = InlineString<16>()
        s2.writeString("Val:")
        s2.append(999)
        #expect(s2.toString() == "Val:999")

        // Capacity bounds rollback on overflow
        var sSmall = InlineString<4>()
        sSmall.writeString("12")
        let overflow = sSmall.tryAppendFormatted(12345)
        #expect(!overflow)
        #expect(sSmall.toString() == "12")
    }
}

@Suite("StringBuilder Unit Tests")
struct StringBuilderUnitTests {

    @Test("Arena-backed string construction and growth")
    func testBuilderConstruction() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 8)

        builder.writeString("Ginger")
        builder.writeByte(UInt8(ascii: " "))
        builder.writeString("Bill")
        builder.write(" - Odin")

        #expect(builder.count == 18)
        #expect(builder.toString() == "Ginger Bill - Odin")
    }

    @Test("Formatting primitives in StringBuilder")
    func testBuilderFormatters() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeInt(-42)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeUInt(100)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeHex(0xDEAD, prefix: true, uppercase: true)
        builder.writeByte(UInt8(ascii: ","))
        builder.writeBool(true)

        #expect(builder.toString() == "-42,100,0XDEAD,true")
    }

    @Test("C-string null-termination via toNullTerminatedCString")
    func testBuilderCString() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeString("Hello from Arena")
        let countBefore = builder.count

        let cstr = builder.toNullTerminatedCString()
        #expect(builder.count == countBefore)
        #expect(strlen(cstr) == countBefore)
        #expect(strcmp(cstr, "Hello from Arena") == 0)
    }

    @Test("Consuming finish() returns valid buffer")
    func testBuilderFinish() {
        var arena = Arena(capacity: 4096)
        var builder = StringBuilder(in: &arena, initialCapacity: 16)

        builder.writeString("Persistent Arena Payload")
        let buf = builder.finish()

        #expect(buf.count == 24)
        let span = StringSpan(Span(_unsafeElements: buf))
        #expect(span.toString() == "Persistent Arena Payload")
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
}

@Suite("Property-Based Differential Fuzzing")
struct FormatterPropertyTests {

    @Test("Differential fuzzing: formatUInt64 matches String(val, radix: radix) for bases 2..36")
    func testUInt64RadixEquivalence() async {
        let u64Gen = Gen<UInt64>.value(in: 0...UInt64.max)
        let radixGen = Gen.int(in: 2...36)

        await propertyCheck(input: u64Gen, radixGen) { val, radix in
            var s = InlineString<128>()
            s.writeUInt(val, radix: radix, uppercase: false)

            let expected = String(val, radix: radix, uppercase: false)
            let matches = (s.toString() == expected)
            #expect(matches)
        }
    }

    @Test("Differential fuzzing: formatInt64 matches String(val, radix: 10)")
    func testInt64Radix10Equivalence() async {
        let i64Gen = Gen<Int64>.value(in: Int64.min...Int64.max)

        await propertyCheck(input: i64Gen) { val in
            var s = InlineString<128>()
            s.writeInt(val, radix: 10)

            let expected = String(val, radix: 10)
            let matches = (s.toString() == expected)
            #expect(matches)
        }
    }

    @Test("Differential fuzzing: formatHex matches String(val, radix: 16)")
    func testHexEquivalence() async {
        let u64Gen = Gen<UInt64>.value(in: 0...UInt64.max)
        let boolGen = Gen.int(in: 0...1).map { $0 == 1 }

        await propertyCheck(input: u64Gen, boolGen) { val, upper in
            var s = InlineString<64>()
            s.writeHex(val, prefix: false, uppercase: upper)

            let expected = String(val, radix: 16, uppercase: upper)
            let matches = (s.toString() == expected)
            #expect(matches)
        }
    }
}
