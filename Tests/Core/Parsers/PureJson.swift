// Tests/Core/Parsers/PureJson.swift — PureJSON draft home (probing phase).
//
// A semi-high-level, pure-functional JSON layer over MicroJSONReader:
// shared value types any JSON system can reuse (`JsonValue`, `JsonField`,
// `JsonFault`), with `PureJson.read` / `PureJson.write` as the entry points.
//
// Status: DRAFT. Promotion to Sources/ happens only when the validation list
// in PLAN-purejson.md is green. Do not import this from production code yet:
// the types are deliberately public so sibling suites can probe them, not so
// apps can depend on them.
//
// Design notes (all verified against the compiler this week):
// - `indirect enum`: nesting boxes per level; budget it, don't fight it.
// - `JsonField` is nominal: tuples never conform to Equatable.
// - Splits are ranges, never `[StringSpan]` (~Escapable can't be an element).
// - No free function vends a trimmed borrow; trimming stays in the consumer.
// - A `try` inside a non-trailing labeled closure infers `any Error`, so
//   throwing combinators are shaped to avoid that position (see `field`).

import Core
import Testing

// MARK: - Shared value types (usable beyond PureJson)

/// A nominal object field: tuples can't conform to Equatable, so objects
/// are `[JsonField]`, not `[(String, JsonValue)]`.
public struct JsonField: Sendable, Equatable {
    public var key: String
    public var value: JsonValue

    public init(key: String, value: JsonValue) {
        self.key = key
        self.value = value
    }

    /// DSL shorthand: `JsonField("name", .string("Ash"))` reads like the
    /// Gleam `("name", json.string("Ash"))` pair it mirrors.
    public init(_ key: String, _ value: JsonValue) {
        self.key = key
        self.value = value
    }
}

/// An owned JSON value tree. `indirect` because objects and arrays nest:
/// every level boxes once. For hot paths prefer the cursor
/// (`MicroJSONReader` / Dugite's `JSONReader`), which never materializes.
public indirect enum JsonValue: Sendable, Equatable {
    case object([JsonField])
    case array([JsonValue])
    case string(String)
    case integer(Int64)
    case float(Double)
    case bool(Bool)
    case null
}

/// One decoding failure with the path that led to it. Paths accumulate
/// across nesting (`user.level`), mirroring Gleam's `expected/found/path`
/// triple. A single decode returns *all* faults found, never just the first.
public struct JsonFault: Sendable, Equatable, CustomStringConvertible {
    public var path: [String]
    public var expected: String
    public var found: String

    public init(path: [String], expected: String, found: String) {
        self.path = path
        self.expected = expected
        self.found = found
    }

    public var description: String {
        "\(path.joined(separator: ".")): expected \(expected), found \(found)"
    }
}

// MARK: - Builder DSL (Layer 1: declarative construction, no macros)

/// Declarative object construction with control flow, Gleam-style:
///
///     PureJson.object {
///         JsonField("name", .string("Ash"))
///         if hasBadge { JsonField("badge", .string("Boulder")) }
///         for m in moves { JsonField(m.name, .string(m.kind)) }
///     }
///
/// Plain non-throwing closures throughout: the labeled-closure `throws`
/// inference wall never applies, and everything here compiles for embedded
/// targets (result builders are pure compile-time desugar with no runtime
/// support requirements — verified on armv8m.main-none-eabi).
@resultBuilder
public struct JsonObjectBuilder {
    public static func buildExpression(_ expr: JsonField) -> [JsonField] { [expr] }
    public static func buildExpression(_ expr: [JsonField]) -> [JsonField] { expr }
    public static func buildBlock(_ parts: [JsonField]...) -> [JsonField] { parts.flatMap { $0 } }
    public static func buildOptional(_ part: [JsonField]?) -> [JsonField] { part ?? [] }
    public static func buildEither(first part: [JsonField]) -> [JsonField] { part }
    public static func buildEither(second part: [JsonField]) -> [JsonField] { part }
    public static func buildArray(_ parts: [[JsonField]]) -> [JsonField] { parts.flatMap { $0 } }
    public static func buildLimitedAvailability(_ part: [JsonField]) -> [JsonField] { part }
}

