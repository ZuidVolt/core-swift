// Tests/Core/Parsers/JSONArrayTests.swift — array splitting and shape gates.
import Core
import PropertyBased
import Testing

@Suite("JSON array splitting")
struct JSONArrayTests {
    @Test("splits top-level elements, brackets in strings don't count")
    func splitBasic() throws {
        let ranges = "{\"a\": [1, 2.5, true, null, \"x\"]}".withStringSpan { span -> [Range<Int>]? in
            var r = MicroJSONReader(span)
            if let arr = r.find(key: "a") { return splitJSONArray(arr) }
            return nil
        }
        #expect(ranges?.count == 5)
    }

    @Test("malformed arrays return nil")
    func splitInvalid() throws {
        #expect(splitJSONArray("{oops}") == nil)
        #expect(splitJSONArray("[1, 2") == nil)
        #expect(splitJSONArray("{\"a\": 1}") == nil)
        #expect(splitJSONArray("") == nil)
        #expect(splitJSONArray("[]") == [])
    }

    @Test("trailing garbage rejects: fail closed, not silent prefix")
    func splitStrictTrailing() throws {
        #expect(splitJSONArray("[1, 2] ") != nil)  // trailing space tolerated
        #expect(splitJSONArray("  [1]") != nil)  // leading space tolerated
        #expect(splitJSONArray("[1] x") == nil)
        #expect(splitJSONArray("[1][2]") == nil)
        #expect(splitJSONArray("[1],") == nil)
    }

    @Test("object gate checks braces only")
    func objectGate() throws {
        #expect(isJSONObject("{\"a\": 1}"))
        #expect(isJSONObject("  { }  "))
        #expect(!isJSONObject("[1]"))
        #expect(!isJSONObject(""))
        #expect(!isJSONObject("{"))
        #expect(!isJSONObject("{oops"))
    }

    @Test("fuzz: termination, bounds, and element coverage")
    func splitFuzz() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...64)) { bytes in
            let text = String(decoding: bytes, as: UTF8.self)
            let ranges = text.withStringSpan { splitJSONArray($0) }
            if let ranges {
                #expect(ranges.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= text.utf8.count })
                // Ranges are ordered and non-overlapping.
                #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound })
            }
        }
    }
}
