import Core
import PropertyBased
import Testing

@Suite("Micro SIMD JSON Reader Tests")
struct MicroJSONReaderTests {

    @Test("Direct field extraction via StringSpan.jsonFind")
    func testDirectKeyLookup() {
        let jsonStr = "  { \"status\": \"online\", \"temp\": 25, \"active\": true, \"humidity\": 60.5 } "
        jsonStr.withStringSpan { span in
            let status = span.jsonFind("status")
            let hasStatus = (status != nil)
            #expect(hasStatus)
            if let s = status {
                #expect(s.jsonUnquote().toString() == "online")
            }

            let temp = span.jsonFind("temp")?.toInt()
            #expect(temp == 25)

            let active = span.jsonFind("active")?.toBool()
            #expect(active == true)

            let humidity = span.jsonFind("humidity")?.toDouble()
            let hasHumidity = (humidity != nil)
            #expect(hasHumidity)
            if let h = humidity {
                #expect(abs(h - 60.5) < 0.001)
            }

            let missing = span.jsonFind("nonexistent")
            let isMissing = (missing == nil)
            #expect(isMissing)
        }
    }

    @Test("Streaming iteration with MicroJSONReader")
    func testStreamingIteration() {
        let jsonStr = "{\"id\": 101, \"name\": \"Pico2W\", \"baud\": 115200}"
        jsonStr.withStringSpan { span in
            var reader = MicroJSONReader(span)
            var keys: [String] = []
            var values: [String] = []

            while let field = reader.nextField() {
                keys.append(field.key.toString())
                values.append(field.value.toString())
            }

            #expect(keys == ["id", "name", "baud"])
            #expect(values == ["101", "\"Pico2W\"", "115200"])
        }
    }

    @Test("Nested JSON object extraction")
    func testNestedObjects() {
        let jsonStr = """
            {
                "device": {
                    "uuid": "A1-B2-C3",
                    "firmware": 42
                },
                "metrics": [1, 2, 3],
                "ready": true
            }
            """
        jsonStr.withStringSpan { span in
            let device = span.jsonFind("device")
            let hasDevice = (device != nil)
            #expect(hasDevice)
            #expect(device?.jsonType == .object)

            if let dev = device {
                if let uuidSpan = dev.jsonFind("uuid") {
                    let unquoted = uuidSpan.jsonUnquote()
                    #expect(unquoted.toString() == "A1-B2-C3")
                }

                let fw = dev.jsonFind("firmware")?.toInt()
                #expect(fw == 42)
            }

            let metrics = span.jsonFind("metrics")
            let hasMetrics = (metrics != nil)
            #expect(hasMetrics)
            #expect(metrics?.jsonType == .array)

            let ready = span.jsonFind("ready")?.toBool()
            #expect(ready == true)
        }
    }

    @Test("SIMD 16-byte boundary chunk alignment tests")
    func testSIMDBoundaries() {
        for padLen in [0, 1, 7, 8, 15, 16, 17, 31, 32, 33, 48, 64] {
            let padding = String(repeating: " ", count: padLen)
            let json = "\(padding){\"key\":\(padding)\"val\"}"
            json.withStringSpan { span in
                if let val = span.jsonFind("key") {
                    #expect(val.jsonUnquote().toString() == "val")
                } else {
                    Issue.record("Expected key to be found")
                }
            }
        }
    }

