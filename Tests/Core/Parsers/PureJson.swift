// Tests/Core/Parsers/PureJson.swift — PureJSON suite (implementation lives in
// Sources/Core/Parsers/PureJson.swift).

@testable import Core
import PropertyBased
import Testing

@Suite("PureJSON")
struct PureJSONTests {
    @Test("round trip preserves nested doc with escapes and unicode")
    func roundTrip() throws {
        let doc = #"{"name": "A\"B☃", "tags": ["x", 7, true, null], "n": -12.5e2}"#
        let (v, faults) = doc.withStringSpan { PureJson.read($0) }
        #expect(faults.isEmpty)
        let text = v.map { PureJson.write($0) } ?? ""
        let (v2, faults2) = text.withStringSpan { PureJson.read($0) }
        #expect(faults2.isEmpty)
        #expect(v == v2)
        #expect(text.contains("☃"))
    }

    @Test("nested faults accumulate with paths")
    func nestedFaults() throws {
        let doc = #"{"user": {"name": 7, "level": "ten", "ghost": null}, "ok": true}"#
        _ = doc.withStringSpan { PureJson.read($0) }
        // name: number where traversal expects object-then-…; level is a
        // string used as int below via combinators.
        let v = doc.withStringSpan { PureJson.read($0).value! }
        let (lv, e1) = PureJson.at(v, ["user", "level"])
        let (_, e2) = PureJson.at(v, ["user", "badge"])
        let (_, e3): (Int?, [JsonFault]) = lv.map { PureJson.int($0, path: ["user", "level"]) } ?? (nil, [])
        let got = (e1 + e2 + e3).map(\.description).sorted()
        #expect(
            got == [
                "user.badge: expected value, found nothing",
                "user.level: expected int, found string(ten)",
            ])
    }

    @Test("one_of prefers first success, reports first errors")
    func oneOfShape() throws {
        let num = JsonValue.integer(42)
        let asInt: (JsonValue) -> (Int?, [JsonFault]) = { v in
            if case .integer(let n) = v, let i = Int(exactly: n) { return (i, []) }
            return (nil, [JsonFault(path: ["v"], expected: "int", found: PureJson.describe(v))])
        }
        let asLen: (JsonValue) -> (Int?, [JsonFault]) = { v in
            if case .string(let s) = v { return (s.count, []) }
            return (nil, [JsonFault(path: ["v"], expected: "string", found: PureJson.describe(v))])
        }
        let (n, e) = PureJson.oneOf(num, [asInt, asLen])
        #expect(n == 42)
        #expect(e.isEmpty)
        let (m, e2) = PureJson.oneOf(JsonValue.bool(true), [asInt, asLen])
        #expect(m == nil)
        #expect(e2 == [JsonFault(path: ["v"], expected: "int", found: "bool")])
    }

    @Test("write escapes control chars, keeps unicode raw")
    func writeEscapes() throws {
        let v = JsonValue.object([JsonField(key: "a\nb\"q", value: .string("x\u{1}y☃"))])
        #expect(PureJson.write(v) == #"{"a\nb\"q":"x\u0001y☃"}"#)
        #expect(PureJson.write(.float(.nan)) == "null")
        #expect(PureJson.write(.float(.infinity)) == "null")
        #expect(PureJson.write(.integer(Int64.min)) == "\(Int64.min)")
    }

    @Test("escape corpus: every control byte round-trips, DEL passes through")
    func escapeCorpus() throws {
        var scalars: [Unicode.Scalar] = []
        for b in UInt32(0)..<UInt32(32) { scalars.append(UnicodeScalar(b)!) }
        scalars.append("A")
        scalars.append("\u{7F}")  // DEL is legal raw JSON
        scalars.append("€")  // BMP non-ASCII passes through raw
        scalars.append("𐀀")  // non-BMP passes through raw
        let s = String(String.UnicodeScalarView(scalars))
        let v = JsonValue.string(s)
        let text = PureJson.write(v)
        // Every C0 control must be escaped; nothing raw below 0x20.
        for b in UInt8(0)..<UInt8(32) {
            #expect(!text.utf8.contains(b), "raw control byte \(b) leaked")
        }
        #expect(text.contains("\\u001fA"), "escaped tail before the ASCII run")
        #expect(text.contains("€"))
        #expect(text.contains("𐀀"))
        let back = text.withStringSpan { PureJson.read($0) }
        #expect(back.faults.isEmpty)
        #expect(back.value == v)
    }

    @Test("edge numbers and empty containers round-trip")
    func edgeValues() throws {
        // Exactly-representable values round-trip bit-exact. Huge-magnitude
        // and subnormal floats are a KNOWN Core toDouble limitation (it is
        // not correctly rounded there: "1e+300" parses to ...006e300 and
        // "5e-324" to 0.0) — see the documented check below, not this one.
        for v: JsonValue in [
            .integer(0), .integer(-1), .integer(Int64.max), .integer(Int64.min),
            .float(0.0), .float(-0.0), .float(0.5), .float(-12.5), .float(1e15),
            .array([]), .object([]), .string(""), .null, .bool(true), .bool(false),
        ] {
            let text = PureJson.write(v)
            let back = text.withStringSpan { PureJson.read($0) }
            #expect(back.faults.isEmpty, "faults for \(text): \(back.faults)")
            #expect(back.value == v, "roundtrip failed for \(text)")
        }
    }

    @Test("known toDouble rounding boundary (pre-existing, not PureJSON)")
    func extremeFloatBoundary() throws {
        // Core's decimal parser is not correctly rounded at the extremes;
        // PureJSON must still never fault, crash, or produce non-finite
        // output there. Tracks a future toDouble audit, not this layer.
        // NOTE: spelled via properties, not literals — Linux diagnoses the
        // `5e-324` literal itself as lossy ('underflows and loses precision'),
        // and that diagnostic is warnings-as-errors there.
        for v in [JsonValue.float(1e300), .float(.leastNonzeroMagnitude), .float(-1e300)] {
            let text = PureJson.write(v)
            let back = text.withStringSpan { PureJson.read($0) }
            #expect(back.faults.isEmpty, "must not fault on \(text)")
            guard case .float(let x)? = back.value else {
                Issue.record("expected a float back for \(text)")
                continue
            }
            #expect(x.isFinite, "must stay finite for \(text)")
            #expect(x.sign == (v == .float(-1e300) ? .minus : .plus))
        }
    }

    @Test("\\u escapes decode incl. surrogate pairs, lone surrogates FFFD")
    func unicodeEscapes() throws {
        let doc = #"{"a": "A", "emoji": "😀", "lone": "�", "bad": "q"}"#
        let (v, faults) = doc.withStringSpan { PureJson.read($0) }
        #expect(faults.isEmpty)
        guard case .object(let fs) = v! else {
            Issue.record("expected object")
            return
        }
        func str(_ k: String) -> String? {
            if case .string(let s) = fs.first(where: { $0.key == k })?.value { return s }
            return nil
        }
        #expect(str("a") == "A")
        #expect(str("emoji") == "😀")
        #expect(str("lone") == "�")
        #expect(str("bad") == "q")
        // Round trip: emoji stays raw UTF-8, lone becomes the replacement char.
        let text = PureJson.write(v!)
        #expect(text.contains("😀"))
        #expect(!text.contains("\\u"))
    }

    @Test("labeled do/catch combinators compile (inference wall documented)")
    func throwingCombinatorShape() throws {
        // VERIFIED WALL (compiler-enforced, 2026-11-16): a bare `try` of a
        // typed-throws call inside a NON-TRAILING labeled closure infers
        // `any Error` and fails conversion to throws(IO.Error). Trailing
        // closures are unaffected. Consequence for decoder API design:
        // throwing combinators must either sit in trailing position or catch
        // locally and return the error as a value (the drainInterleaved
        // `IO.Error?` sink idiom). This test pins the workaround shape.
        func throwingHelper(_ s: String) throws(IO.Error) -> String {
            if s.isEmpty { throw IO.Error.invalidArgument }
            return s
        }
        func runIt(onLine: (String) -> IO.Error?) -> IO.Error? {
            do {
                _ = try throwingHelper("hi")
                _ = onLine("hi")
                return nil
            } catch {
                return error
            }
        }
        var seen: [String] = []
        let err = runIt(onLine: {
            seen.append($0)
            return nil
        })
        #expect(err == nil)
        #expect(seen == ["hi"])
    }

    @Test("builder DSL with branches and loops equals hand-built value")
    func builderDSL() throws {
        struct Move {
            var name: String
            var kind: String
        }
        let moves = [Move(name: "tackle", kind: "normal"), Move(name: "ember", kind: "fire")]
        let hasBadge = true
        let built = PureJson.object {
            JsonField("name", .string("Ash"))
            if hasBadge {
                JsonField("badge", .string("Boulder"))
            }
            if !hasBadge {
                JsonField("unreachable", .null)
            }
            for m in moves {
                JsonField(m.name, .string(m.kind))
            }
        }
        let expected = JsonValue.object([
            JsonField("name", .string("Ash")),
            JsonField("badge", .string("Boulder")),
            JsonField("tackle", .string("normal")),
            JsonField("ember", .string("fire")),
        ])
        #expect(built == expected)
        let arr = PureJson.array {
            JsonValue.integer(1)
            if false { JsonValue.integer(999) }
            for i in 2..<5 { JsonValue.integer(Int64(i)) }
        }
        #expect(arr == .array([.integer(1), .integer(2), .integer(3), .integer(4)]))
        // The built value round-trips through text like any other value.
        let text = PureJson.write(built)
        let back = text.withStringSpan { PureJson.read($0) }
        #expect(back.faults.isEmpty)
        #expect(back.value == built)
    }

    @Test("manifest-scale roundtrip stays byte-exact (no timing asserts)")
    func manifestRoundtrip() throws {
        // ~90KB nested doc: exercises chunked reads, refill paths, and the
        // full splitter on realistic shapes. Deterministic by construction;
        // speed is measured in benchmarks, not asserted here.
        var doc = "{\"items\": ["
        for i in 0..<2000 {
            if i > 0 { doc += "," }
            doc += "{\"id\": \(i), \"name\": \"item-\(i)\", \"tags\": [\"a\", \"b\"], \"ok\": true}"
        }
        doc += "], \"total\": 2000}"
        #expect(doc.utf8.count > 100_000)
        let (v, faults) = doc.withStringSpan { PureJson.read($0) }
        #expect(faults.isEmpty)
        let text = v.map { PureJson.write($0) } ?? ""
        let back = text.withStringSpan { PureJson.read($0) }
        #expect(back.faults.isEmpty)
        #expect(back.value == v)
    }

    @Test("public String entry matches the span path, faults included")
    func stringEntry() throws {
        let doc = #"{"a": [1, {"b": null}], "c": "x"}"#
        let viaString = PureJson.read(doc)
        let viaSpan = doc.withStringSpan { PureJson.read($0) }
        #expect(viaString.faults.isEmpty)
        #expect(viaString.value == viaSpan.value)
        // Malformed input reports through the public entry too: one fault at
        // the failing site, no container-level duplicate (single-fault rule).
        let bad = PureJson.read(#"{"a": tru}"#)
        #expect(bad.value == .object([]))
        #expect(bad.faults == [JsonFault(path: ["a"], expected: "bool", found: "tru")])
        #expect(PureJson.read("{}").faults.isEmpty)
    }

    @Test("truncated object fails closed; empty and trailing-comma stay lenient")
    func truncatedObjectFailsClosed() throws {
        // `{"a": }` and `{,}` hold content the scanner yields nothing for:
        // fail closed instead of returning a silent `{}`.
        for doc in [#"{"a": }"#, #"{,}"#] {
            let back = PureJson.read(doc)
            #expect(back.value == nil, "value for \(doc)")
            #expect(back.faults == [JsonFault(path: [], expected: "object", found: "malformed")], "faults for \(doc)")
        }
        #expect(PureJson.read("{}") == (.object([]), []))
        #expect(PureJson.read("{ }").faults.isEmpty)
        // Trailing comma after a good field stays lenient (fields non-empty,
        // so no silence to fail on). Pinned, not endorsed.
        let trailing = PureJson.read(#"{"a": 1,}"#)
        #expect(trailing.faults.isEmpty)
        #expect(trailing.value == .object([JsonField("a", .integer(1))]))
    }

    @Test("KNOWN leniency: top-level trailing garbage is ignored")
    func topLevelTrailingGarbage() throws {
        // The parser consumes the first value and never looks back; tracking
        // consumption would take parser support. Pinned so a conformance
        // pass changes it deliberately, not accidentally.
        let back = PureJson.read(#"{"a": 1} xyz"#)
        #expect(back.value == .object([JsonField("a", .integer(1))]))
        #expect(back.faults.isEmpty)
    }

    @Test("depth cap fails closed and fast (default 128, custom honored)")
    func depthCap() throws {
        func nest(_ n: Int) -> String { String(repeating: "[", count: n) + String(repeating: "]", count: n) }
        let shallow = PureJson.read(nest(3))
        #expect(shallow.faults.isEmpty)
        // 130 levels exceed the default 128: exactly one fault, fail fast.
        let deep = PureJson.read(nest(130))
        #expect(deep.faults.count == 1)
        #expect(deep.faults[0].found == "too deep")
        #expect(deep.faults[0].path.count == 129)
        // Custom cap plumbs through: 3 levels clean at 2... no — depths are
        // 0-based, so 3 levels reach depth 2 and pass a cap of 2.
        #expect(PureJson.read(nest(3), maxDepth: 2).faults.isEmpty)
        #expect(!PureJson.read(nest(4), maxDepth: 2).faults.isEmpty)
        // Hostile depth faults at the limit instead of overflowing the stack.
        let hostile = PureJson.read(nest(5_000))
        #expect(!hostile.faults.isEmpty)
    }

    @Test("duplicate keys: first wins, matching find semantics")
    func duplicateKeys() throws {
        // Pinned policy (cf. Odin's Allow_Duplicate_Fields=last-wins flag):
        // Core keeps the FIRST occurrence, matching MicroJSONReader.find.
        let back = PureJson.read(#"{"k": 1, "k": 2}"#)
        #expect(back.faults.isEmpty)
        let (v, faults) = PureJson.field(back.value!, "k")
        #expect(faults.isEmpty)
        #expect(v == .integer(1))
    }

    @Test("fault vocabulary: describe, description, empty, oneOf-empty, at-through-scalar")
    func faultVocabulary() throws {
        #expect(PureJson.describe(.object([])) == "object")
        #expect(PureJson.describe(.array([])) == "array")
        #expect(PureJson.describe(.string("s")) == "string(s)")
        #expect(PureJson.describe(.integer(3)) == "int")
        #expect(PureJson.describe(.float(0.5)) == "float")
        #expect(PureJson.describe(.bool(true)) == "bool")
        #expect(PureJson.describe(.null) == "null")
        let f = JsonFault(path: ["user", "level"], expected: "int", found: "nothing")
        #expect(f.description == "user.level: expected int, found nothing")
        #expect(JsonFault(path: [], expected: "value", found: "empty").description == ": expected value, found empty")
        let empty = PureJson.read("   ")
        #expect(empty.value == nil)
        #expect(empty.faults == [JsonFault(path: [], expected: "value", found: "empty")])
        let (v, faults) = PureJson.oneOf(.null, [] as [(JsonValue) -> (Int?, [JsonFault])])
        #expect(v == nil)
        #expect(faults == [JsonFault(path: [], expected: "one_of", found: "no options")])
        // `at` through a scalar faults with the full path, not a prefix.
        let doc = PureJson.read(#"{"a": 1}"#).value!
        let (deep, dfaults) = PureJson.at(doc, ["a", "b"])
        #expect(deep == nil)
        #expect(dfaults == [JsonFault(path: ["a", "b"], expected: "value", found: "int")])
    }

    @Test("int extractor: exact ints pass, fractions/bools/strings fault")
    func intStrictness() throws {
        let (i1, f1) = PureJson.int(.integer(Int64.max), path: ["n"])
        #expect(f1.isEmpty)
        #expect(i1 == (Int(exactly: Int64.max)))
        let (i2, f2) = PureJson.int(.float(4.0), path: ["n"])
        #expect(f2.isEmpty)
        #expect(i2 == 4)
        for bad: JsonValue in [.float(1.5), .bool(true), .string("3"), .null, .array([])] {
            let (v, faults) = PureJson.int(bad, path: ["n"])
            #expect(v == nil)
            #expect(faults.count == 1)
            #expect(faults[0].path == ["n"])
            #expect(faults[0].expected == "int")
        }
        let (s, sf) = PureJson.string(.integer(1), path: ["k"])
        #expect(s == nil)
        #expect(sf == [JsonFault(path: ["k"], expected: "string", found: "int")])
    }

    // MARK: - Key-case mapping (Foundation-parity, runtime-probed 2026-11-17)

    @Test("convertFromSnakeCase matches Foundation (runtime-probed table)")
    func fromSnakeParity() throws {
        // Every pair below was observed from Foundation's JSONDecoder with
        // .convertFromSnakeCase on macOS (see probe notes in the turn log).
        // Two are rule-derived rather than directly observed: "a_bC" (same
        // `.capitalized`-lowercases-rest rule as "my_URL_value") and the
        // "___"/"" guards (three-line early returns in Foundation source).
        let cases: [(String, String)] = [
            ("one_two_three", "oneTwoThree"),
            ("a__b", "aB"),  // empty components dropped, like split(separator:)
            ("my_URL_value", "myUrlValue"),  // .capitalized lowercases the rest
            ("FOO_BAR", "fooBar"),  // first word lowercased
            ("ALL_CAPS", "allCaps"),
            ("a_bC", "aBc"),
            ("x_y_z", "xYZ"),
            ("version_2", "version2"),
            ("trailing_", "trailing_"),
            ("_private", "_private"),
            ("_a", "_a"),
            ("a_", "a_"),
            ("_a_", "_a_"),
            ("___a___", "___a___"),
            ("a", "a"),
            ("A", "A"),  // single component passes through even if uppercase
            ("alreadyCamel", "alreadyCamel"),
            ("userURL", "userURL"),
            ("myURLProperty", "myURLProperty"),
            ("ÉCOLE_TEST", "écoleTest"),  // Foundation is Unicode-aware here
            ("", ""),
            ("___", "___"),
        ]
        for (input, want) in cases {
            #expect(PureJson.convertFromSnakeCase(input) == want, "fromSnake(\(input))")
        }
    }

    @Test("convertToSnakeCase matches Foundation (runtime-probed table)")
    func toSnakeParity() throws {
        // Observed from Foundation's JSONEncoder with .convertToSnakeCase.
        let cases: [(String, String)] = [
            ("oneTwoThree", "one_two_three"),
            ("myURLProperty", "my_url_property"),  // acronym boundary
            ("userID", "user_id"),
            ("userURL", "user_url"),
            ("urlValue", "url_value"),
            ("http2Server", "http2_server"),  // digits don't split
            ("PDFFile", "p_df_file"),  // lone-acronym degradation, as Foundation
            ("URL", "u_rl"),
            ("x", "x"),
            ("simple", "simple"),
            ("version2Value", "version2_value"),
            ("trailing_", "trailing_"),
            ("_leading", "_leading"),
            ("already_snake", "already_snake"),
            ("", ""),
        ]
        for (input, want) in cases {
            #expect(PureJson.convertToSnakeCase(input) == want, "toSnake(\(input))")
        }
    }

    @Test("key mapping handles cased non-ASCII like Foundation, documents the IJ edge")
    func keyMappingUnicode() throws {
        // Unicode default casing, verified against Foundation at runtime for
        // ÉCOLE_TEST and by composition of verified rules for the rest.
        #expect(PureJson.convertFromSnakeCase("a_École") == "aÉcole")
        #expect(PureJson.convertToSnakeCase("École") == "école")
        // Titlecase digraphs use simple upper-first (ICU would give "xIJssel").
        #expect(PureJson.convertFromSnakeCase("x_ijssel") == "xIjssel")
    }

    @Test("deep key remap converts every level, values untouched")
    func deepRemap() throws {
        let doc = PureJson.read(#"{"user_name": "Ash", "party": [{"move_name": "Tackle", "pp_left": 35}], "meta": {"is_shiny": false}}"#).value!
        let camel = PureJson.camelCaseKeys(doc)
        #expect(camel == .object([
            JsonField("userName", .string("Ash")),
            JsonField("party", .array([.object([
                JsonField("moveName", .string("Tackle")),
                JsonField("ppLeft", .integer(35)),
            ])])),
            JsonField("meta", .object([JsonField("isShiny", .bool(false))])),
        ]))
        // Encode direction round-trips simple camelCase names exactly.
        let back = PureJson.snakeCaseKeys(camel)
        #expect(back == doc)
    }

    @Test("jsonUnescape: escapes decode, surrogates pair, lone become one FFFFD")
    func unescapeGoldens() throws {
        func un(_ s: String) -> String { s.withStringSpan { PureJson.jsonUnescape($0) } }
        #expect(un(#"a\nb"#) == "a\nb")
        #expect(un(#"q\"r"#) == "q\"r")
        #expect(un(#"s\\t"#) == "s\\t")
        #expect(un(#"\/b"#) == "/b")
        #expect(un(#"\u00e9"#) == "é")
        #expect(un(#"\ud83d\ude00"#) == "😀")
        // Lone surrogates: exactly one replacement char, never the
        // multi-byte encoding of the surrogate scalar itself.
        #expect(un(#"\ud800"#) == "�")
        #expect(un(#"\udc00"#) == "�")
        #expect(Array(un(#"\ud800"#).utf8) == [0xEF, 0xBF, 0xBD])
        // Malformed \u passes through verbatim: no bytes invented, none lost.
        #expect(un(#"\uxyz"#) == #"\uxyz"#)
        #expect(un(#"\u12"#) == #"\u12"#)
        #expect(un("ab\\" ) == "ab")  // trailing lone backslash is dropped
        // Unknown escapes keep the char, drop the backslash.
        #expect(un(#"\x"#) == "x")
        // String twin agrees with the span form.
        #expect(PureJson.jsonUnescape(#"\u00e9"#) == "é")
    }

    @Test("jsonUnescape: no backslash means identity; fuzz terminates")
    func unescapeProperties() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...64)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            let out = s.withStringSpan { PureJson.jsonUnescape($0) }
            if !s.contains("\\") {
                #expect(out == s)
            }
            // Termination on hostile bytes is the property: any trap or
            // hang fails the run. Output validity holds by construction.
        }
    }

    @Test("array(of:): element decoders compose, faults carry indices")
    func arrayDecoder() throws {
        let doc = PureJson.read(#"{"xs": [1, "two", 3]}"#).value!
        let (nums, f1) = PureJson.array(PureJson.field(doc, "xs").0!, of: { PureJson.int($0, path: []) })
        #expect(nums == nil)
        #expect(f1 == [JsonFault(path: ["[1]"], expected: "int", found: "string(two)")])
        let ok = PureJson.read(#"[1, 2, 3]"#).value!
        let (vals, f2) = PureJson.array(ok, of: { PureJson.int($0, path: []) })
        #expect(vals == [1, 2, 3])
        #expect(f2.isEmpty)
        let (empty, f3) = PureJson.array(PureJson.read("[]").value!, of: { PureJson.int($0, path: []) })
        #expect(empty == [])
        #expect(f3.isEmpty)
        let (nonArr, f4) = PureJson.array(.integer(1), of: { PureJson.int($0, path: []) })
        #expect(nonArr == nil)
        #expect(f4 == [JsonFault(path: [], expected: "array", found: "int")])
        // Sibling faults all report even though the array is lost.
        let multi = PureJson.read(#"["a", "b"]"#).value!
        let (_, f5) = PureJson.array(multi, of: { PureJson.int($0, path: []) })
        #expect(f5.count == 2)
    }

    @Test("field with default: missing is silent, garbage degrades to fallback")
    func fieldDefault() throws {
        let doc = PureJson.read(#"{"a": 1, "b": "x"}"#).value!
        let (a, fa) = PureJson.field(doc, "a", default: 0, of: { PureJson.int($0, path: []) })
        #expect(a == 1 && fa.isEmpty)
        let (missing, fm) = PureJson.field(doc, "nope", default: 42, of: { PureJson.int($0, path: []) })
        #expect(missing == 42 && fm.isEmpty)
        let (garbage, fg) = PureJson.field(doc, "b", default: 7, of: { PureJson.int($0, path: []) })
        #expect(garbage == 7)
        #expect(fg == [JsonFault(path: [], expected: "int", found: "string(x)")])
        let (nonObj, fo) = PureJson.field(.integer(1), "a", default: 9, of: { PureJson.int($0, path: []) })
        #expect(nonObj == 9 && fo.count == 1)
    }

    @Test("contains separates absence from null from present")
    func containsTriState() throws {
        let doc = PureJson.read(#"{"n": null, "v": 1}"#).value!
        #expect(!PureJson.contains(doc, "missing"))
        #expect(PureJson.contains(doc, "n"))
        #expect(PureJson.contains(doc, "v"))
        #expect(!PureJson.contains(.integer(1), "n"))
        // The recipe: absent vs null vs present, no new types needed.
        func tri(_ key: String) -> String {
            guard PureJson.contains(doc, key) else { return "absent" }
            let (v, _) = PureJson.field(doc, key)
            if case .null = v { return "null" }
            return "present"
        }
        #expect(tri("missing") == "absent")
        #expect(tri("n") == "null")
        #expect(tri("v") == "present")
    }
}
