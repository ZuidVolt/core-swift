// Sources/Core/Parsers/PureJsonKeys.swift — key-case mapping for PureJSON.
//
// Foundation-compatible snake_case <-> camelCase conversion, verified against
// swift-foundation's `JSONDecoder._convertFromSnakeCase` /
// `JSONEncoder._convertToSnakeCase` (source-read verbatim plus runtime probes
// on macOS 2026-11-17), reimplemented on `Character`s with stdlib Unicode
// default casing: no Foundation, no locale dependence, deterministic.
//
// Decode direction (`convertFromSnakeCase`): capitalize the word after each
// `_`, drop all inner `_`, preserve leading/trailing `_`. `one_two_three`
// becomes `oneTwoThree`; `_one_two_three_` becomes `_oneTwoThree_`.
// A key with no inner underscores passes through untouched — even ALLCAPS.
// First word is lowercased, the rest capitalized (so `my_URL_value` becomes
// `myUrlValue`, not `myURLValue`; `ÉCOLE_TEST` becomes `écoleTest`).
//
// Encode direction (`convertToSnakeCase`): split on lower->upper transitions
// and acronym boundaries, lowercase, join with `_`. `myURLProperty` becomes
// `my_url_property`; a lone acronym degrades per Foundation (`URL` ->
// `u_rl`, `PDFFile` -> `p_df_file`).
//
// Known edge (documented, not fixed): titlecase digraphs in non-first words
// use simple upper-first (`x_ijssel` -> `xIjssel`); ICU-based `capitalized`
// would give `xIJssel`. Dutch-only territory; everything else follows
// Unicode default case conversion exactly.
//
// Also note: Foundation applies key strategies to struct coding keys only —
// decoding `[String: V]` leaves keys untouched (runtime-verified). PureJSON's
// `mapKeys`/`camelCaseKeys`/`snakeCaseKeys` remap every object key at every
// level instead; that is the documented semantic, not an accident.
//
// Performance: cold-path helpers (map once at the boundary, not per frame).
// They allocate per key; hot loops should map keys once and reuse them.

extension PureJson {
    /// `one_two_three` -> `oneTwoThree` (see file header for the exact rules).
    /// Character scan with Unicode default casing; cased scripts of any
    /// language capitalize like Foundation (`ÉCOLE_TEST` -> `écoleTest`).
    public static func convertFromSnakeCase(_ key: String) -> String {
        guard !key.isEmpty else { return key }
        let chars = Array(key)
        guard let first = chars.firstIndex(where: { $0 != "_" }) else { return key }
        var last = chars.count - 1
        while last > first, chars[last] == "_" { last -= 1 }
        var words: [String] = []
        var cur = ""
        var i = first
        while i <= last {
            if chars[i] == "_" {
                if !cur.isEmpty {
                    words.append(cur)
                    cur = ""
                }
            } else {
                cur.append(chars[i])
            }
            i += 1
        }
        if !cur.isEmpty { words.append(cur) }
        var out = String(chars[..<first])
        if words.count == 1 {
            out += words[0]
        } else {
            out += keyLowerWord(words[0])
            for w in words[1...] { out += capitalizeWord(w) }
        }
        out += String(chars[(last + 1)...])
        return out
    }

    /// `myURLProperty` -> `my_url_property` (see file header for the exact
    /// rules). Character scan on Unicode upper/lowercase properties, so
    /// `École` lowercases to `école` exactly like Foundation.
    public static func convertToSnakeCase(_ key: String) -> String {
        guard !key.isEmpty else { return key }
        let chars = Array(key)
        // Foundation starts searching after the first Character.
        var words: [Range<Int>] = []
        var wordStart = 0
        var s = 1
        while s < chars.count {
            var u = s
            while u < chars.count, !keyIsUpper(chars[u]) { u += 1 }
            guard u < chars.count else { break }
            words.append(wordStart..<u)
            var l = u
            while l < chars.count, !keyIsLower(chars[l]) { l += 1 }
            guard l < chars.count else {
                wordStart = u
                break
            }
            if l == u + 1 {
                wordStart = u
            } else {
                words.append(u..<(l - 1))
                wordStart = l - 1
            }
            s = l + 1
        }
        words.append(wordStart..<chars.count)
        var out = ""
        for (n, r) in words.enumerated() {
            if n > 0 { out.append("_") }
            out += keyLowerWord(String(chars[r]))
        }
        return out
    }

