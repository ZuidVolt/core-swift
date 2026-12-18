#if Parsers
    // Sources/Core/Parsers/JSONArray.swift — array splitting and shape gates.
    //
    // Span-level JSON scanning that `MicroJSONReader` does not do: splitting an
    // array slice into its top-level element ranges, and gating object shape.
    // String-aware (brackets inside quotes don't count) and escape-aware.
    // Ranges index the passed span; nothing is copied or unescaped here —
    // materialization stays with the caller (`jsonUnquote`, decoders).
    //
    // Strictness is deliberate: leading/trailing ASCII whitespace is tolerated,
    // anything else outside the single top-level value rejects (nil). A splitter
    // that silently drops a suffix turns caller slicing bugs into wrong data;
    // fail closed instead (cf. jsmn's strict mode).

    /// Splits a JSON array slice, handing each top-level element byte range to
    /// `body`. `body` returns false to stop early (the shape up to that point is
    /// still validated). Returns true when the slice is exactly one array
    /// (whitespace aside) and the scan completed or was stopped early; false on
    /// a malformed slice. Zero allocation: the embedded-friendly form.
    @discardableResult
    public func forEachJSONArrayElement(
        _ span: StringSpan,
        _ body: (Range<Int>) -> Bool
    ) -> Bool {
        var i = 0
        while i < span.count, isJSONArraySpace(span[i]) { i += 1 }
        guard i < span.count, span[i] == 0x5B else { return false }  // '['
        i += 1
        var depth = 0
        var inStr = false
        var esc = false
        var elemStart: Int?
        while i < span.count {
            let c = span[i]
            if inStr {
                if esc { esc = false } else if c == 0x5C { esc = true } else if c == 0x22 { inStr = false }
            } else if c == 0x22 {
                if elemStart == nil { elemStart = i }
                inStr = true
            } else if c == 0x5B || c == 0x7B {
                if depth == 0, elemStart == nil { elemStart = i }
                depth += 1
            } else if c == 0x5D || c == 0x7D {
                if depth == 0 {
                    if let s = elemStart, !body(s..<i) { return true }
                    return trailingOnlySpace(span, from: i + 1)
                }
                depth -= 1
            } else if c == 0x2C, depth == 0 {
                if let s = elemStart, !body(s..<i) { return true }
                elemStart = nil
            } else if depth == 0, elemStart == nil, !isJSONArraySpace(c) {
                elemStart = i
            }
            i += 1
        }
        return false
    }

    /// Splits a JSON array slice into its top-level element byte ranges.
    /// String-aware and escape-aware; `depth` tracks only real nesting.
    /// Returns nil unless the slice is exactly one array (whitespace aside).
    public func splitJSONArray(_ span: StringSpan) -> [Range<Int>]? {
        var out: [Range<Int>] = []
        let ok = forEachJSONArrayElement(span) { range in
            out.append(range)
            return true
        }
        return ok ? out : nil
    }

    /// Owned-string twin: zero-copy scan, ranges index the argument.
    #if CORE_HAS_HOST_OS || !Embedded
        public func splitJSONArray(_ text: String) -> [Range<Int>]? {
            text.withStringSpan { splitJSONArray($0) }
        }
    #endif

    /// True when the span holds exactly one JSON object (whitespace aside).
    /// Shape gate for dispatching to object decoders; says nothing about the
    /// contents beyond the braces.
    public func isJSONObject(_ span: StringSpan) -> Bool {
        var a = 0
        var b = span.count
        while a < b, isJSONArraySpace(span[a]) { a += 1 }
        while b > a, isJSONArraySpace(span[b - 1]) { b -= 1 }
        return b - a >= 2 && span[a] == 0x7B && span[b - 1] == 0x7D
    }

    /// Owned-string twin.
    #if CORE_HAS_HOST_OS || !Embedded
        public func isJSONObject(_ text: String) -> Bool {
            text.withStringSpan { isJSONObject($0) }
        }
    #endif

    /// ASCII JSON whitespace (space, tab, CR, LF).
    func isJSONArraySpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }

    /// True when everything from `i` on is whitespace (or nothing).
    private func trailingOnlySpace(_ span: StringSpan, from i: Int) -> Bool {
        var j = i
        while j < span.count {
            if !isJSONArraySpace(span[j]) { return false }
            j += 1
        }
        return true
    }

#endif
