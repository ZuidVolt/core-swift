#if Terminal
    // Sources/Core/Terminal/Width.swift — cell-width measurement and friends.
    //
    // Byte-walked, never grapheme-segmented: `Character` iteration links
    // grapheme-break tables the embedded stdlib does not ship. Scalar values
    // come from a mechanical UTF-8 decode; width classes are plain integer
    // ranges (link-safe — they are code, not Unicode tables).
    //
    // Classes (validated against `wcwidth(3)` under a UTF-8 locale; every
    // remaining mismatch is a deliberate, documented choice):
    // * East Asian Wide + emoji → 2.
    // * Combining marks and zero-width format chars → 0 (macOS `wcwidth`
    //   reports -1 for ZWNBSP while glibc reports 0, agreeing with us; either
    //   way 0 is layout-correct — it has no visible form).
    // * C0/C1 controls + DEL → 0 (`wcwidth` reports -1/"don't print" on both
    //   macOS and glibc; a width function must answer, and non-advancing is
    //   the truth for layout).
    // * Soft hyphen U+00AD → 1 (macOS `wcwidth` reports -1, glibc reports 1 and
    //   agrees with us; overestimating keeps truncation from overflowing).
    // * Everything else → 1, including unassigned scalars.
    // * `ESC [ ... m` sequences contribute 0. Handling mirrors `stripANSI`
    //   exactly: the introducer, `[` and parameter bytes are dropped, the
    //   terminator counts as a normal unit, and an unterminated tail is
    //   dropped. A second `ESC` abandons the current sequence and restarts
    //   parsing AT it (never emitted, keeping stripping idempotent).
    // `cellWidth(s) == cellWidth(stripANSI(s))` holds for valid UTF-8: every
    // removal is ASCII-only and cannot split a valid sequence. On invalid
    // bytes an escape removal can realign a truncated multibyte head across
    // the gap (pinned in WidthTests); both walks still fail soft — they
    // always terminate with bounded counts.

    extension Terminal {
        /// Visible cell width of a span, without allocating. Zero for empty.
        public static func cellWidth(_ span: StringSpan) -> Int {
            var width = 0
            var i = 0
            let count = span.count
            while i < count {
                var b = span[i]
                if b == 0x1B {
                    // Mirrors stripANSI: introducer, `[` and parameters are
                    // dropped; the terminator is counted as a normal unit below;
                    // an unterminated tail is dropped (never swallowed past end);
                    // a second ESC restarts parsing AT it (never counted, so the
                    // invariant with stripANSI holds by construction).
                    i += 1
                    if i < count, span[i] == 0x5B { i += 1 }
                    var kept = false
                    while i < count {
                        let c = span[i]
                        if c == 0x1B { break }  // restart: reprocess as fresh introducer
                        if c == 0x6D {
                            i += 1
                            break
                        }  // 'm': dropped
                        if c == 0x5B || c == 0x3B || (c >= 0x30 && c <= 0x39) {
                            i += 1
                            continue
                        }
                        kept = true
                        break
                    }
                    if !kept { continue }
                    b = span[i]
                }
                if b < 0x20 || b == 0x7F {
                    i += 1
                    continue
                }
                let (scalar, next) = decodeScalar(span, i)
                if isWideScalarValue(scalar) {
                    width += 2
                } else if !isCombiningMark(scalar), !isZeroWidthFormat(scalar) {
                    width += 1
                }
                i = next
            }
            return width
        }

        /// Owned-string twin: zero-copy scan, allocates nothing itself.
        #if CORE_HAS_HOST_OS || !Embedded
            public static func cellWidth(_ text: String) -> Int {
                text.withStringSpan { cellWidth($0) }
            }
        #endif

        /// Longest prefix of `span` fitting in `width` cells, as a borrowed
        /// view (zero allocation). Char-boundary safe by construction (scalar
        /// decode consumes whole sequences); may cut inside a grapheme cluster
        /// (base kept, mark dropped) but never inside a scalar. Dropped escape
        /// bytes ride along inside the slice; a kept terminator is
        /// budget-checked like any other unit. May end inside an escape
        /// sequence: cutting within `ESC [ ...` leaves an unterminated
        /// introducer at the tail — callers that style truncated output should
        /// re-close or strip it. Empty when the first unit does not fit; exact
        /// fit returns the whole span.
        public static func truncateToWidth(_ span: StringSpan, width: Int) -> StringSpan {
            if span.isEmpty { return span[0..<0] }
            var w = 0
            var i = 0
            let count = span.count
            while i < count {
                var b = span[i]
                if b == 0x1B {
                    // Same machine as cellWidth (and stripANSI): dropped bytes
                    // ride along free inside the slice; a kept terminator is
                    // budget-checked as a normal unit below; an unterminated
                    // tail ends the walk at end-of-input (never past it); a
                    // second ESC restarts parsing AT it.
                    i += 1
                    if i < count, span[i] == 0x5B { i += 1 }
                    var kept = false
                    while i < count {
                        let c = span[i]
                        if c == 0x1B { break }  // restart: reprocess as fresh introducer
                        if c == 0x6D {
                            i += 1
                            break
                        }  // 'm': dropped
                        if c == 0x5B || c == 0x3B || (c >= 0x30 && c <= 0x39) {
                            i += 1
                            continue
                        }
                        kept = true
                        break
                    }
                    if !kept { continue }
                    b = span[i]
                }
                if b < 0x20 || b == 0x7F {
                    i += 1
                    continue
                }
                let (scalar, next) = decodeScalar(span, i)
                let uw: Int
                if isWideScalarValue(scalar) {
                    uw = 2
                } else if isCombiningMark(scalar) || isZeroWidthFormat(scalar) {
                    uw = 0
                } else {
                    uw = 1
                }
                if w + uw > width { break }
                w += uw
                i = next
            }
            return span[0..<i]
        }

        /// Owned-string twin: decodes the truncated view.
        #if CORE_HAS_HOST_OS || !Embedded
            public static func truncateToWidth(_ text: String, width: Int) -> String {
                text.withStringSpan { truncateToWidth($0, width: width).toString() }
            }
        #endif

        /// Strip `ESC [ ... m` (SGR) sequences, keeping everything else bytewise.
        /// A non-`m` terminator keeps its char but drops the introducer; an
        /// unterminated sequence is dropped. A second `ESC` abandons the current
        /// sequence and restarts parsing AT it (never emitted, so stripped
        /// output contains no introducers and stripping is idempotent).
        /// Multibyte content passes through untouched (only ASCII `ESC`/`[`/`m`/
        /// digits/`;` steer the scan).
        /// Sink form: strips into any byte consumer (embedded-friendly).
        public static func stripANSI(_ span: StringSpan, _ emit: (UInt8) -> Void) {
            var i = 0
            let count = span.count
            while i < count {
                let b = span[i]
                if b != 0x1B {
                    emit(b)
                    i += 1
                    continue
                }
                i += 1
                if i < count, span[i] == 0x5B { i += 1 }
                var closed = false
                while i < count {
                    let c = span[i]
                    if c == 0x1B { break }  // restart: reprocess as fresh introducer
                    if c == 0x6D {  // 'm'
                        closed = true
                        i += 1
                        break
                    }
                    if !(c == 0x5B || c == 0x3B || (c >= 0x30 && c <= 0x39)) {
                        emit(c)
                        i += 1
                        break
                    }
                    i += 1
                }
                if !closed { continue }
            }
        }

        public static func stripANSI(_ span: StringSpan, into out: inout [UInt8]) {
            stripANSI(span) { out.append($0) }
        }

        /// Owned-string twin.
        #if CORE_HAS_HOST_OS || !Embedded
            public static func stripANSI(_ text: String) -> String {
                var out = [UInt8]()
                out.reserveCapacity(text.utf8.count)
                text.withStringSpan { stripANSI($0, into: &out) }
                return String(decoding: out, as: UTF8.self)
            }
        #endif

        // MARK: - Scalar classes (private; plain ranges, no Unicode tables)

        /// East Asian Wide + emoji scalars (cell width 2).
        private static func isWideScalarValue(_ v: UInt32) -> Bool {
            (v >= 0x1100 && v <= 0x115F) || (v >= 0x2E80 && v <= 0xA4CF) || (v >= 0xAC00 && v <= 0xD7A3)
                || (v >= 0xF900 && v <= 0xFAFF) || (v >= 0xFE30 && v <= 0xFE4F) || (v >= 0xFF00 && v <= 0xFFEF)
                || (v >= 0x1F300 && v <= 0x1FAFF) || (v >= 0x20000 && v <= 0x3FFFD)
        }

        /// Combining marks (cell width 0): Mn blocks covering the vast majority
        /// of real-world combining usage. Validated against `wcwidth` (0) on the
        /// corpus; exotic blocks outside these ranges count 1 (documented gap,
        /// extend on `wcwidth` evidence, never on vibes).
        private static func isCombiningMark(_ v: UInt32) -> Bool {
            (v >= 0x0300 && v <= 0x036F) || (v >= 0x1AB0 && v <= 0x1AFF) || (v >= 0x1DC0 && v <= 0x1DFF)
                || (v >= 0x20D0 && v <= 0x20FF) || (v >= 0xFE20 && v <= 0xFE2F)
        }

        /// Zero-width format characters (cell width 0): ZWSP/ZWNJ/ZWJ, word
        /// joiner, ZWNBSP. (Deviates from `wcwidth` on ZWNBSP, which reports -1:
        /// it has no visible form, so 0 is the layout-correct answer.)
        private static func isZeroWidthFormat(_ v: UInt32) -> Bool {
            (v >= 0x200B && v <= 0x200D) || v == 0x2060 || v == 0xFEFF
        }

        /// Mechanical UTF-8 scalar decode. Invalid sequences fail soft: the
        /// offending byte counts as width 1 and scanning resumes after it, so
        /// foreign bytes can never trap or stall the walk.
        internal static func decodeScalar(_ span: StringSpan, _ i: Int) -> (UInt32, Int) {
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
    }

#endif
