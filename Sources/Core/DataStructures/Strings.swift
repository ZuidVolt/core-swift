// Sources/Core/DataStructures/Strings.swift — String-level span conveniences.
#if CORE_HAS_HOST_OS || !Embedded
    //
    // Owned-`String` conveniences over the `StringSpan` machinery: trimming,
    // literal replacement, line splitting, searching, ASCII lowering, UTF-8
    // decoding, tail-keeping, and ASCII byte classification. Promoted from the
    // Dugite/yt-local `Text.swift`/`Strings.swift` twins (byte-identical kernels,
    // now one copy). Behavior is total and Foundation-free; hot loops should use
    // `StringSpan` directly (the `forEachLine` scoped walker is the bridge).
    //
    // Memory: every function retains at most its output plus one working buffer
    // (replace) or no working buffer at all (trim/split-walk). The unbounded
    // `replacingOccurrences` grows its byte buffer geometrically (transient peak
    // ~= 2x final); the `maxBytes` twin fails closed with `nil` instead. See
    // `Benchmarks/main.swift` ("strings" section) for measured numbers.

    // MARK: - Trimming

    extension String {
        /// Owned trim without Foundation. Predicate form only (Foundation's `in:`
        /// overload is a different function — always pass `where:`).
        /// Single slice: no per-character copying (a `removeFirst` loop would be
        /// O(n^2)). Grapheme-correct; ASCII-only inputs never segment (scan is
        /// over `Character`, but boundary search short-circuits).
        ///
        /// Hosted-only: `Character` iteration links grapheme-break tables the
        /// embedded stdlib does not ship (verified: linking an embedded binary
        /// that calls this fails on undefined `__swift_stdlib_getGrapheme*`
        /// symbols). Embedded callers trim spans or use `trimmedWhitespace()`.
        #if !Embedded
            public func trimmingCharacters(where isTrim: (Character) -> Bool) -> String {
                // Bounds first, single slice: removeFirst in a loop is O(n^2).
                // Spelled with guard-let: `}?? endIndex` (no space before `??`)
                // lexes as postfix `?` + prefix `?`, not `??`, on every toolchain —
                // always space `??` after a closure brace. Guard-let sidesteps it.
                guard let start = firstIndex(where: { !isTrim($0) }) else { return "" }
                let end = lastIndex { !isTrim($0) }.map { index(after: $0) } ?? start
                guard start < end else { return "" }
                return String(self[start..<end])
            }
        #endif

        /// ASCII whitespace trim via Core spans (space, tab, CR, LF, FF).
        /// Zero-copy scan; allocates only the result.
        public func trimmedWhitespace() -> String {
            withStringSpan { $0.trimWhitespace().toString() }
        }

        /// Pad a cell width with spaces. Width is in CELLS, not characters:
        /// padding CJK/emoji text by `.count` under-pads. Alignment names the
        /// TEXT side (`.left` pads on the right; `.right` pads on the left).
        /// Returns `self` when already wide enough (never truncates).
        public enum PadAlignment: Sendable {
            case left
            case right
        }

        #if Terminal
            public func padded(toCellWidth width: Int, align: PadAlignment) -> String {
                let w = Terminal.cellWidth(self)
                if w >= width { return self }
                let pad = String(repeating: " ", count: width - w)
                switch align {
                case .left: return self + pad
                case .right: return pad + self
                }
            }
        #endif
    }

    #if !Embedded
        extension Substring {
            /// Same predicate trim for `split()` output (Foundation covered both via
            /// `StringProtocol`; without it each concrete type needs its own).
            /// Hosted-only with the `String` twin it delegates to.
            public func trimmingCharacters(where isTrim: (Character) -> Bool) -> String {
                String(self).trimmingCharacters(where: isTrim)
            }
        }
    #endif

    // MARK: - Literal replacement

    extension String {
        /// Literal (non-regex) replacement over Core spans (SIMD-assisted search).
        /// Empty needle matches nothing and returns `self` (Foundation inserts at
        /// boundaries — deliberate divergence, pinned by test). Single pass: the
        /// replacement is never rescanned (so `replace("aa","a","aa")` terminates
        /// with `"aaaa"`). One byte buffer + one decode; no per-match `String`
        /// appends (measured ~2x over the naive `+=` loop on 1MB/500k-match
        /// input; see Benchmarks).
        public func replacingOccurrences(of needle: String, with replacement: String) -> String {
            // Non-nil by construction: the only nil path in the shared body is
            // exceeding the cap, and the cap here is `.max` — outputs are
            // address-space bounded, and the guards are written in subtraction
            // form (`need <= maxBytes - out.count`, with `out.count <= maxBytes`
            // invariant) so they cannot overflow into a false negative.
            replacingOccurrences(of: needle, with: replacement, maxBytes: .max)!
        }

        /// Bounded twin: fails closed with `nil` when the result would exceed
        /// `maxBytes` (embedded shape). Retention is capped at exactly
        /// `maxBytes`; transient peak stays ~= 2x from geometric growth. A cap
        /// that exactly fits still succeeds. This is the single implementation;
        /// the unbounded twin above delegates with `maxBytes: .max`.
        public func replacingOccurrences(
            of needle: String, with replacement: String, maxBytes: Int
        ) -> String? {
            guard !needle.isEmpty else { return self }
            let replBytes = Array(replacement.utf8)
            return withStringSpan { h in
                needle.withStringSpan { n -> String? in
                    var out = [UInt8]()
                    out.reserveCapacity(min(h.count, maxBytes))
                    var base = 0
                    while base < h.count {
                        let window = h.dropFirst(base)
                        guard let at = window.firstIndex(of: n) else {
                            let rest = window.count
                            guard rest <= maxBytes - out.count else { return nil }
                            window.withUnsafeBufferPointer { out.append(contentsOf: $0) }
                            break
                        }
                        let piece = window.prefix(at)
                        let need = piece.count + replBytes.count
                        guard need <= maxBytes - out.count else { return nil }
                        piece.withUnsafeBufferPointer { out.append(contentsOf: $0) }
                        out.append(contentsOf: replBytes)
                        base += at + n.count
                    }
                    return String(decoding: out, as: UTF8.self)
                }
            }
        }
    }

    // MARK: - Line splitting

    extension String {
        /// Split keeping byte offsets: `[(line, byteOffset)]` for `\n` (and lone
        /// `\r`) separators; `\r\n` counts as one separator. Trailing line
        /// without newline is kept; empty input yields one empty line. Lines are
        /// decoded per piece (each piece is char-boundary aligned by
        /// construction). Collects via `forEachLine`, so there is exactly one
        /// tested walk.
        @diagnose(
            ReturnTypeImplicitCopy, as: ignored,
            reason: "Scripting convenience; forEachLine scoped walker is the hot-path twin")
        public func splitLines() -> [(line: String, byteOffset: Int)] {
            // Labeled element type throughout: converting between labeled and
            // unlabeled tuples is a cast Embedded Swift cannot do.
            var out: [(line: String, byteOffset: Int)] = []
            forEachLine { span, off in out.append((span.toString(), off)) }
            return out
        }

        /// Scoped line walk: no input copy, no array, no per-line `String`
        /// unless the body makes one. Measured ~7x over materializing 58k lines
        /// when the caller only inspects (see Benchmarks). The spans borrow the
        /// string for the call; they must not escape `body`.
        public func forEachLine<E: Error>(_ body: (StringSpan, Int) throws(E) -> Void) rethrows {
            try withStringSpan { h in
                var start = 0
                var i = 0
                while i < h.count {
                    let b = h[i]
                    if b == UInt8(ascii: "\n") || b == UInt8(ascii: "\r") {
                        try body(h[start..<i], start)
                        if b == UInt8(ascii: "\r"), i + 1 < h.count, h[i + 1] == UInt8(ascii: "\n") {
                            i += 1
                        }
                        i += 1
                        start = i
                    } else {
                        i += 1
                    }
                }
                try body(h[start..<h.count], start)
            }
        }
    }

    // MARK: - Searching (free functions; methods would collide with Foundation)

    /// Substring test without Foundation (`String.contains(String)` is one).
    /// Empty needle is always found.
    public func strContains(_ haystack: String, needle: String) -> Bool {
        if needle.isEmpty { return true }
        return haystack.withStringSpan { h in
            needle.withStringSpan { n in
                h.contains(n)
            }
        }
    }

    /// First range of a literal needle without Foundation (`String.range(of:)`
    /// needs it). Character-wise walk (Unicode-correct; byte offsets cannot index
    /// `String` with multibyte content before the match). Empty needle matches at
    /// `start` (or `startIndex`) — always found. This deliberately differs from
    /// Foundation, whose `range(of: "")` reports not-found while its own
    /// `contains("")` is true; ours agrees with our `strContains` instead
    /// (same-module coherence beats cross-framework mimicry). Pinned by test.
    #if !Embedded
        /// Hosted-only: the scan walks `Character`s, which links grapheme-break
        /// tables the embedded stdlib does not ship (same verified failure as
        /// `trimmingCharacters`). Embedded callers use `strContains` for existence
        /// or `StringSpan.firstIndex(of:)` for byte positions.
        public func rangeOfString(
            _ needle: String, in haystack: String, from start: String.Index? = nil
        ) -> Range<String.Index>? {
            if needle.isEmpty {
                let s = start ?? haystack.startIndex
                return s..<s
            }
            var from = start ?? haystack.startIndex
            while from < haystack.endIndex {
                var hi = from
                var ni = needle.startIndex
                while hi < haystack.endIndex, ni < needle.endIndex, haystack[hi] == needle[ni] {
                    hi = haystack.index(after: hi)
                    ni = needle.index(after: ni)
                }
                if ni == needle.endIndex { return from..<hi }
                from = haystack.index(after: from)
            }
            return nil
        }
    #endif

    // MARK: - ASCII + decoding + tail

    /// Lowercase ASCII copy without Foundation (identifier/keyword matching).
    /// Non-ASCII bytes pass through untouched.
    public func asciiLower(_ s: String) -> String {
        String(decoding: s.utf8.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 }, as: UTF8.self)
    }

    /// Uppercase ASCII copy without Foundation (identifier/keyword matching).
    /// Non-ASCII bytes pass through untouched.
    public func asciiUpper(_ s: String) -> String {
        String(decoding: s.utf8.map { $0 >= 97 && $0 <= 122 ? $0 - 32 : $0 }, as: UTF8.self)
    }

    // MARK: - ASCII byte classification

    extension UInt8 {
        /// ASCII decimal digit (`0`–`9`). Bytes >= 0x80 are never digits.
        public var isASCIIDigit: Bool { self >= UInt8(ascii: "0") && self <= UInt8(ascii: "9") }
        /// ASCII letter (`A`–`Z`, `a`–`z`). Bytes >= 0x80 are never letters.
        public var isASCIILetter: Bool {
            (self >= UInt8(ascii: "A") && self <= UInt8(ascii: "Z"))
                || (self >= UInt8(ascii: "a") && self <= UInt8(ascii: "z"))
        }
    }

    /// Decodes one UTF-8 scalar from `span` starting at `i`, returning `(scalar, nextIndex)`.
    /// Invalid sequences advance by 1 byte and return that raw byte.
    internal func decodeUTF8Scalar(_ span: StringSpan, _ i: Int) -> (UInt32, Int) {
        let count = span.count
        let b0 = UInt32(span[i])
        if b0 < 0x80 { return (b0, i + 1) }
        if b0 < 0xC2 || i + 1 >= count { return (b0, i + 1) }
        let b1 = UInt32(span[i + 1])
        if b0 < 0xE0 {
            if b1 & 0xC0 != 0x80 { return (b0, i + 1) }
            return (((b0 & 0x1F) << 6) | (b1 & 0x3F), i + 2)
        }
        if i + 2 >= count { return (b0, i + 1) }
        let b2 = UInt32(span[i + 2])
        if b0 < 0xF0 {
            if b1 & 0xC0 != 0x80 || b2 & 0xC0 != 0x80 { return (b0, i + 1) }
            return (((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F), i + 3)
        }
        if i + 3 >= count { return (b0, i + 1) }
        let b3 = UInt32(span[i + 3])
        if b0 < 0xF5, b1 & 0xC0 == 0x80, b2 & 0xC0 == 0x80, b3 & 0xC0 == 0x80 {
            return (
                ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F), i + 4
            )
        }
        return (b0, i + 1)
    }

#endif

/// Hex digit value (`0`–`15`), or `nil` for non-hex bytes. Single lookup
/// shared by JSON `\u` escapes, URL percent-decoding, and anywhere else hex
/// digits appear — one table-less range check instead of N copies.
@inlinable
internal func hexValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
    default: return nil
    }
}

/// Hex ASCII byte for a `0`–`15` nibble. `uppercase` selects the wire
/// convention: uppercase for URL percent-encoding (RFC 3986 §2.1 recommends
/// uppercase), lowercase for JSON `\u` escapes and diagnostics. Caller
/// guarantees `value < 16`; out-of-range input wraps instead of trapping.
@inlinable
internal func hexNibble(_ value: UInt8, uppercase: Bool) -> UInt8 {
    let base: UInt8 = value < 10 ? UInt8(ascii: "0") : (uppercase ? UInt8(ascii: "A") : UInt8(ascii: "a"))
    return base &+ (value < 10 ? value : value &- 10)
}
