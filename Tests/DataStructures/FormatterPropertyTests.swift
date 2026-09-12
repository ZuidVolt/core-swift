import Core
import PropertyBased
import Testing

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
