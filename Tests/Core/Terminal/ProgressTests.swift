// Tests/Core/Terminal/ProgressTests.swift — deterministic progress: exact
// rates, golden lines, emitter bytes, grid behavior. All times are built
// with `Instant + Duration` from a live baseline — no backend swaps, no
// wall clock, fully parallel-safe.
import Core
import Testing

@Suite("Terminal Progress")
struct ProgressTests {
    @Test("rate and ETA are exact on a fixed timeline")
    func rateExact() throws {
        let t0 = Instant.now()
        var s = Terminal.ProgressState(total: 100, startedAt: t0)
        #expect(s.ratePerSecond(at: t0) == nil)
        #expect(s.eta(at: t0) == nil)
        s.advance(to: 50)
        let t10 = t0 + .seconds(10)
        #expect(s.ratePerSecond(at: t10) == 5.0)
        #expect(s.eta(at: t10) == .seconds(10))
        s.advance(to: 100)
        #expect(s.eta(at: t10) == nil)
    }

    @Test("unknown totals and zero elapsed fail closed")
    func unknownTotals() throws {
        let t0 = Instant.now()
        let s = Terminal.ProgressState(total: nil, completed: 7, startedAt: t0)
        #expect(s.ratePerSecond(at: t0) == nil)
        #expect(s.eta(at: t0 + .seconds(4)) == nil)
        #expect(s.ratePerSecond(at: t0 + .seconds(7)) == 1.0)
        let zero = Terminal.ProgressState(total: 0, completed: 0, startedAt: t0)
        #expect(zero.eta(at: t0 + .seconds(1)) == nil)
    }

    @Test("shouldRender throttles on the minimum interval")
    func throttle() throws {
        let t0 = Instant.now()
        var s = Terminal.ProgressState(total: 100, startedAt: t0)
        #expect(!s.shouldRender(at: t0))
        #expect(!s.shouldRender(at: t0 + .milliseconds(99)))
        #expect(s.shouldRender(at: t0 + .milliseconds(100)))
        s.markEmitted(at: t0 + .milliseconds(100))
        #expect(!s.shouldRender(at: t0 + .milliseconds(150)))
    }

    @Test("golden line: half done, known total")
    func goldenHalf() throws {
        let t0 = Instant.now()
        let s = Terminal.ProgressState(total: 100, completed: 50, startedAt: t0)
        let line = Terminal.barLine(s, at: t0 + .seconds(5), width: 40)
        #expect(line == "50%|███   | 50/100 [00:05<00:05, 10.0/s]")
    }

    @Test("golden line: eighth-block partial + unknown ETA")
    func goldenPartial() throws {
        let t0 = Instant.now()
        // 1/16 of an 8-cell bar: exact = 0.5 cells → empty full blocks, half-block tip.
        let s = Terminal.ProgressState(total: 16, completed: 1, startedAt: t0)
        let line = Terminal.barLine(s, at: t0 + .seconds(8), width: 38)
        #expect(line == "6%|▌       | 1/16 [00:08<02:00, 0.1/s]")
        // No total: no bar, no percent, no ETA.
        let u = Terminal.ProgressState(total: nil, completed: 7, startedAt: t0)
        #expect(Terminal.barLine(u, at: t0 + .seconds(7), width: 40) == "7 [00:07, 1.0/s]")
    }

    @Test("golden line: edge shapes")
    func goldenEdges() throws {
        let t0 = Instant.now()
        // Overfull clamps the bar (but reports true counts).
        let full = Terminal.ProgressState(total: 100, completed: 150, startedAt: t0)
        #expect(Terminal.barLine(full, at: t0 + .seconds(10), width: 38) == "100%|███| 150/100 [00:10<?:??, 15.0/s]")
        let empty = Terminal.ProgressState(total: 100, completed: 0, startedAt: t0)
        #expect(Terminal.barLine(empty, at: t0 + .seconds(5), width: 38) == "0%|        | 0/100 [00:05<?:??, 0.0/s]")
        let tiny = Terminal.ProgressState(total: 100, completed: 50, startedAt: t0)
        #expect(Terminal.barLine(tiny, at: t0, width: 0) == "")
        #expect(Terminal.barLine(tiny, at: t0, width: -3) == "")
        // Zero total counts as unknown (no division, no bar).
        let zero = Terminal.ProgressState(total: 0, completed: 0, startedAt: t0)
        #expect(Terminal.barLine(zero, at: t0 + .seconds(1), width: 40) == "0 [00:01, 0.0/s]")
        // Long elapsed switches to h:mm:ss.
        #expect(Terminal.barLine(empty, at: t0 + .seconds(3723), width: 38) == "0%|      | 0/100 [1:02:03<?:??, 0.0/s]")
    }