    /// Deep key remap: every object key at every level is transformed, array
    /// elements recursed into, scalars untouched. Values are never inspected.
    public static func mapKeys(_ value: JsonValue, _ transform: (String) -> String) -> JsonValue {
        switch value {
        case .object(let fields):
            return .object(fields.map { JsonField(key: transform($0.key), value: mapKeys($0.value, transform)) })
        case .array(let items):
            return .array(items.map { mapKeys($0, transform) })
        default:
            return value
        }
    }

    /// Decode direction: snake_case JSON keys -> camelCase model keys, at
    /// every level. `{"user_name": "Ash"}` -> `{"userName": "Ash"}`.
    public static func camelCaseKeys(_ value: JsonValue) -> JsonValue {
        mapKeys(value, convertFromSnakeCase)
    }

    /// Encode direction: camelCase model keys -> snake_case JSON keys, at
    /// every level. `{"userName": "Ash"}` -> `{"user_name": "Ash"}`.
    public static func snakeCaseKeys(_ value: JsonValue) -> JsonValue {
        mapKeys(value, convertToSnakeCase)
    }

    // MARK: - Word casing (private)

    #if hasFeature(Embedded)
        // ASCII-only casing for embedded (see below): branch the four
        // Unicode-table primitives once, here, so the algorithms above stay
        // single-source on both configurations.
        private static func keyIsUpper(_ c: Character) -> Bool { asciiIsUpper(c) }
        private static func keyIsLower(_ c: Character) -> Bool { asciiIsLower(c) }
        private static func keyLowerWord(_ s: String) -> String { asciiLowerWord(s) }
    #else
        private static func keyIsUpper(_ c: Character) -> Bool { c.isUppercase }
        private static func keyIsLower(_ c: Character) -> Bool { c.isLowercase }
        private static func keyLowerWord(_ s: String) -> String { s.lowercased() }
    #endif

    /// Uppercase the first character, lowercase the rest — the
    /// locale-independent half of Foundation's `capitalized` that matters
    /// for key mapping (the Dutch-IJ titlecase edge is documented above).
    private static func capitalizeWord(_ w: String) -> String {
        #if hasFeature(Embedded)
            asciiCapitalizeWord(w)
        #else
            guard let f = w.first else { return w }
            return String(f).uppercased() + String(w.dropFirst()).lowercased()
        #endif
    }

    #if hasFeature(Embedded)
        // ASCII-only casing for embedded: the embedded stdlib has no Unicode
        // case tables, so anything non-ASCII is caseless and passes through
        // unchanged. Documented divergence (hosted lowercases per Unicode
        // default casing): `ÉCOLE_TEST` maps to `ÉCOLE_TEST` here vs
        // `écoleTest` hosted. ASCII keys — the overwhelmingly common case,
        // and all JSON keys on MCUs in practice — behave identically;
        // force the fallback on hosted (temporarily invert this condition)
        // and the ASCII corpus passes unchanged.
        private static func asciiIsUpper(_ c: Character) -> Bool {
            guard let v = c.asciiValue else { return false }
            return v >= 0x41 && v <= 0x5A
        }

        private static func asciiIsLower(_ c: Character) -> Bool {
            guard let v = c.asciiValue else { return false }
            return v >= 0x61 && v <= 0x7A
        }

        private static func asciiLowerWord(_ s: String) -> String {
            String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }, as: UTF8.self)
        }

        private static func asciiCapitalizeWord(_ w: String) -> String {
            var bytes = Array(w.utf8)
            guard !bytes.isEmpty else { return w }
            if bytes[0] >= 0x61 && bytes[0] <= 0x7A { bytes[0] -= 32 }
            for i in 1..<bytes.count where bytes[i] >= 0x41 && bytes[i] <= 0x5A {
                bytes[i] += 32
            }
            return String(decoding: bytes, as: UTF8.self)
        }
    #endif
}
