// Tests/Core/Terminal/TerminalProperties.swift — property tests + byte fuzz.
//
// The example-based goldens in WidthTests/ProgressTests pin exact outputs;
// these properties pin the LAWS those outputs obey, over randomized inputs
// including malformed escapes and invalid UTF-8. The byte generator is
// deliberately hostile (stray ESC, unterminated sequences, lone
// continuations, overlongs): every walk in Width.swift must terminate,
// never trap, and keep its invariants on all of it.
import Core
import PropertyBased
import Testing

extension Gen where Value == [UInt8] {
    /// Hostile terminal bytes: ASCII, escape machinery (`ESC [ m ; K X`
    /// digits), valid multibyte (wide CJK/emoji, combining mark), and
    /// invalid UTF-8 (lone continuations, truncated heads, overlongs).
    static func terminalBytes(
        length: ClosedRange<Int> = 0...48
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            let ascii = Array("hello World 0123 [];%".utf8)
            let esc: [UInt8] = [0x1B, 0x5B, 0x6D, 0x3B, 0x30, 0x31, 0x4B, 0x58, 0x32]
            let wide: [[UInt8]] = [
                [0xE6, 0x97, 0xA5],  // 日 U+65E5 (wide)
                [0xF0, 0x9F, 0x8E, 0xAC],  // 🎬 U+1F3AC (wide)
                [0xCC, 0x81],  // combining acute U+0301 (zero width)
                [0xC3, 0xA9],  // é U+00E9 precomposed (width 1)
            ]
            let invalid: [[UInt8]] = [[0x80], [0xE2, 0x82], [0xC0, 0xAF], [0xFF], [0xF5]]
            var out = [UInt8]()
            for _ in 0..<Int.random(in: length, using: &rng) {
                switch Int.random(in: 0...99, using: &rng) {
                case 0..<60:
                    out.append(ascii[Int.random(in: 0..<ascii.count, using: &rng)])
                case 60..<75:
                    out.append(esc[Int.random(in: 0..<esc.count, using: &rng)])
                case 75..<90:
                    out.append(contentsOf: wide[Int.random(in: 0..<wide.count, using: &rng)])
                default:
                    out.append(contentsOf: invalid[Int.random(in: 0..<invalid.count, using: &rng)])
                }
            }
            return out
        }
    }
}

@Suite("Terminal Properties")
struct TerminalProperties {
    // MARK: - Generators

    static func strings() -> Generator<String, Shrink.None<[UInt8]>> {
        Gen<[UInt8]>.terminalBytes().map { String(decoding: $0, as: UTF8.self) }
    }

