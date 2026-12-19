// Tests/Core/Terminal/WidthTests.swift — cell measurement, validated vectors.
//
// `cellWidth` matches `wcwidth(3)` on the corpus below (vectors vetted by
// running the differential under a UTF-8 locale; hardcoded here so tests
// never depend on process-global locale). Deliberate divergences from
// `wcwidth`, each pinned: C0/C1 + DEL count 0 (wcwidth says "don't print";
// a width function must answer, and non-advancing is the truth), ZWNBSP
// counts 0 (wcwidth says -1; it has no visible form, so 0 is layout-correct),
// soft hyphen counts 1 (it has a visible form; overestimating keeps
// truncation from overflowing).
import Core
import Foundation
import Testing

@Suite("Terminal Width")
struct WidthTests {
    @Test("matches wcwidth on the vetted vector set")
    func vettedVectors() throws {
        // (scalar, expected cells). ASCII, CJK wide, emoji wide, combining
        // marks (0), zero-width formats (0), controls (0), soft hyphen (1).
        let rows: [(UInt32, Int)] = [
            (0x41, 1), (0x7E, 1), (0x20, 1),
            (0x4E2D, 2), (0x3042, 2), (0xAC00, 2), (0x1F600, 2), (0x1F300, 2),
            (0x0301, 0), (0x20D0, 0),
            (0x200B, 0), (0x200C, 0), (0x2060, 0), (0xFEFF, 0),
            (0x00AD, 1),
            (0x00, 0), (0x09, 0), (0x1B, 0), (0x7F, 0),
        ]
        for (v, want) in rows {
            var s = ""
            s.unicodeScalars.append(Unicode.Scalar(v)!)
            #expect(Terminal.cellWidth(s) == want, "U+\(String(v, radix: 16))")
        }
    }

    @Test("SGR sequences contribute zero; terminator kept like stripANSI")
    func escapeWidths() throws {
        #expect(Terminal.cellWidth("\u{1B}[31mhi\u{1B}[0m") == 2)
        #expect(Terminal.cellWidth("\u{1B}[1;32mok") == 2)
        #expect(Terminal.cellWidth("plain") == 5)
        // Non-`m` terminator: introducer + params dropped, terminator kept
        // (same machine as stripANSI: "aXb" → 3).
        #expect(Terminal.cellWidth("a\u{1B}[2Xb") == 3)
        // Bare `ESC m`: introducer dropped with the closer.
        #expect(Terminal.cellWidth("a\u{1B}m") == 1)
        // Unterminated sequence is dropped, never counted.
        #expect(Terminal.cellWidth("ab\u{1B}[31") == 2)
    }

    @Test("cellWidth agrees with width-of-stripped on every input")
    func stripWidthInvariant() throws {
        let corpus = ["", "plain", "\u{1B}[31mhi\u{1B}[0m", "\u{1B}[1;32mok", "日本語",
            "a\u{1B}[31m\u{65E5}\u{1B}[0mb", "a\u{1B}[2Xb", "ab\u{1B}[31", "\u{1B}", "\u{1B}[",
            "a\u{1B}m", "x\u{1B}Py\u{1B}\\z", "\u{1B}[38;5;200mQ", "é over e"]
        for s in corpus {
            #expect(Terminal.cellWidth(s) == Terminal.cellWidth(Terminal.stripANSI(s)), "\(s.debugDescription)")
        }
    }

    @Test("stripANSI removes SGR, keeps everything else byte-identical")
    func stripTables() throws {
        #expect(Terminal.stripANSI("\u{1B}[31mhi\u{1B}[0m") == "hi")
        #expect(Terminal.stripANSI("plain") == "plain")
        #expect(Terminal.stripANSI("") == "")
        #expect(Terminal.stripANSI("\u{1B}[1;32mok") == "ok")
        #expect(Terminal.stripANSI("日本語") == "日本語")
        let mixed = "a\u{1B}[31m\u{65E5}\u{1B}[0mb"
        #expect(Terminal.stripANSI(mixed) == "a\u{65E5}b")
    }

    @Test("stripANSI matches a regex implementation")
    func stripDifferential() throws {
        let re = try NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*m")
        let corpus = ["", "plain", "\u{1B}[31mhi\u{1B}[0m", "\u{1B}[1;32mok", "日本語",
            "a\u{1B}[31m\u{65E5}\u{1B}[0mb", "\u{1B}[31m"]
        for s in corpus {
            let range = NSRange(s.startIndex..., in: s)
            let want = re.stringByReplacingMatches(in: s, range: range, withTemplate: "")
            #expect(Terminal.stripANSI(s) == want)
        }
    }

