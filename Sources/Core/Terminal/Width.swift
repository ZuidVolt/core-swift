#if Terminal
    // Sources/Core/Terminal/Width.swift
    //
    // Reading order: cell measurement, truncation, ANSI stripping, the shared
    // byte-walk helpers and scalar-class tables, then the owned-String twins
    // grouped behind their gate at the end.
    //
    // Byte-walked, never grapheme-segmented: `Character` iteration links
    // grapheme-break tables the embedded stdlib does not ship. Scalar values
    // come from a mechanical UTF-8 decode; width classes are plain integer
    // ranges (link-safe - they are code, not Unicode tables).
    //
    // Width model (one scalar at a time, plus SGR escapes):
    // * East Asian Wide + emoji → 2.
    // * Combining marks and zero-width format chars → 0 (macOS `wcwidth`
    //   reports -1 for ZWNBSP while glibc reports 0, agreeing with us; either
    //   way 0 is layout-correct - it has no visible form).
    // * C0 controls + DEL → 0 (`wcwidth` reports -1/"don't print" on both
    //   macOS and glibc; a width function must answer, and non-advancing is
    //   the truth for layout).
    // * Soft hyphen U+00AD → 1 (macOS `wcwidth` reports -1, glibc reports 1 and
    //   agrees with us; overestimating keeps truncation from overflowing).
    // * Everything else → 1, including unassigned scalars.
    // * `ESC [ ... m` sequences contribute 0. All three walks share one escape
    //   scanner (`skipEscape`), so they cannot disagree: the introducer, `[`
    //   and parameter bytes are dropped, the terminator counts as a normal
    //   unit, an unterminated tail is dropped, and a second `ESC` abandons the
    //   current sequence and restarts parsing AT it (never emitted, keeping
    //   stripping idempotent).
    //
    // `cellWidth(s) == cellWidth(stripANSI(s))` holds for valid UTF-8: every
    // removal is ASCII-only and cannot split a valid sequence. On invalid bytes
    // an escape removal can realign a truncated multibyte head across the gap
    // (pinned in WidthTests); the walks still fail soft - they always terminate
    // with bounded counts.
    //
    // Memory: the span entry points borrow their input and allocate nothing
    // themselves. `truncateToWidth` returns a borrowed sub-span of the same
    // bytes; `stripANSI` writes through a caller-provided sink. Only the
    // owned-String twins at the end produce owned storage.

    extension Terminal {
        // MARK: - Cell measurement

        /// Visible cell width of a span, without allocating. Zero for empty.
        public static func cellWidth(_ span: StringSpan) -> Int {
            var width = 0
            var i = 0
            let count = span.count
            while i < count {
                var b = span[i]
                if b == 0x1B {
                    guard let kept = skipEscape(span, &i) else { continue }
                    b = kept
                }
                if isControlByte(b) {
                    i += 1
                    continue
                }
                let (scalar, next) = decodeScalar(span, i)
                width += scalarCellWidth(scalar)
                i = next
            }
            return width
        }

        // MARK: - Truncation

        /// Longest prefix of `span` fitting in `width` cells, as a borrowed
        /// view (zero allocation). Char-boundary safe by construction (scalar
        /// decode consumes whole sequences); may cut inside a grapheme cluster
        /// (base kept, mark dropped) but never inside a scalar. Dropped escape
        /// bytes ride along inside the slice; a kept terminator is
        /// budget-checked like any other unit. May end inside an escape
        /// sequence: cutting within `ESC [ ...` leaves an unterminated
        /// introducer at the tail - callers that style truncated output should
        /// re-close or strip it. Empty when the first unit does not fit; an
        /// exact fit returns the whole span.
        public static func truncateToWidth(_ span: StringSpan, width: Int) -> StringSpan {
            if span.isEmpty { return span[0..<0] }
            var w = 0
            var i = 0
            let count = span.count
            while i < count {
                var b = span[i]
                if b == 0x1B {
                    guard let kept = skipEscape(span, &i) else { continue }
                    b = kept
                }
                if isControlByte(b) {
                    i += 1
                    continue
                }
                let (scalar, next) = decodeScalar(span, i)
                let uw = scalarCellWidth(scalar)
                if w + uw > width { break }
                w += uw
                i = next
            }
            return span[0..<i]
        }

        // MARK: - ANSI stripping

        /// Strip `ESC [ ... m` (SGR) sequences, keeping everything else
        /// bytewise. A non-`m` terminator keeps its char but drops the
        /// introducer; an unterminated sequence is dropped. A second `ESC`
        /// abandons the current sequence and restarts parsing AT it (never
        /// emitted, so stripped output contains no introducers and stripping
        /// is idempotent). Multibyte content passes through untouched (only
        /// ASCII `ESC`/`[`/`m`/digits/`;` steer the scan).
        ///
        /// Sink form: writes kept bytes to `emit` and allocates nothing itself
        /// (embedded-friendly; the sink decides what storage, if any, it uses).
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
                if let kept = skipEscape(span, &i) {
                    emit(kept)
                    i += 1
                }
            }
        }

        // Array convenience: hosted only. The sink form above is the primary,
        // embedded-friendly entry point; this twin exists for callers that
        // already own an Array buffer and has no Embedded caller in the tree.
        #if CORE_HAS_HOST_OS || !Embedded
            /// Array convenience: appends the stripped bytes to `out`.
            public static func stripANSI(_ span: StringSpan, into out: inout [UInt8]) {
                stripANSI(span) { out.append($0) }
            }
        #endif

        // MARK: - Shared byte-walk helpers

        /// C0 controls and DEL: no visible form, no cursor advance.
        @inline(__always)
        private static func isControlByte(_ b: UInt8) -> Bool {
            b < 0x20 || b == 0x7F
        }

        /// Advances `i` past one `ESC ...` introducer run - the single escape
        /// machine behind `cellWidth`, `truncateToWidth` and `stripANSI`.
        ///
        /// On entry `span[i]` is `ESC`; the introducer, an optional `[` and
        /// parameter bytes (`[`, `;`, digits) are consumed. Returns the byte to
        /// handle as a normal unit (left unconsumed at `i`), or `nil` when the
        /// sequence was fully consumed - closed by `m`, unterminated at end of
        /// input, or abandoned at a second `ESC` (left unconsumed so the caller
        /// restarts at it; the abandoned sequence is never emitted, which keeps
        /// stripping idempotent).
        @inline(__always)
        private static func skipEscape(_ span: StringSpan, _ i: inout Int) -> UInt8? {
            let count = span.count
            i += 1
            if i < count, span[i] == 0x5B { i += 1 }  // '['
            while i < count {
                let c = span[i]
                if c == 0x1B { return nil }  // restart at the fresh introducer
                if c == 0x6D {  // 'm' closes the sequence
                    i += 1
                    return nil
                }
                if c == 0x5B || c == 0x3B || (c >= 0x30 && c <= 0x39) {  // '[', ';', digit
                    i += 1
                    continue
                }
                return c
            }
            return nil
        }

        // MARK: - Scalar classes (private; plain ranges, no Unicode tables)

        /// Cell width of one scalar: 2 for wide, 0 for combining marks and
        /// zero-width formats, 1 otherwise (including unassigned scalars).
        @inline(__always)
        private static func scalarCellWidth(_ v: UInt32) -> Int {
            if isWideScalarValue(v) { return 2 }
            if isCombiningMark(v) || isZeroWidthFormat(v) { return 0 }
            return 1
        }

        /// East Asian Wide + emoji scalars (cell width 2). One contiguous range
        /// per major block family, so no Unicode data table is linked.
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

        // MARK: - Scalar decoding

        /// Mechanical UTF-8 scalar decode. Invalid sequences fail soft: the
        /// offending byte counts as one unit and scanning resumes after it, so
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

        // MARK: - Owned-String conveniences (gated)
        //
        // String/Array conveniences need the full stdlib, so they are grouped
        // here behind `CORE_HAS_HOST_OS || !Embedded`: a host OS (even in an
        // Embedded build) or any full stdlib. This is not the narrower
        // `!Embedded` predicate (full stdlib only, no host-OS escape hatch)
        // that guards other conveniences elsewhere in Core; do not merge them.
        #if CORE_HAS_HOST_OS || !Embedded
            /// Owned-string twin: zero-copy scan, allocates nothing itself.
            public static func cellWidth(_ text: String) -> Int {
                text.withStringSpan { cellWidth($0) }
            }

            /// Owned-string twin: decodes the truncated view into one String.
            public static func truncateToWidth(_ text: String, width: Int) -> String {
                text.withStringSpan { truncateToWidth($0, width: width).toString() }
            }

            /// Owned-string twin: reserves the input's byte count, strips into
            /// that buffer, then decodes it into the result String.
            public static func stripANSI(_ text: String) -> String {
                var out = [UInt8]()
                out.reserveCapacity(text.utf8.count)
                text.withStringSpan { stripANSI($0, into: &out) }
                return String(decoding: out, as: UTF8.self)
            }
        #endif
    }

#endif