/// Declarative array construction: branches and loops of values.
@resultBuilder
public struct JsonArrayBuilder {
    public static func buildExpression(_ expr: JsonValue) -> [JsonValue] { [expr] }
    public static func buildExpression(_ expr: [JsonValue]) -> [JsonValue] { expr }
    public static func buildBlock(_ parts: [JsonValue]...) -> [JsonValue] { parts.flatMap { $0 } }
    public static func buildOptional(_ part: [JsonValue]?) -> [JsonValue] { part ?? [] }
    public static func buildEither(first part: [JsonValue]) -> [JsonValue] { part }
    public static func buildEither(second part: [JsonValue]) -> [JsonValue] { part }
    public static func buildArray(_ parts: [[JsonValue]]) -> [JsonValue] { parts.flatMap { $0 } }
    public static func buildLimitedAvailability(_ part: [JsonValue]) -> [JsonValue] { part }
}

// MARK: - PureJson namespace

/// Pure-functional JSON front end: `read` materializes a value tree plus
/// every fault found along the way; `write` renders a tree back to text.
/// Total functions where possible: absence and garbage both become faults,
/// never traps, never silent truncation.
public enum PureJson {
    /// Parses `span` into an owned value. Returns the value (nil when the
    /// top level itself is unusable) plus every fault encountered, including
    /// nested ones with their full paths.
    // NOTE: internal while StringSpan stays internal to Core: a promoted
    // entry point takes String (one copy up front; the tree copies anyway)
    // or StringSpan goes public. Decided at promotion time, not here.
    static func read(_ span: StringSpan) -> (value: JsonValue?, faults: [JsonFault]) {
        var faults: [JsonFault] = []
        guard let value = parseValue(span, path: [], faults: &faults) else {
            return (nil, faults)
        }
        return (value, faults)
    }

    /// Renders a value tree to JSON text. Integers stay exact; non-finite
    /// doubles have no JSON form and encode as `null` (same convention as
    /// Dugite's `jsonNumber`).
    public static func write(_ value: JsonValue) -> String {
        var out = ""
        encode(value, into: &out)
        return out
    }

    /// Declarative object construction with control flow (Layer 1).
    /// Trailing-closure position, non-throwing pieces: no inference-wall risk.
    public static func object(@JsonObjectBuilder _ content: () -> [JsonField]) -> JsonValue {
        .object(content())
    }

    /// Declarative array construction with control flow.
    public static func array(@JsonArrayBuilder _ content: () -> [JsonValue]) -> JsonValue {
        .array(content())
    }

    // MARK: - Decoder combinators (Gleam-shaped, Swift-borrowed)

    /// Required field: absent or unusable records a fault and yields nil,
    /// but decoding continues so siblings still report. `want` names the
    /// expected type for missing-field faults (callers that type-check pass
    /// theirs, e.g. "int"); present values pass through unchecked.
    public static func field(_ value: JsonValue, _ key: String, path: [String] = [], want: String = "value") -> (
        JsonValue?, [JsonFault]
    ) {
        let here = path + [key]
        guard case .object(let fields) = value else {
            return (nil, [JsonFault(path: here, expected: want, found: describe(value))])
        }
        guard let found = fields.first(where: { $0.key == key }) else {
            return (nil, [JsonFault(path: here, expected: want, found: "nothing")])
        }
        return (found.value, [])
    }

    /// Nested descent: `at(value, ["user", "level"])` threads each level and
    /// prefixes every fault with the full path. This is the gap in
    /// cursor-style readers, which re-scan one object at a time.
    public static func at(_ value: JsonValue, _ path: [String]) -> (JsonValue?, [JsonFault]) {
        var cur = value
        var seen: [String] = []
        for key in path {
            seen.append(key)
            let (next, faults) = field(cur, key, path: Array(seen.dropLast()))
            if !faults.isEmpty {
                return (nil, faults)
            }
            guard let next else {
                return (nil, [JsonFault(path: seen, expected: "value", found: "missing")])
            }
            cur = next
        }
        return (cur, [])
    }

    /// Typed extraction with the usual contract: present-but-wrong still
    /// faults (mirrors Gleam's `optional_field` without a default: absence
    /// and garbage are different facts).
    public static func int(_ value: JsonValue, path: [String]) -> (Int?, [JsonFault]) {
        switch value {
        case .integer(let n): return (Int(exactly: n), [])
        case .float(let x) where x == x.rounded() && abs(x) < 9e15: return (Int(x), [])
        default: return (nil, [JsonFault(path: path, expected: "int", found: describe(value))])
        }
    }

    public static func string(_ value: JsonValue, path: [String]) -> (String?, [JsonFault]) {
        if case .string(let s) = value { return (s, []) }
        return (nil, [JsonFault(path: path, expected: "string", found: describe(value))])
    }

