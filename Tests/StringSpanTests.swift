import Core
import PropertyBased
import Testing

@Suite("StringSpan Unit & Slice Tests")
struct StringSpanUnitTests {

    @Test("Empty StringSpan properties")
    func testEmpty() {
        let empty = StringSpan()
        #expect(empty.count == 0)
        let isEmpty = empty.isEmpty
        #expect(isEmpty)
        let isASCII = empty.isASCII
        #expect(isASCII)
        let containsA = empty.contains(65)
        #expect(!containsA)
        let firstA = empty.firstIndex(of: 65)
        #expect(firstA == nil)
    }

    @Test("Basic slicing, prefix, and suffix extraction")
    func testSlicing() {
        "Hello, World!".withStringSpan { span in
            #expect(span.count == 13)
            let isEmpty = span.isEmpty
            #expect(!isEmpty)
            let isASCII = span.isASCII
            #expect(isASCII)

            let p = span.prefix(5)
            #expect(p.count == 5)
            #expect(p.toString() == "Hello")

            let s = span.suffix(6)
            #expect(s.count == 6)
            #expect(s.toString() == "World!")

            let sub = span[7..<12]
            #expect(sub.count == 5)
            #expect(sub.toString() == "World")

            let d1 = span.dropFirst(7)
            #expect(d1.toString() == "World!")

            let d2 = span.dropLast(7)
            #expect(d2.toString() == "Hello,")
        }
    }

    @Test("C++ std::string_view style in-place cursor modification")
    func testInPlaceModifiers() {
        "  [INFO] Payload".withStringSpan { span in
            var cursor = span
            cursor.removePrefix(2)
            #expect(cursor.toString() == "[INFO] Payload")

            cursor.removeSuffix(8)
            #expect(cursor.toString() == "[INFO]")

            cursor.removePrefix(1)
            cursor.removeSuffix(1)
            #expect(cursor.toString() == "INFO")
        }
    }

    @Test("Prefix, suffix, and substring presence checking")
    func testPrefixSuffixAndContains() {
        "https://example.com/api/v1".withStringSpan { span in
            "https://".withStringSpan { p in
                let hasP = span.hasPrefix(p)
                #expect(hasP)
            }
            "http://".withStringSpan { p in
                let hasP = span.hasPrefix(p)
                #expect(!hasP)
            }

            "/api/v1".withStringSpan { s in
                let hasS = span.hasSuffix(s)
                #expect(hasS)
            }
            "/api/v2".withStringSpan { s in
                let hasS = span.hasSuffix(s)
                #expect(!hasS)
            }

            "example".withStringSpan { needle in
                let containsNeedle = span.contains(needle)
                #expect(containsNeedle)
                let idx = span.firstIndex(of: needle)
                #expect(idx == 8)
            }

            "missing".withStringSpan { needle in
                let containsMissing = span.contains(needle)
                #expect(!containsMissing)
                let idx = span.firstIndex(of: needle)
                #expect(idx == nil)
            }

            let hasColon = span.contains(UInt8(ascii: ":"))
            #expect(hasColon)
            let colonIdx = span.firstIndex(of: UInt8(ascii: ":"))
            #expect(colonIdx == 5)
            let hasQuestion = span.contains(UInt8(ascii: "?"))
            #expect(!hasQuestion)
        }
    }

    @Test("ASCII validation via SIMD word checks")
    func testASCIIValidation() {
        "Pure ASCII 1234567890 !@#$%^&*()".withStringSpan { span in
            let isASCII = span.isASCII
            #expect(isASCII)
        }

        // UTF-8 with non-ASCII bytes: "Café" has 0xC3 0xA9
        "Café".withStringSpan { span in
            let isASCII = span.isASCII
            #expect(!isASCII)
        }
    }

    @Test("Whitespace and custom character set trimming")
    func testTrimming() {
        " \t\r\n  Clean text \n\t ".withStringSpan { span in
            let trimmed = span.trimWhitespace()
            #expect(trimmed.toString() == "Clean text")
        }

        "---important---".withStringSpan { span in
            "-".withStringSpan { dash in
                let trimmed = span.trim(charactersIn: dash)
                #expect(trimmed.toString() == "important")
            }
        }

        "GET /index.html".withStringSpan { span in
            "GET ".withStringSpan { get in
                let stripped = span.trimPrefix(get)
                #expect(stripped.toString() == "/index.html")
            }
        }

        "image.png".withStringSpan { png in
            ".png".withStringSpan { ext in
                let stripped = png.trimSuffix(ext)
                #expect(stripped.toString() == "image")
            }
        }
    }

    @Test("Zig-style split preserves empty fields")
    func testZigSplit() {
        "a,,b,c,".withStringSpan { span in
            var parts: [String] = []
            span.forEachSplit(separator: UInt8(ascii: ",")) { chunk in
                parts.append(chunk.toString())
            }
            #expect(parts.count == 5)
            #expect(parts == ["a", "", "b", "c", ""])
        }

        "".withStringSpan { span in
            var parts: [String] = []
            span.forEachSplit(separator: UInt8(ascii: ",")) { chunk in
                parts.append(chunk.toString())
            }
            #expect(parts.count == 1)
            #expect(parts == [""])
        }
    }

