// Key-case mapping materializes owned Strings (both the Unicode path and the
// ASCII byte fallback allocate [UInt8]/String) and mapKeys/camelCaseKeys/
// snakeCaseKeys operate on the hosted-only JsonValue tree. Same owned-String
// predicate as PureJson.swift; the ASCII differential test runs hosted.
#if Parsers && (CORE_HAS_HOST_OS || !Embedded)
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
            #if hasFeature(Embedded)
                return convertFromSnakeCaseASCII(key)
            #else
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
                    out += words[0].lowercased()
                    for w in words[1...] { out += capitalizeWord(w) }
                }
                out += String(chars[(last + 1)...])
                return out
            #endif
        }

        /// `myURLProperty` -> `my_url_property` (see file header for the exact
        /// rules). Character scan on Unicode upper/lowercase properties, so
        /// `École` lowercases to `école` exactly like Foundation.
        public static func convertToSnakeCase(_ key: String) -> String {
            #if hasFeature(Embedded)
                return convertToSnakeCaseASCII(key)
            #else
                guard !key.isEmpty else { return key }
                let chars = Array(key)
                // Foundation starts searching after the first Character.
                var words: [Range<Int>] = []
                var wordStart = 0
                var s = 1
                while s < chars.count {
                    var u = s
                    while u < chars.count, !chars[u].isUppercase { u += 1 }
                    guard u < chars.count else { break }
                    words.append(wordStart..<u)
                    var l = u
                    while l < chars.count, !chars[l].isLowercase { l += 1 }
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
                    out += String(chars[r]).lowercased()
                }
                return out
            #endif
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

        // MARK: - Word casing (private + embedded ASCII twins)

        #if !Embedded
            /// Uppercase the first character, lowercase the rest — the
            /// locale-independent half of Foundation's `capitalized` that matters
            /// for key mapping (the Dutch-IJ titlecase edge is documented above).
            /// Hosted only: uses Unicode default casing (tables).
            private static func capitalizeWord(_ w: String) -> String {
                guard let f = w.first else { return w }
                return String(f).uppercased() + String(w.dropFirst()).lowercased()
            }
        #endif

        // ASCII-only key mapping core, compiled with the rest of this hosted
        // file so the differential test can compare it against the Unicode
        // implementation; the `#if hasFeature(Embedded)` branches in the
        // public entry points still select it where the Unicode
        // implementation cannot link (no case-mapping tables). Non-ASCII bytes
        // (>= 0x80) are caseless and pass through unchanged — the documented
        // divergence from Unicode default casing. (Byte-based, never touches
        // `Character`: even iterating Characters links grapheme-break tables.)
        private static func asciiIsUpperByte(_ b: UInt8) -> Bool { b >= 0x41 && b <= 0x5A }
        private static func asciiIsLowerByte(_ b: UInt8) -> Bool { b >= 0x61 && b <= 0x7A }

        private static func asciiLowerWordBytes(_ bytes: [UInt8], _ r: Range<Int>, into out: inout [UInt8]) {
            for i in r {
                let b = bytes[i]
                out.append(b >= 0x41 && b <= 0x5A ? b + 32 : b)
            }
        }

        private static func asciiCapitalizeWordBytes(_ bytes: [UInt8], _ r: Range<Int>, into out: inout [UInt8]) {
            for (k, i) in r.enumerated() {
                let b = bytes[i]
                if k == 0 {
                    out.append(b >= 0x61 && b <= 0x7A ? b - 32 : b)
                } else {
                    out.append(b >= 0x41 && b <= 0x5A ? b + 32 : b)
                }
            }
        }

        static func convertToSnakeCaseASCII(_ key: String) -> String {
            let b = Array(key.utf8)
            var words: [Range<Int>] = []
            var wordStart = 0
            var s = 1
            while s < b.count {
                var u = s
                while u < b.count, !asciiIsUpperByte(b[u]) { u += 1 }
                guard u < b.count else { break }
                words.append(wordStart..<u)
                var l = u
                while l < b.count, !asciiIsLowerByte(b[l]) { l += 1 }
                guard l < b.count else {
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
            words.append(wordStart..<b.count)
            var out: [UInt8] = []
            for (n, r) in words.enumerated() {
                if n > 0 { out.append(0x5F) }
                asciiLowerWordBytes(b, r, into: &out)
            }
            return String(decoding: out, as: UTF8.self)
        }

        static func convertFromSnakeCaseASCII(_ key: String) -> String {
            let b = Array(key.utf8)
            guard let first = b.firstIndex(where: { $0 != 0x5F }) else { return key }
            var last = b.count - 1
            while last > first, b[last] == 0x5F { last -= 1 }
            var words: [Range<Int>] = []
            var cur: Range<Int>?
            var i = first
            while i <= last {
                if b[i] == 0x5F {
                    if let c = cur {
                        words.append(c)
                        cur = nil
                    }
                } else if let c = cur {
                    cur = c.lowerBound..<i + 1
                } else {
                    cur = i..<i + 1
                }
                i += 1
            }
            if let c = cur { words.append(c) }
            var out = Array(b[..<first])
            if words.count == 1 {
                out.append(contentsOf: b[words[0]])
            } else {
                asciiLowerWordBytes(b, words[0], into: &out)
                for w in words[1...] { asciiCapitalizeWordBytes(b, w, into: &out) }
            }
            out.append(contentsOf: b[(last + 1)...])
            return String(decoding: out, as: UTF8.self)
        }
    }

#endif