    /// First success wins; total failure reports the FIRST decoder's errors
    /// (Gleam's `one_of` semantics — keeps the error local, not a union).
    public static func oneOf<T>(_ value: JsonValue, _ options: [(JsonValue) -> (T?, [JsonFault])]) -> (T?, [JsonFault])
    {
        var first: [JsonFault]? = nil
        for opt in options {
            let (v, errs) = opt(value)
            if errs.isEmpty, let v { return (v, []) }
            if first == nil { first = errs }
        }
        return (nil, first ?? [JsonFault(path: [], expected: "one_of", found: "no options")])
    }

    public static func describe(_ value: JsonValue) -> String {
        switch value {
        case .object: return "object"
        case .array: return "array"
        case .string(let s): return "string(\(s))"
        case .integer: return "int"
        case .float: return "float"
        case .bool: return "bool"
        case .null: return "null"
        }
    }
    private static func spanRange(_ s: StringSpan) -> Range<Int> {
        var a = 0
        var b = s.count
        while a < b {
            let c = s[a]
            guard c == 32 || c == 9 || c == 10 || c == 13 else { break }
            a += 1
        }
        while b > a {
            let c = s[b - 1]
            guard c == 32 || c == 9 || c == 10 || c == 13 else { break }
            b -= 1
        }
        return a..<b
    }

    private static func hex4(_ s: StringSpan, _ i: Int) -> UInt32? {
        guard i >= 0, i + 4 <= s.count else { return nil }
        var v: UInt32 = 0
        for k in 0..<4 {
            let d: UInt32
            switch s[i + k] {
            case 48...57: d = UInt32(s[i + k] - 48)
            case 65...70: d = UInt32(s[i + k] - 55)
            case 97...102: d = UInt32(s[i + k] - 87)
            default: return nil
            }
            v = v * 16 + d
        }
        return v
    }