    @Test("emitter frames with CR+EL in tty mode, newline otherwise")
    func emitterFraming() throws {
        let t0 = Instant.now()
        var s = Terminal.ProgressState(total: 100, completed: 50, startedAt: t0)
        var ansiOut = [UInt8]()
        Terminal.emitBar(&s, at: t0 + .seconds(5), width: 40, ansi: true) { ansiOut.append($0) }
        let ansi = String(decoding: ansiOut, as: UTF8.self)
        #expect(ansi.hasPrefix("\r\u{1B}[K"))
        #expect(ansi == "\r\u{1B}[K50%|███   | 50/100 [00:05<00:05, 10.0/s]")
        #expect(!s.shouldRender(at: t0 + .seconds(5)))

        var plainOut = [UInt8]()
        Terminal.emitBar(&s, at: t0 + .seconds(6), width: 40, ansi: false) { plainOut.append($0) }
        #expect(String(decoding: plainOut, as: UTF8.self) == "50%|███▌   | 50/100 [00:06<00:06, 8.3/s]\n")
    }

    @Test("sink twin emits exactly the barLine bytes")
    func emitBarLineAgrees() throws {
        let t0 = Instant.now()
        let cases: [Terminal.ProgressState] = [
            Terminal.ProgressState(total: 100, completed: 50, startedAt: t0),
            Terminal.ProgressState(total: nil, completed: 7, startedAt: t0),
            Terminal.ProgressState(total: 16, completed: 1, startedAt: t0),
            Terminal.ProgressState(total: 100, completed: 0, startedAt: t0),
        ]
        for s in cases {
            for width in [0, 1, 38, 40, 100] {
                var bytes = [UInt8]()
                Terminal.emitBarLine(s, at: t0 + .seconds(5), width: width) { bytes.append($0) }
                #expect(
                    String(decoding: bytes, as: UTF8.self)
                        == Terminal.barLine(s, at: t0 + .seconds(5), width: width))
            }
        }
    }

    @Test("grid shows the last redrawn line")
    func gridRedraw() throws {
        let t0 = Instant.now()
        var term = VirtualTerminal()
        var s = Terminal.ProgressState(total: 100, completed: 0, startedAt: t0)
        for done in [0, 50, 100] as [Int64] {
            s.advance(to: done)
            let t = t0 + .seconds(done / 10)
            Terminal.emitBar(&s, at: t, width: 40, ansi: true) { term.feed([$0]) }
        }
        #expect(term.snapshot == ["100%|█████| 100/100 [00:10<?:??, 10.0/s]"])
    }

    @Test("span and String APIs agree")
    func spanAgreement() throws {
        let corpus = ["", "hello", "日本語", "a\u{1B}[31mb", "é over e", "plain ascii line 012"]
        for s in corpus {
            let a = Terminal.cellWidth(s)
            let b = s.withStringSpan { Terminal.cellWidth($0) }
            #expect(a == b)
            for w in [0, 1, 5, 100] {
                #expect(Terminal.truncateToWidth(s, width: w) == s.withStringSpan { Terminal.truncateToWidth($0, width: w).toString() })
                #expect(Terminal.stripANSI(s) == s.withStringSpan { var o = [UInt8](); Terminal.stripANSI($0, into: &o); return String(decoding: o, as: UTF8.self) })
            }
        }
    }
}
