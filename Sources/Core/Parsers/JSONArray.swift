#if Parsers
    // Sources/Core/Parsers/JSONArray.swift — array splitting and shape gates.
    //
    // Span-level JSON scanning that `MicroJSONReader` does not do: splitting an
    // array slice into its top-level element ranges, and gating object shape.
    //
    // Memory: everything here works on a borrowed `StringSpan`. Ranges index
    // the argument's bytes; nothing is copied or unescaped - materialization
    // stays with the caller (`jsonUnquote`, decoders).
    //
    // Strictness is deliberate: leading/trailing ASCII whitespace is tolerated,
    // anything else outside the single top-level value rejects (nil). A splitter
    // that silently drops a suffix turns caller slicing bugs into wrong data;
    // fail closed instead (cf. jsmn's strict mode).

    // MARK: - Element splitting (callback, zero allocation)

    /// Splits a JSON array slice, handing each top-level element's byte range
    /// to `body`. `body` returns false to stop early.
    ///
    /// Returns true when `span` holds exactly one array (whitespace aside) and
    /// the scan completed or was stopped early by `body`; false when the slice
    /// is malformed. Stopping early skips validation of the remainder: only the
    /// scanned prefix is known to be well formed.
    ///
    /// Zero allocation: `span` is borrowed, elements are passed as
    /// `Range<Int>` offsets into it, and no bytes are copied.
    ///
    /// Scan state:
    /// - `depth` counts real nesting only. Outside a string, `[` and `{`
    ///   increment it and `]` and `}` decrement it; bracket kinds are not
    ///   matched against each other (this is a shape gate, not a validator).
    ///   Brackets inside a string are text and never change `depth`.
    /// - `inString`/`escaped` track string literals. A `"` toggles the string;
    ///   inside it, `\` escapes exactly the next byte, so `\"` does not end the
    ///   string and `\\` does not escape the quote after it. Escapes are not
    ///   validated or decoded here.
    /// - `elementStart` is the first non-space byte of the current top-level
    ///   element, or nil between elements.
    ///
    /// At `depth == 0` a comma closes the current element and a closing bracket
    /// closes the array. Element ranges run from the first non-space byte to
    /// the separator, so they may include trailing whitespace but never leading
    /// whitespace. Empty elements are skipped rather than reported: `[,]` and
    /// `[1,]` are accepted and yield no range for the empty slot.
    @discardableResult
    public func forEachJSONArrayElement(
        _ span: StringSpan,
        _ body: (Range<Int>) -> Bool
    ) -> Bool {
        var i = 0
        while i < span.count, isJSONArraySpace(span[i]) { i += 1 }
        guard i < span.count, span[i] == UInt8(ascii: "[") else { return false }
        i += 1

        var depth = 0
        var inString = false
        var escaped = false
        var elementStart: Int?

        while i < span.count {
            let c = span[i]

            if inString {
                // An escape covers exactly one byte, whatever it is.
                if escaped {
                    escaped = false
                } else if c == UInt8(ascii: "\\") {
                    escaped = true
                } else if c == UInt8(ascii: "\"") {
                    inString = false
                }
            } else if c == UInt8(ascii: "\"") {
                if elementStart == nil { elementStart = i }
                inString = true
            } else if c == UInt8(ascii: "[") || c == UInt8(ascii: "{") {
                if depth == 0, elementStart == nil { elementStart = i }
                depth += 1
            } else if c == UInt8(ascii: "]") || c == UInt8(ascii: "}") {
                if depth == 0 {
                    if let start = elementStart, !body(start..<i) { return true }
                    return trailingOnlySpace(span, from: i + 1)
                }
                depth -= 1
            } else if c == UInt8(ascii: ","), depth == 0 {
                if let start = elementStart, !body(start..<i) { return true }
                elementStart = nil
            } else if depth == 0, elementStart == nil, !isJSONArraySpace(c) {
                elementStart = i
            }

            i += 1
        }
        // Ran out of bytes: unterminated array or string.
        return false
    }

    // MARK: - Array door

    /// Splits a JSON array slice into its top-level element byte ranges.
    /// Returns nil unless the slice is exactly one array (whitespace aside).
    public func splitJSONArray(_ span: StringSpan) -> [Range<Int>]? {
        var out: [Range<Int>] = []
        let ok = forEachJSONArrayElement(span) { range in
            out.append(range)
            return true
        }
        return ok ? out : nil
    }

    // MARK: - Object shape gate

    /// True when the span holds exactly one JSON object (whitespace aside).
    ///
    /// Shape gate for dispatching to object decoders: it only trims ASCII
    /// whitespace and checks that the outermost bytes are `{` and `}`. The
    /// interior, brace balance and contents are not validated.
    public func isJSONObject(_ span: StringSpan) -> Bool {
        var start = 0
        var end = span.count
        while start < end, isJSONArraySpace(span[start]) { start += 1 }
        while end > start, isJSONArraySpace(span[end - 1]) { end -= 1 }
        return end - start >= 2 && span[start] == UInt8(ascii: "{")
            && span[end - 1] == UInt8(ascii: "}")
    }

    // MARK: - Whitespace helpers

    /// ASCII JSON whitespace (space, tab, CR, LF).
    func isJSONArraySpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }

    /// True when everything from `index` on is whitespace (or nothing).
    private func trailingOnlySpace(_ span: StringSpan, from index: Int) -> Bool {
        var j = index
        while j < span.count {
            if !isJSONArraySpace(span[j]) { return false }
            j += 1
        }
        return true
    }

    // MARK: - Owned-String twins

    // Gated on `CORE_HAS_HOST_OS || !Embedded` ("host OS or full stdlib"), the
    // same predicate as `String.withStringSpan` (StringSpan+Bridge.swift).
    // This is not `!Embedded` alone ("full stdlib"): the twins need the
    // standard library's String machinery, which Embedded builds may omit.
    #if CORE_HAS_HOST_OS || !Embedded
        /// Owned-string twin of the span splitter: zero-copy scan, ranges index
        /// the UTF-8 bytes of `text`.
        public func splitJSONArray(_ text: String) -> [Range<Int>]? {
            text.withStringSpan { splitJSONArray($0) }
        }

        /// Owned-string twin of the object shape gate.
        public func isJSONObject(_ text: String) -> Bool {
            text.withStringSpan { isJSONObject($0) }
        }
    #endif

#endif