    private static func appendUTF8(_ scalar: UInt32, to out: inout [UInt8]) {
        // Byte-wise: the unescaper stages UTF-8 bytes and decodes once at the
        // end, so multibyte sequences are never split into lone scalars (the
        // mojibake that a per-byte `Character(UnicodeScalar(byte))` loop makes).
        if scalar < 0x80 {
            out.append(UInt8(scalar))
        } else if scalar < 0x800 {
            out.append(UInt8(0xC0 | (scalar >> 6)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else if scalar < 0x10000 {
            out.append(UInt8(0xE0 | (scalar >> 12)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (scalar >> 18)))
            out.append(UInt8(0x80 | ((scalar >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        }
    }

    /// Unescapes the inner content of a JSON string slice (quotes already
    /// removed): \" \\ \/ \b \f \n \r \t \uXXXX incl. surrogate pairs;
    /// lone surrogates become U+FFFD, unknown escapes pass through verbatim.
    /// Byte-staged with one final UTF-8 decode (see appendUTF8).
    private static func unescape(_ span: StringSpan) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(span.count)
        var i = 0
        while i < span.count {
            let c = span[i]
            if c != 92 {
                out.append(c)
                i += 1
                continue
            }
            i += 1
            guard i < span.count else { break }
            switch span[i] {
            case 34:
                out.append(34)
                i += 1
            case 92:
                out.append(92)
                i += 1
            case 47:
                out.append(47)
                i += 1
            case 98:
                out.append(8)
                i += 1
            case 102:
                out.append(12)
                i += 1
            case 110:
                out.append(10)
                i += 1
            case 114:
                out.append(13)
                i += 1
            case 116:
                out.append(9)
                i += 1
            case 117:
                if let hi = hex4(span, i + 1) {
                    var j = i + 5
                    if hi >= 0xD800, hi <= 0xDBFF,
                        j + 6 <= span.count, span[j] == 92, span[j + 1] == 117,
                        let lo = hex4(span, j + 2), lo >= 0xDC00, lo <= 0xDFFF
                    {
                        appendUTF8(0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00), to: &out)
                        j += 6
                    } else if hi >= 0xDC00, hi <= 0xDFFF {
                        out.append(contentsOf: [0xEF, 0xBF, 0xBD])
                    } else {
                        appendUTF8(hi, to: &out)
                    }
                    i = j
                } else {
                    out.append(contentsOf: [92, 117])
                    i += 1
                }
            default:
                out.append(span[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func splitArray(_ s: StringSpan) -> [Range<Int>]? {
        var out: [Range<Int>] = []
        var i = 0
        while i < s.count, s[i] == 32 || s[i] == 9 || s[i] == 10 || s[i] == 13 { i += 1 }
        guard i < s.count, s[i] == 91 else { return nil }
        i += 1
        var depth = 0
        var inStr = false
        var esc = false
        var start: Int? = nil
        while i < s.count {
            let c = s[i]
            if inStr {
                if esc { esc = false } else if c == 92 { esc = true } else if c == 34 { inStr = false }
            } else if c == 34 {
                if start == nil { start = i }
                inStr = true
            } else if c == 91 || c == 123 {
                if depth == 0, start == nil { start = i }
                depth += 1
            } else if c == 93 || c == 125 {
                if depth == 0 {
                    if let st = start { out.append(st..<i) }
                    return out
                }
                depth -= 1
            } else if c == 44, depth == 0 {
                if let st = start { out.append(st..<i) }
                start = nil
            } else if depth == 0, start == nil, c != 32, c != 9, c != 10, c != 13 {
                start = i
            }
            i += 1
        }
        return nil
    }

    private static func parseValue(_ raw: StringSpan, path: [String], faults: inout [JsonFault]) -> JsonValue? {
        let r = spanRange(raw)
        guard !r.isEmpty else {
            faults.append(JsonFault(path: path, expected: "value", found: "empty"))
            return nil
        }
        let s = raw[r]
        switch s.jsonType {
        case .string:
            return .string(unescape(s.jsonUnquote()))
        case .object:
            var fields: [JsonField] = []
            var reader = MicroJSONReader(s)
            while let (k, v) = reader.nextField() {
                let name = k.jsonUnquote().toString()
                let here = path + [name]
                if let pv = parseValue(v, path: here, faults: &faults) {
                    fields.append(JsonField(key: name, value: pv))
                } else {
                    faults.append(JsonFault(path: here, expected: "value", found: "unparseable"))
                }
            }
            return .object(fields)
        case .array:
            guard let parts = splitArray(s) else {
                faults.append(JsonFault(path: path, expected: "array", found: "malformed"))
                return nil
            }
            var out: [JsonValue] = []
            for (idx, part) in parts.enumerated() {
                if let v = parseValue(s[part], path: path + ["[\(idx)]"], faults: &faults) {
                    out.append(v)
                }
            }
            return .array(out)
        case .number:
            if let n = s.toInt(), let exact = Int64(exactly: n) {
                return .integer(exact)
            }
            if let x = s.toDouble() {
                return .float(x)
            }
            faults.append(JsonFault(path: path, expected: "number", found: s.toString()))
            return nil
        case .boolean:
            if s.count == 4, s[0] == 116 { return .bool(true) }  // true
            if s.count == 5, s[0] == 102 { return .bool(false) }  // false
            faults.append(JsonFault(path: path, expected: "bool", found: s.toString()))
            return nil
        case .null:
            return .null
        case .invalid:
            faults.append(JsonFault(path: path, expected: "value", found: s.toString()))
            return nil
        }
    }

    // MARK: - Encoding (value out, text out)

    private static func escape(_ s: String, into out: inout String) {
        // Scalar-wise, not byte-wise: appending raw UTF-8 bytes one at a time
        // as Characters would reinterpret multibyte sequences as lone Latin-1
        // scalars (mojibake). Scalars preserve non-ASCII exactly, and Swift
        // Strings cannot contain lone surrogates, so no escape path is missing.
        out.append("\"")
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 34: out += "\\\""
            case 92: out += "\\\\"
            case 8: out += "\\b"
            case 12: out += "\\f"
            case 10: out += "\\n"
            case 13: out += "\\r"
            case 9: out += "\\t"
            case 0..<32:
                out += "\\u00"
                let v = scalar.value
                let hi = UInt8(v >> 4)
                let lo = UInt8(v & 15)
                out.append(Character(UnicodeScalar(hi < 10 ? 48 + hi : 87 + hi)))
                out.append(Character(UnicodeScalar(lo < 10 ? 48 + lo : 87 + lo)))
            default: out.append(Character(scalar))
            }
        }
        out.append("\"")
    }

    private static func encode(_ value: JsonValue, into out: inout String) {
        switch value {
        case .object(let fields):
            out.append("{")
            for (i, f) in fields.enumerated() {
                if i > 0 { out.append(",") }
                escape(f.key, into: &out)
                out.append(":")
                encode(f.value, into: &out)
            }
            out.append("}")
        case .array(let items):
            out.append("[")
            for (i, v) in items.enumerated() {
                if i > 0 { out.append(",") }
                encode(v, into: &out)
            }
            out.append("]")
        case .string(let s): escape(s, into: &out)
        case .integer(let n): out += String(n)
        case .float(let x):
            if x.isNaN || x.isInfinite { out += "null" } else { out += String(x) }
        case .bool(let b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }
}

// MARK: - Draft self-tests (probing questions, kept while drafting)

@Suite("PureJSON draft probes")
struct PureJSONProbe {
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
}