    @Test("RFC 8259 number parsing semantics and overflow protection")
    func testNumberParsing() {
        "0".withStringSpan { #expect($0.toInt() == 0) }
        "42".withStringSpan { #expect($0.toInt() == 42) }
        "-1024".withStringSpan { #expect($0.toInt() == -1024) }
        "9223372036854775807".withStringSpan { #expect($0.toInt64() == Int64.max) }
        "-9223372036854775808".withStringSpan { #expect($0.toInt64() == Int64.min) }
        "0".withStringSpan { #expect($0.toUInt64() == 0) }
        "42".withStringSpan { #expect($0.toUInt64() == 42) }
        "18446744073709551615".withStringSpan { #expect($0.toUInt64() == UInt64.max) }
        "18446744073709551616".withStringSpan { #expect($0.toUInt64() == nil) }
        "-1".withStringSpan { #expect($0.toUInt64() == nil) }
        "".withStringSpan { #expect($0.toUInt64() == nil) }

        // Floating point
        "3.1415".withStringSpan {
            if let d = $0.toDouble() {
                #expect(abs(d - 3.1415) < 0.0001)
            } else {
                Issue.record("Expected 3.1415 to parse as double")
            }
        }
        "-0.05".withStringSpan {
            if let d = $0.toDouble() {
                #expect(abs(d - (-0.05)) < 0.001)
            } else {
                Issue.record("Expected -0.05 to parse as double")
            }
        }
        "1e3".withStringSpan {
            if let d = $0.toDouble() {
                #expect(abs(d - 1000.0) < 0.01)
            } else {
                Issue.record("Expected 1e3 to parse as double")
            }
        }

        // Invalid numbers according to RFC 8259
        "012".withStringSpan { #expect($0.toInt() == nil) }
        "+5".withStringSpan { #expect($0.toInt() == nil) }
        "-".withStringSpan { #expect($0.toInt() == nil) }
        ".".withStringSpan { #expect($0.toDouble() == nil) }
        "abc".withStringSpan { #expect($0.toInt() == nil) }

        // Truncated exponents: length-delimited slices ending in e/E/e+/e-
        // (ASan heap-buffer-overflow regression, core_json.cpp exponent sign read).
        "123e".withStringSpan { #expect($0.toDouble() == nil) }
        "123E".withStringSpan { #expect($0.toDouble() == nil) }
        "1.5e".withStringSpan { #expect($0.toDouble() == nil) }
        "0e+".withStringSpan { #expect($0.toDouble() == nil) }
        "7e-".withStringSpan { #expect($0.toDouble() == nil) }
        // Well-formed exponents still parse.
        "1e+3".withStringSpan { #expect($0.toDouble() == 1000.0) }
        "1e-3".withStringSpan {
            if let d = $0.toDouble() {
                #expect(abs(d - 0.001) < 0.00001)
            } else {
                Issue.record("Expected 1e-3 to parse as double")
            }
        }
    }

    @Test("Value type classification")
    func testTypeClassification() {
        "  { }".withStringSpan { #expect($0.jsonType == .object) }
        "  [ ]".withStringSpan { #expect($0.jsonType == .array) }
        "  \"hi\"".withStringSpan { #expect($0.jsonType == .string) }
        "  123".withStringSpan { #expect($0.jsonType == .number) }
        "  -45".withStringSpan { #expect($0.jsonType == .number) }
        "  true".withStringSpan { #expect($0.jsonType == .boolean) }
        "  false".withStringSpan { #expect($0.jsonType == .boolean) }
        "  null".withStringSpan { #expect($0.jsonType == .null) }
        "  ".withStringSpan { #expect($0.jsonType == .invalid) }
    }

    @Test("Malformed JSON resilience (fuzz defenses)")
    func testMalformedJSON() {
        // Trailing escape without target char
        "{\"key\": \"val\\".withStringSpan { span in
            let res = (span.jsonFind("key") == nil)
            #expect(res)
        }

        // Unclosed quotes
        "{\"key\": \"val".withStringSpan { span in
            let res = (span.jsonFind("key") == nil)
            #expect(res)
        }

        // Missing colon
        "{\"key\" \"val\"}".withStringSpan { span in
            let res = (span.jsonFind("key") == nil)
            #expect(res)
        }

        // Mismatched brackets
        "{\"key\": [1, 2}".withStringSpan { span in
            let res = (span.jsonFind("key") == nil)
            #expect(res)
        }

        // Empty document
        "".withStringSpan { span in
            let res = (span.jsonFind("key") == nil)
            #expect(res)
        }
    }

    @Test("Quoted string unquoting")
    func testUnquote() {
        "\"hello world\"".withStringSpan { span in
            #expect(span.jsonUnquote().toString() == "hello world")
        }
        "plain".withStringSpan { span in
            #expect(span.jsonUnquote().toString() == "plain")
        }
    }

    // ========================================================================
    // Property-Based Tests
    // ========================================================================

    @Test("Property: Valid flat JSON object lookup matches generated values")
    func testPropertyValidFlatObjectLookup() async {
        let docGen = Gen<ArbitraryJSONDocument>.jsonDocument()
        await propertyCheck(input: docGen) { doc in
            doc.jsonString.withStringSpan { span in
                for field in doc.fields {
                    let valSpan = span.jsonFind(field.key)
                    let found = (valSpan != nil)
                    #expect(found)
                    if let v = valSpan {
                        #expect(v.toInt() == field.value)
                    }
                }
            }
        }
    }

    @Test("Property: Streaming MicroJSONReader yields all fields in order")
    func testPropertyStreamingIterationConsistency() async {
        let docGen = Gen<ArbitraryJSONDocument>.jsonDocument()
        await propertyCheck(input: docGen) { doc in
            doc.jsonString.withStringSpan { span in
                var reader = MicroJSONReader(span)
                var parsedFields: [(String, Int?)] = []
                while let f = reader.nextField() {
                    parsedFields.append((f.key.toString(), f.value.toInt()))
                }
                #expect(parsedFields.count == doc.fields.count)
                for (parsed, expected) in zip(parsedFields, doc.fields) {
                    #expect(parsed.0 == expected.key)
                    #expect(parsed.1 == expected.value)
                }
            }
        }
    }

    @Test("Property: Arbitrary SIMD whitespace padding preserves lookup accuracy")
    func testPropertyWhitespaceInvariance() async {
        let keyGen = Gen<String>.jsonKey()
        let valGen = Gen<Int>.value(in: -100_000...100_000)
        let wsGen = Gen<String>.jsonWhitespace(maxBytes: 64)

        await propertyCheck(input: keyGen, valGen, wsGen, wsGen, wsGen) { key, val, ws1, ws2, ws3 in
            let json = "\(ws1){\(ws2)\"\(key)\"\(ws3):\(ws1)\(val)\(ws2)}\(ws3)"
            json.withStringSpan { span in
                let valSpan = span.jsonFind(key)
                let found = (valSpan != nil)
                #expect(found)
                if let v = valSpan {
                    #expect(v.toInt() == val)
                }
            }
        }
    }

    @Test("Property: Malformed JSON payloads do not crash or violate bounds")
    func testPropertyMalformedJSONCrashSafety() async {
        let malformedGen = Gen<String>.malformedJSON()
        await propertyCheck(input: malformedGen) { malformed in
            malformed.withStringSpan { span in
                _ = span.jsonFind("key")
                _ = span.jsonType
                var reader = MicroJSONReader(span)
                while reader.nextField() != nil {
                    // Drain safely
                }
            }
        }
    }

    @Test("Property: Int64 string parsing roundtrip across boundary values")
    func testPropertyInt64Roundtrip() async {
        let i64Gen = Gen<Int64>.value(in: Int64.min...Int64.max)
        await propertyCheck(input: i64Gen) { val in
            let s = "\(val)"
            s.withStringSpan { span in
                let parsed = span.toInt64()
                #expect(parsed == val)
            }
        }
    }
}