    @Test("Zig-style tokenize skips consecutive delimiters")
    func testZigTokenize() {
        "   hello \t\t world \n from   core-swift   ".withStringSpan { span in
            var tokens: [String] = []
            " \t\n".withStringSpan { delims in
                span.forEachToken(delimiters: delims) { token in
                    tokens.append(token.toString())
                }
            }
            #expect(tokens == ["hello", "world", "from", "core-swift"])
        }
    }

    @Test("Equality and lexicographical comparison")
    func testEqualityAndComparison() {
        "apple".withStringSpan { s1 in
            "apple".withStringSpan { s2 in
                "banana".withStringSpan { s3 in
                    "app".withStringSpan { s4 in
                        let eq = (s1 == s2)
                        let neq = (s1 != s3)
                        let lt1 = (s1 < s3)
                        let gt1 = (s3 > s1)
                        let lt2 = (s4 < s1)

                        #expect(eq)
                        #expect(neq)
                        #expect(lt1)
                        #expect(gt1)
                        #expect(lt2)
                    }
                }
            }
        }
    }

    @Test("InlineVector<UInt8, N> to StringSpan bridge")
    func testInlineVectorBridge() {
        var iv = InlineList<UInt8, 16>()
        iv.append(UInt8(ascii: "C"))
        iv.append(UInt8(ascii: "o"))
        iv.append(UInt8(ascii: "r"))
        iv.append(UInt8(ascii: "e"))

        let span = iv.asSpan().asStringSpan()
        #expect(span.count == 4)
        #expect(span.toString() == "Core")

        iv.withStringSpan { scoped in
            #expect(scoped.count == 4)
            #expect(scoped.toString() == "Core")
        }
    }

    @Test("FixedArray<UInt8> to StringSpan bridge")
    func testFixedArrayBridge() {
        var fa = FixedArray<UInt8>(capacity: 16)
        fa.append(UInt8(ascii: "C"))
        fa.append(UInt8(ascii: "o"))
        fa.append(UInt8(ascii: "r"))
        fa.append(UInt8(ascii: "e"))

        fa.withStringSpan { scoped in
            #expect(scoped.count == 4)
            #expect(scoped.toString() == "Core")
        }
    }

    @Test("StaticString to StringSpan bridge")
    func testStaticStringBridge() {
        let msg: StaticString = "freestanding systems"
        msg.withStringSpan { span in
            #expect(span.count == 20)
            let prefix12 = span.prefix(12)
            let hasP = span.hasPrefix(prefix12)
            #expect(hasP)
        }
    }
}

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

/// Intentionally clobbers stack frames by allocating and writing 2KB of canary poison bytes.
@inline(never)
func scrambleStack() {
    var poison = InlineArray<2048, UInt8>(repeating: 0xDE)
    withUnsafeMutableBytes(of: &poison) { buf in
        buf[0] ^= 0x55
        buf[2047] ^= 0xAA
    }
}

@Suite("Stack Canary & Lifetime Soundness Tests")
struct StackCanaryTests {

    @Test("Span over InlineVector remains uncorrupted across stack frame scrambling")
    func testInlineVectorStackCanary() {
        var array = InlineList<UInt8, 16>()
        array.append(UInt8(ascii: "C"))
        array.append(UInt8(ascii: "o"))
        array.append(UInt8(ascii: "r"))
        array.append(UInt8(ascii: "e"))

        array.withStringSpan { span in
            scrambleStack()

            let count = span.count
            #expect(count == 4, "Span count corrupted by stack churn")
            let b0 = span[0]
            let b1 = span[1]
            let b2 = span[2]
            let b3 = span[3]
            #expect(
                b0 == UInt8(ascii: "C") && b1 == UInt8(ascii: "o") && b2 == UInt8(ascii: "r")
                    && b3 == UInt8(ascii: "e"),
                "Dangling stack reference! Span bytes were corrupted by stack frame reuse."
            )
            let s = span.toString()
            #expect(s == "Core")
        }
    }

    @Test("Span over FixedString remains uncorrupted across stack frame scrambling")
    func testFixedStringStackCanary() {
        let str = InlineString<32>("Telemetry_OK")
        str.withStringSpan { span in
            scrambleStack()
            let s = span.toString()
            #expect(
                s == "Telemetry_OK",
                "Dangling stack reference! FixedString memory was corrupted by stack frame reuse."
            )
        }

        let s1 = str.toString()
        #expect(s1 == "Telemetry_OK")
        scrambleStack()
        let s2 = str.toString()
        #expect(s2 == "Telemetry_OK")
    }

    @Test("Pointer memory stability: Span reads true container elements across stack scramble")
    func testPointerMemoryStability() {
        var array = InlineList<UInt8, 8>()
        array.append(10)
        array.append(20)

        array.withSpan { span in
            scrambleStack()
            let count = span.count
            #expect(count == 2)
            let v0 = span[0]
            let v1 = span[1]
            #expect(v0 == 10 && v1 == 20)
        }
    }
}