    @Test("truncateToWidth keeps byte extents, never splits a scalar")
    func truncateAgreement() throws {
        let corpus = ["", "hello", "日本語テスト", "a\u{1B}[31mbcd", "x", "é over e"]
        for s in corpus {
            for width in [0, 1, 2, 3, 5, 8, 100] {
                let span = s.withStringSpan { Terminal.truncateToWidth($0, width: width).toString() }
                #expect(Terminal.truncateToWidth(s, width: width) == span)
                let got = Terminal.truncateToWidth(s, width: width)
                #expect(Terminal.cellWidth(got) <= width)
                // Prefix property: the result is a byte-prefix of the input
                // (truncation never reorders or invents bytes).
                #expect(Array(got.utf8) == Array(s.utf8.prefix(got.utf8.count)))
            }
        }
        #expect(Terminal.truncateToWidth("hello", width: 5) == "hello")
        #expect(Terminal.truncateToWidth("hello", width: 0) == "")
        #expect(Terminal.truncateToWidth("", width: 3) == "")
        // First unit wider than the budget yields empty, not overflow.
        #expect(Terminal.truncateToWidth("日本", width: 1) == "")
        #expect(Terminal.truncateToWidth("日本", width: 2) == "日")
        // ANSI codes ride along free (zero width, kept in the slice).
        #expect(Terminal.truncateToWidth("a\u{1B}[31mb", width: 1) == "a\u{1B}[31m")
    }

    @Test("unterminated escapes never trap: walk ends at end-of-input")
    func truncateUnterminated() throws {
        // Regression: the old consume-to-`m` walk overshot `count` and
        // trapped in StringSpan (precondition: range out of bounds).
        #expect(Terminal.truncateToWidth("ab\u{1B}[31", width: 100) == "ab\u{1B}[31")
        #expect(Terminal.truncateToWidth("ab\u{1B}[", width: 100) == "ab\u{1B}[")
        #expect(Terminal.truncateToWidth("ab\u{1B}", width: 100) == "ab\u{1B}")
        // A kept terminator is budget-checked like any other unit.
        #expect(Terminal.truncateToWidth("a\u{1B}[2Xb", width: 2) == "a\u{1B}[2X")
        #expect(Terminal.cellWidth(Terminal.truncateToWidth("a\u{1B}[2Xb", width: 2)) <= 2)
    }

    @Test("escape removal can realign invalid multibyte heads: boundary pinned")
    func invalidRealignmentBoundary() throws {
        // `E2 82` is a truncated head; the ESC breaks it in the direct
        // pass (2 cells), but stripping removes the ESC so the head merges
        // with the following continuation (1 cell). The equality invariant
        // `width(s) == width(strip(s))` holds for valid UTF-8 (ASCII removals
        // cannot split a valid sequence); invalid bytes are only guaranteed
        // termination and boundedness. Minimized from a 468-byte fuzzer find.
        let bytes: [UInt8] = [0xE2, 0x82, 0x1B, 0x80]
        let w = bytes.withUnsafeBufferPointer { buf in
            Terminal.cellWidth(StringSpan(Span(_unsafeElements: buf)))
        }
        var stripped = [UInt8]()
        bytes.withUnsafeBufferPointer { buf in
            Terminal.stripANSI(StringSpan(Span(_unsafeElements: buf))) { stripped.append($0) }
        }
        #expect(w == 3)
        #expect(stripped == [0xE2, 0x82, 0x80])
        let sw = stripped.withUnsafeBufferPointer { buf in
            Terminal.cellWidth(StringSpan(Span(_unsafeElements: buf)))
        }
        #expect(sw == 1)
    }

    @Test("array convenience agrees with the sink form")
    func arrayConvenienceAgrees() throws {
        // `into:` is the hosted twin of the sink; both must strip identically.
        let corpus = ["", "plain", "\u{1B}[31mhi\u{1B}[0m", "日本語", "a\u{1B}[2Xb", "ab\u{1B}[31"]
        for s in corpus {
            var want = [UInt8]()
            var got = [UInt8]()
            s.withStringSpan { span in
                Terminal.stripANSI(span) { want.append($0) }
                Terminal.stripANSI(span, into: &got)
            }
            #expect(got == want, "\(s.debugDescription)")
        }
    }

    @Test("foreign bytes fail soft: counted, never trapped, always advancing")
    func invalidUTF8() throws {
        // Lone continuation, truncated multi-byte heads, overlongs, 0xFF.
        // Each offending byte counts 1 and scanning advances past it.
        let cases: [([UInt8], Int)] = [
            ([0x80], 1),
            ([0xE2, 0x82], 2),
            ([0xC0, 0xAF], 2),
            ([0xFF], 1),
            ([0x61, 0x80, 0x62], 3),
            ([0xF0, 0x9F, 0x98, 0x80], 2),  // valid emoji scalar → wide
        ]
        for (bytes, want) in cases {
            let got = bytes.withUnsafeBufferPointer { buf in
                Terminal.cellWidth(StringSpan(Span(_unsafeElements: buf)))
            }
            #expect(got == want)
        }
    }
}