    static func byteStrings() -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Gen<[UInt8]>.terminalBytes()
    }

    // MARK: - Width/strip laws

    @Test("stripping is idempotent")
    func stripIdempotent() async {
        await propertyCheck(input: Self.strings()) { s in
            #expect(Terminal.stripANSI(Terminal.stripANSI(s)) == Terminal.stripANSI(s))
        }
    }

    @Test("width equals width-of-stripped on every input")
    func stripWidthInvariant() async {
        await propertyCheck(input: Self.strings()) { s in
            #expect(Terminal.cellWidth(s) == Terminal.cellWidth(Terminal.stripANSI(s)))
        }
    }

    @Test("raw bytes: terminates, bounded, stripped output is ESC-free")
    func stripBytesRobust() async {
        await propertyCheck(input: Self.byteStrings()) { bytes in
            let w = bytes.withUnsafeBufferPointer { buf in
                Terminal.cellWidth(StringSpan(Span(_unsafeElements: buf)))
            }
            var stripped = [UInt8]()
            bytes.withUnsafeBufferPointer { buf in
                Terminal.stripANSI(StringSpan(Span(_unsafeElements: buf))) { stripped.append($0) }
            }
            let sw = stripped.withUnsafeBufferPointer { buf in
                Terminal.cellWidth(StringSpan(Span(_unsafeElements: buf)))
            }
            // No traps (the historic crash class), finite counts, and the
            // restart rule guarantees stripped output holds no introducers.
            #expect(w <= bytes.count)
            #expect(sw <= stripped.count)
            #expect(!stripped.contains(0x1B))
            // Truncation on hostile bytes terminates inside bounds.
            _ = bytes.withUnsafeBufferPointer { buf in
                Terminal.truncateToWidth(StringSpan(Span(_unsafeElements: buf)), width: 100_000).count
            }
        }
    }

    @Test("truncate respects the budget and keeps a byte prefix")
    func truncateBounds() async {
        await propertyCheck(input: Self.strings(), Gen.int(in: 0...160)) { s, w in
            let got = Terminal.truncateToWidth(s, width: w)
            #expect(Terminal.cellWidth(got) <= w)
            #expect(Array(got.utf8) == Array(s.utf8.prefix(got.utf8.count)))
        }
    }

    @Test("truncate is a no-op when the input fits")
    func truncateNoOpWhenFits() async {
        await propertyCheck(input: Self.strings()) { s in
            let w = Terminal.cellWidth(s)
            #expect(Terminal.truncateToWidth(s, width: w) == s)
        }
    }

    // MARK: - Bar laws

    @Test("bar line is exactly the requested width when the frame fits")
    func barExactWidth() async {
        let totals = Gen.int(in: 1...1_000_000).map { Int64($0) }
        await propertyCheck(input: totals, totals) { total, completed in
            let t0 = Instant.now()
            let s = Terminal.ProgressState(total: total, completed: completed - 10, startedAt: t0)
            let line = Terminal.barLine(s, at: t0 + .seconds(5), width: 100)
            #expect(Terminal.cellWidth(line) == 100)
        }
    }

    @Test("bar line is exact or the bar field vanished")
    func barExactOrVanished() async {
        let totals = Gen.int(in: 1...1_000_000).map { Int64($0) }
        let widths = Gen.int(in: 1...120)
        await propertyCheck(input: totals, totals, widths) { total, completed, w in
            let t0 = Instant.now()
            let s = Terminal.ProgressState(total: total, completed: completed, startedAt: t0)
            let line = Terminal.barLine(s, at: t0 + .seconds(5), width: w)
            let cells = Terminal.cellWidth(line)
            let tips = ["\u{2588}", "\u{258F}", "\u{258E}", "\u{258D}", "\u{258C}", "\u{258B}", "\u{258A}", "\u{2589}"]
            let hasBar = tips.contains { line.contains($0) }
            // Bar field present ⟹ the composer hit its budget exactly.
            // (When the frame alone overflows, the field vanishes and the
            // bare frame — longer than asked — is all that remains.)
            #expect(cells == w || !hasBar)
        }
    }

    @Test("emitter framing matches the channel")
    func emitFraming() async {
        let totals = Gen.int(in: 1...1_000).map { Int64($0) }
        let widths = Gen.int(in: 0...120)
        await propertyCheck(input: totals, widths) { total, w in
            let t0 = Instant.now()
            var s = Terminal.ProgressState(total: total, completed: total / 2, startedAt: t0)
            var ansiOut = [UInt8]()
            Terminal.emitBar(&s, at: t0 + .seconds(5), width: w, ansi: true) { ansiOut.append($0) }
            #expect(ansiOut.first == 0x0D)  // \r
            #expect(!ansiOut.contains(0x0A))  // no newline in tty mode
            var plainOut = [UInt8]()
            Terminal.emitBar(&s, at: t0 + .seconds(6), width: w, ansi: false) { plainOut.append($0) }
            #expect(plainOut.last == 0x0A)  // trailing newline in log mode
            #expect(!plainOut.contains(0x0D))  // no carriage return in log mode
        }
    }

    // MARK: - State laws

    @Test("throttle gate flips exactly at the interval")
    func throttleBoundary() async {
        let nanos = Gen.int(in: 0...10_000_000_000).map { Int64($0) }
        await propertyCheck(input: nanos) { n in
            let t0 = Instant.now()
            var s = Terminal.ProgressState(total: 100, startedAt: t0)
            #expect(!s.shouldRender(at: t0))
            let edge = t0 + .milliseconds(100)
            #expect(!s.shouldRender(at: edge + .nanoseconds(-1)))
            #expect(s.shouldRender(at: edge))
            s.markEmitted(at: edge)
            #expect(!s.shouldRender(at: edge))
            _ = n
        }
    }

    @Test("ETA and rate agree within one unit")
    func rateEtaConsistency() async {
        let totals = Gen.int(in: 1...1_000_000).map { Int64($0) }
        let fracs = Gen.int(in: 0...100)
        await propertyCheck(input: totals, fracs) { total, f in
            let t0 = Instant.now()
            let done = total * Int64(f) / 100
            let at = t0 + .seconds(10)
            let s = Terminal.ProgressState(total: total, completed: done, startedAt: t0)
            guard let e = s.eta(at: at), let r = s.ratePerSecond(at: at) else { return }
            #expect(abs(r * e.asSeconds - Double(total - done)) <= 1.0)
        }
    }
}
