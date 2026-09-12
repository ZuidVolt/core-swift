// Tests/DataStructures/StringSpanPropertyTests.swift
import Core
import PropertyBased
import Testing

@Suite("StringSpan Property-Based Tests")
struct StringSpanPropertyTests {

    @Test("Prefix and dropFirst identity property: span == prefix(k) + dropFirst(k)")
    func testPrefixDropIdentity() async {
        let textGen = Gen.ascii.string(of: 1...50)
        await propertyCheck(input: textGen) { text in
            text.withStringSpan { span in
                for k in 0...span.count {
                    let p = span.prefix(k)
                    let d = span.dropFirst(k)
                    #expect(p.count == k)
                    #expect(d.count == span.count - k)
                    #expect(p.count + d.count == span.count)

                    let roundtrip = p.toString() + d.toString()
                    #expect(roundtrip == text)
                }
            }
        }
    }

    @Test("SIMD byte find equivalence to scalar linear search")
    func testSIMDFindEquivalence() async {
        let bytesGen = Gen<UInt8>.value(in: 0...255).array(of: 1...128)
        let targetGen = Gen<UInt8>.value(in: 0...255)

        await propertyCheck(input: bytesGen, targetGen) { bytes, target in
            bytes.withUnsafeBufferPointer { buf in
                let span = StringSpan(Span(_unsafeElements: buf))
                let simdIdx = span.firstIndex(of: target)
                let scalarIdx = bytes.firstIndex(of: target)
                #expect(simdIdx == scalarIdx)
            }
        }
    }

    @Test("Zig split roundtrip property: joining tokens reproduces original string")
    func testSplitJoinRoundtrip() async {
        let textGen = Gen.ascii.string(of: 1...40)
        await propertyCheck(input: textGen) { text in
            text.withStringSpan { span in
                var chunks: [String] = []
                let sep = UInt8(ascii: ",")
                span.forEachSplit(separator: sep) { chunk in
                    chunks.append(chunk.toString())
                }
                let joined = chunks.joined(separator: ",")
                #expect(joined == text)
            }
        }
    }

    @Test("Substring find property: found index strictly matches hasPrefix")
    func testSubstringFindProperty() async {
        let textGen = Gen.ascii.string(of: 10...50)
        await propertyCheck(input: textGen) { text in
            text.withStringSpan { span in
                if span.count >= 6 {
                    let sub = span[2..<6]
                    if let foundIdx = span.firstIndex(of: sub) {
                        let candidate = span.dropFirst(foundIdx)
                        let hasPrefix = candidate.hasPrefix(sub)
                        #expect(hasPrefix)
                    } else {
                        let failure = false
                        #expect(failure, "Substring must be found in parent span")
                    }
                }
            }
        }
    }
}
