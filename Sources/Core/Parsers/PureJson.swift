// Sources/Core/Parsers/PureJson.swift — PureJSON: functional JSON over MicroJSONReader.
//
// Shared value types any JSON system can reuse (`JsonValue`, `JsonField`,
// `JsonFault`), with `PureJson.read` / `PureJson.write` as the entry points,
// plus a result-builder DSL (`PureJson.object` / `PureJson.array`) and
// Gleam-shaped decoder combinators (`field`, `at`, `oneOf`) with accumulated
// faults.
//
// Design notes (all verified against the compiler):
// - `indirect enum`: nesting boxes per level; budget it, don't fight it.
// - `JsonField` is nominal: tuples never conform to Equatable.
// - Splits are ranges, never `[StringSpan]` (~Escapable can't be an element).
// - No free function vends a trimmed borrow; trimming stays in the consumer.
// - A `try` inside a non-trailing labeled closure infers `any Error`, so
//   throwing combinators are shaped to avoid that position (see `field`).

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
    ///
    /// `maxDepth` bounds nesting (default 128, cf. Odin's `JSON_MAX_DEPTH`):
    /// deeper input faults closed instead of recursing unbounded. Hostile
    /// depth fails fast at the limit — no stack overflow, ever.
    // NOTE: internal while StringSpan stays internal to Core: a promoted
    // entry point takes String (one copy up front; the tree copies anyway)
    // or StringSpan goes public. Decided at promotion time, not here.
    static func read(_ span: StringSpan, maxDepth: Int = 128) -> (value: JsonValue?, faults: [JsonFault]) {
        var faults: [JsonFault] = []
        guard let value = parseValue(span, path: [], faults: &faults, depth: 0, maxDepth: maxDepth) else {
            return (nil, faults)
        }
        return (value, faults)
    }

    /// Parses owned text. One copy up front; the tree copies anyway, so this
    /// is the public entry point — the span overload stays internal while
    /// `StringSpan` stays internal to Core.
    public static func read(_ text: String, maxDepth: Int = 128) -> (value: JsonValue?, faults: [JsonFault]) {
        text.withStringSpan { read($0, maxDepth: maxDepth) }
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
    ///
    /// Deliberate leniency, documented: an integral float (`4.0`) extracts
    /// as its int. Config files round-trip through floats freely, and
    /// rejecting `4.0` for an int field would punish honest documents.
    /// Gleam would reject it; the ecosystem here is lenient (cf. Dugite's
    /// `fieldInt`), and ergonomics wins. Fractions, bools, strings, null,
    /// and containers still fault.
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
    /// True when a trimmed object slice holds anything besides its braces
    /// and whitespace (`{"a": }` and `{,}` do; `{}` and `{ }` don't).
    /// Lets the object branch fail closed on scanner-silence instead of
    /// returning an empty object for visibly non-empty input.
    private static func hasObjectContent(_ s: StringSpan) -> Bool {
        guard s.count >= 2 else { return false }
        var i = 1
        while i < s.count - 1 {
            let c = s[i]
            if c != 32, c != 9, c != 10, c != 13 { return true }
            i += 1
        }
        return false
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

    private static func parseValue(
        _ raw: StringSpan, path: [String], faults: inout [JsonFault], depth: Int, maxDepth: Int
    ) -> JsonValue? {
        guard depth <= maxDepth else {
            faults.append(JsonFault(path: path, expected: "depth", found: "too deep"))
            return nil
        }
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
            let entered = faults.count
            var fields: [JsonField] = []
            var reader = MicroJSONReader(s)
            while let (k, v) = reader.nextField() {
                let name = k.jsonUnquote().toString()
                let here = path + [name]
                let before = faults.count
                if let pv = parseValue(v, path: here, faults: &faults, depth: depth + 1, maxDepth: maxDepth) {
                    fields.append(JsonField(key: name, value: pv))
                } else if faults.count == before {
                    // The child failed silently (no fault of its own): the
                    // container reports it. When the child already faulted at
                    // this path, one fault is enough — no duplicates.
                    faults.append(JsonFault(path: here, expected: "value", found: "unparseable"))
                }
            }
            if fields.isEmpty, faults.count == entered, hasObjectContent(s) {
                // The scanner yielded nothing but the braces are not empty
                // (`{"a": }`, `{,}`): fail closed instead of returning `{}`.
                faults.append(JsonFault(path: path, expected: "object", found: "malformed"))
                return nil
            }
            return .object(fields)
        case .array:
            guard let parts = splitArray(s) else {
                faults.append(JsonFault(path: path, expected: "array", found: "malformed"))
                return nil
            }
            var out: [JsonValue] = []
            for (idx, part) in parts.enumerated() {
                let here = path + ["[\(idx)]"]
                let before = faults.count
                if let v = parseValue(s[part], path: here, faults: &faults, depth: depth + 1, maxDepth: maxDepth) {
                    out.append(v)
                } else if faults.count == before {
                    faults.append(JsonFault(path: here, expected: "value", found: "unparseable"))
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
