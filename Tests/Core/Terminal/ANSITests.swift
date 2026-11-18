// Tests/Core/Terminal/ANSITests.swift — escape-code constants, byte-exact.
import Core
import Testing

@Suite("Terminal ANSI")
struct ANSITests {
    @Test("delimiters and SGR terminator")
    func delimiters() throws {
        #expect(Terminal.ANSI.esc == "\u{1B}")
        #expect(Terminal.ANSI.csi == "\u{1B}[")
        #expect(Terminal.ANSI.osc == "\u{1B}]")
        #expect(Terminal.ANSI.st == "\u{1B}\\")
        #expect(Terminal.ANSI.sgr == "m")
        #expect(Terminal.ANSI.reset == "0")
    }

    @Test("colors are the ECMA-48 SGR parameters")
    func colors() throws {
        #expect(Terminal.ANSI.fgRed == "31")
        #expect(Terminal.ANSI.fgDefault == "39")
        #expect(Terminal.ANSI.bgBlue == "44")
        #expect(Terminal.ANSI.bgDefault == "49")
        #expect(Terminal.ANSI.fgBrightWhite == "97")
        #expect(Terminal.ANSI.bgBrightBlack == "100")
        #expect(Terminal.ANSI.bold == "1")
        #expect(Terminal.ANSI.underline == "4")
        #expect(Terminal.ANSI.noBoldFaint == "22")
        #expect(Terminal.ANSI.noUnderline == "24")
    }

    @Test("complete sequences are whole")
    func completeSequences() throws {
        #expect(Terminal.ANSI.eraseLine == "\u{1B}[K")
        #expect(Terminal.ANSI.eraseLineAll == "\u{1B}[2K")
        #expect(Terminal.ANSI.hideCursor == "\u{1B}[?25l")
        #expect(Terminal.ANSI.showCursor == "\u{1B}[?25h")
    }

    @Test("fragments compose per the documented idiom")
    func compositionIdiom() throws {
        #expect(Terminal.ANSI.csi + Terminal.ANSI.fgRed + Terminal.ANSI.sgr == "\u{1B}[31m")
    }
}
