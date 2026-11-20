// Tests/Core/DataStructures/StringsTests.swift — String-level span conveniences.
//
// Covers Core's `Strings.swift` promotion (Dugite `Text.swift` / yt-local
// `Strings.swift` twins): trimming, literal replacement (+bounded twin),
// line splitting (+scoped walker), searching, ASCII lowering, UTF-8 decoding,
// tail-keeping, ASCII classification. Imports Foundation on purpose: every
// `String` API here must coexist with it unambiguously (if this file fails
// to compile on overload resolution, the name ships wrong).
@testable import Core
import Foundation
import PropertyBased
import Testing

@Suite("String Conveniences")
struct StringConveniencesTests {
    @Test("trimmingCharacters tables incl substring twin")
    func trimTables() throws {
        let ws: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\n" }
        let rows: [(String, String)] = [
            ("", ""), ("   ", ""), ("abc", "abc"), ("  abc  ", "abc"),
            ("\t x \n", "x"), (" 日本語  ", "日本語"), ("no", "no"), (" a b ", "a b"),
        ]
        for (input, want) in rows {
            #expect(input.trimmingCharacters(where: ws) == want)
        }
        #expect("  ab  ".dropFirst(0).trimmingCharacters(where: ws) == "ab")
        #expect("xx".trimmingCharacters(where: { _ in true }) == "")
        // NBSP is not ASCII whitespace: an ASCII-only predicate leaves it
        // alone; a Unicode predicate trims it. Both are correct — the caller
        // owns the predicate.
        #expect(" nbsp ".trimmingCharacters(where: ws) == " nbsp ")
        #expect(" nbsp ".trimmingCharacters(where: { $0.isWhitespace }) == "nbsp")
    }

    @Test("trimmedWhitespace is ASCII-whitespace exact")
    func trimmedWhitespaceExact() throws {
        #expect(" \t\r\n\u{0B}\u{0C}x \t".trimmedWhitespace() == "x")
        #expect(" nbsp ".trimmedWhitespace() == " nbsp ")
        #expect("".trimmedWhitespace() == "")
        // Differential vs Foundation on space/tab-only inputs (shared semantics).
        for s in ["", " ", "  x", "x  ", " \tx\t ", "a b"] {
            #expect(s.trimmedWhitespace() == s.trimmingCharacters(in: .whitespaces))
        }
    }

    @Test("replacingOccurrences tables incl multibyte and deletion")
    func replaceTables() throws {
        let rows: [(String, String, String, String)] = [
            ("", "a", "b", ""), ("abc", "", "b", "abc"), ("abc", "z", "b", "abc"),
            ("aaa", "a", "b", "bbb"), ("aaa", "aa", "b", "ba"),
            ("ababab", "ab", "X", "XXX"), ("aXbXc", "X", "", "abc"),
            ("日本語テスト", "本語", "X", "日Xテスト"), ("日本日本", "日本", "J", "JJ"),
            ("a\nb\na\n", "\n", ";", "a;b;a;"), ("   ", " ", "_", "___"),
        ]
        for (s, needle, repl, want) in rows {
            #expect(s.replacingOccurrences(of: needle, with: repl) == want)
        }
    }

    @Test("replacement is never rescanned (terminates)")
    func replaceNoRescan() throws {
        // Single pass: "aa" -> "aa" would loop forever under rescanning.
        #expect("aa".replacingOccurrences(of: "a", with: "aa") == "aaaa")
        #expect("aaa".replacingOccurrences(of: "aa", with: "a") == "aa")
    }

    @Test("replacingOccurrences matches Foundation on literal inputs")
    func replaceDifferential() throws {
        let corpus = ["", "abc", "aaa", "ababab", "日本語テスト日本", "a\nb\na\n", "   ", "x"]
        for s in corpus {
            for (needle, repl) in [("a", "XY"), ("日本", "J"), (" ", "_"), ("zzz", "Q"), ("b", "")] {
                #expect(
                    s.replacingOccurrences(of: needle, with: repl)
                        == (s as NSString).replacingOccurrences(of: needle, with: repl)
                )
            }
        }
    }

    @Test("bounded replace fails closed at the cap")
    func replaceBounded() throws {
        #expect("aaa".replacingOccurrences(of: "a", with: "bb", maxBytes: 5) == nil)
        #expect("aaa".replacingOccurrences(of: "a", with: "bb", maxBytes: 6) == "bbbbbb")
        #expect("abc".replacingOccurrences(of: "z", with: "way-too-long", maxBytes: 3) == "abc")
        #expect("".replacingOccurrences(of: "a", with: "bb", maxBytes: 0) == "")
        #expect("abc".replacingOccurrences(of: "", with: "x", maxBytes: 0) == "abc")
        // Agreement with unbounded below the cap.
        let s = "ab" + String(repeating: "cd", count: 100)
        let capped = s.replacingOccurrences(of: "cd", with: "XY", maxBytes: 10_000)
        #expect(capped == s.replacingOccurrences(of: "cd", with: "XY"))
    }

    @Test("splitLines tables incl separator zoo")
    func splitTables() throws {
        let rows: [(String, [(String, Int)])] = [
            ("", [("", 0)]), ("\n", [("", 0), ("", 1)]),
            ("a", [("a", 0)]), ("a\n", [("a", 0), ("", 2)]),
            ("a\nb\r\nc\rd", [("a", 0), ("b", 2), ("c", 5), ("d", 7)]),
            ("a\n\nb", [("a", 0), ("", 2), ("b", 3)]),
            ("\r\n", [("", 0), ("", 2)]), ("日本\n語\r\n", [("日本", 0), ("語", 7), ("", 12)]),
        ]
        for (input, want) in rows {
            let got = input.splitLines()
            #expect(got.count == want.count)
            for (g, w) in zip(got, want) { #expect(g == w) }
        }
    }

    @Test("splitLines offsets are structurally sound on generated inputs")
    func splitOffsetsProperty() throws {
        let seps = ["\n", "\r\n", "\r"]
        let pieces = ["", "a", "日本", "xy"]
        for sepA in seps {
            for sepB in seps {
                for p in pieces {
                    let s = "q" + sepA + p + sepB + "z"
                    let lines = s.splitLines()
                    let raw = Array(s.utf8)
                    var prevEnd = -1
                    for (line, off) in lines {
                        #expect(off > prevEnd)
                        let lb = Array(line.utf8)
                        #expect(Array(raw[off..<(off + lb.count)]) == lb)
                        prevEnd = off
                    }
                    #expect(lines.last?.0 == "z")
                }
            }
        }
    }

    @Test("forEachLine agrees with splitLines and inspects without keeping")
    func forEachLineAgreement() throws {
        let corpus = ["", "\n", "a\nb\r\nc\rd", "日本\n語", "trailing\n"]
        for s in corpus {
            var collected: [(String, Int)] = []
            s.forEachLine { span, off in collected.append((span.toString(), off)) }
            let want = s.splitLines()
            #expect(collected.count == want.count)
            for (g, w) in zip(collected, want) { #expect(g == w) }
        }
        var count = 0
        ("x\n" + String(repeating: "y\n", count: 999)).forEachLine { _, _ in count += 1 }
        #expect(count == 1001)
    }

    @Test("strContains and rangeOfString tables")
    func searchTables() throws {
        #expect(strContains("abc", needle: "b"))
        #expect(!strContains("abc", needle: "z"))
        #expect(strContains("", needle: ""))
        #expect(strContains("日本語", needle: "本"))
        #expect(rangeOfString("b", in: "abc") == "abc".index(at: 1)..<"abc".index(at: 2))
        #expect(rangeOfString("z", in: "abc") == nil)
        #expect(rangeOfString("", in: "abc") == "abc".startIndex..<"abc".startIndex)
        #expect(rangeOfString("本", in: "日本語") != nil)
        let r = rangeOfString("a", in: "banana", from: "banana".index(at: 2))
        #expect(r == "banana".index(at: 3)..<"banana".index(at: 4))
        #expect(rangeOfString("a", in: "", from: nil) == nil)
    }

    @Test("rangeOfString matches Foundation on literal search")
    func rangeDifferential() throws {
        let corpus = ["", "abc", "aaa", "ababab", "日本語テスト日本", "a\nb\na\n", "banana", "  "]
        for s in corpus {
            for needle in ["a", "日本", " ", "zzz", "an", "\n"] {
                let want = (s as NSString).range(of: needle)
                if want.location == NSNotFound {
                    #expect(rangeOfString(needle, in: s) == nil)
                } else {
                    let lo = String.Index(utf16Offset: want.location, in: s)
                    let hi = String.Index(utf16Offset: want.location + want.length, in: s)
                    #expect(rangeOfString(needle, in: s) == lo..<hi)
                }
            }
        }
        // Empty needle: ours is always found at `start` (and agrees with our
        // `strContains`); Foundation's `range(of: "")` reports not-found
        // while its own `contains("")` is true. Deliberate divergence.
        #expect(rangeOfString("", in: "abc") == "abc".startIndex..<"abc".startIndex)
        #expect(rangeOfString("", in: "") == "".startIndex..<"".startIndex)
        #expect(strContains("abc", needle: ""))
    }

    @Test("asciiLower passes non-ASCII through")
    func asciiLowerTable() throws {
        #expect(asciiLower("AbC xYz 09") == "abc xyz 09")
        #expect(asciiLower("日本語ABC") == "日本語abc")
        #expect(asciiLower("") == "")
    }



    @Test("UInt8 ASCII classification rejects high bytes")
    func asciiClassTable() throws {
        #expect(UInt8(ascii: "5").isASCIIDigit)
        #expect(!UInt8(ascii: "a").isASCIIDigit)
        #expect(!UInt8(0x80).isASCIIDigit)
        #expect(UInt8(ascii: "Z").isASCIILetter)
        #expect(UInt8(ascii: "m").isASCIILetter)
        #expect(!UInt8(ascii: "5").isASCIILetter)
        #expect(!UInt8(0xC3).isASCIILetter)
    }
}

extension String {
    fileprivate func index(at n: Int) -> Index { index(startIndex, offsetBy: n) }
}

@Suite("Cell padding and small statistics")
struct PadAndStatsTests {
    @Test("padded pads by cells, never truncates")
    func padded() throws {
        #expect("ab".padded(toCellWidth: 5, align: .right) == "   ab")
        #expect("ab".padded(toCellWidth: 5, align: .left) == "ab   ")
        #expect("日本".padded(toCellWidth: 5, align: .right) == " 日本")
        #expect("日本語".padded(toCellWidth: 5, align: .right) == "日本語")
        #expect("toolong".padded(toCellWidth: 3, align: .right) == "toolong")
    }

    @Test("padded result measures exactly the budget")
    func paddedProperty() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...24)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            for w in [0, 1, 5, 40] {
                let out = s.padded(toCellWidth: w, align: .right)
                #expect(Terminal.cellWidth(out) == max(Terminal.cellWidth(s), w))
            }
        }
    }

    @Test("quantile pins order statistics incl empty")
    func quantile() throws {
        let s = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0]
        #expect(quantileSorted(s, q: 0.01) == 1.0)
        #expect(quantileSorted(s, q: 0.50) == 6.0)
        #expect(quantileSorted([], q: 0.5) == 0.0)
        #expect(quantileSorted(s, q: 0.0) == 1.0)
        #expect(quantileSorted(s, q: 1.0) == 10.0)
    }

    @Test("quantile is monotone in q and total on members")
    func quantileProperty() async {
        let sorted = Gen.int(in: 1...20).map { n in (0..<n).map { Double($0) } }
        await propertyCheck(input: sorted) { s in
            var prev = -Double.infinity
            for q in stride(from: 0.0, through: 1.0, by: 0.05) {
                let v = quantileSorted(s, q: q)
                #expect(v >= prev)
                #expect(s.contains(v))
                prev = v
            }
        }
    }

    @Test("positiveFinite passes sane values, falls back otherwise")
    func finite() throws {
        #expect(positiveFinite(3.0, fallback: 30.0) == 3.0)
        #expect(positiveFinite(-1.0, fallback: 30.0) == 30.0)
        #expect(positiveFinite(0.0, fallback: 30.0) == 30.0)
        #expect(positiveFinite(.nan, fallback: 30.0) == 30.0)
        #expect(positiveFinite(.infinity, fallback: 30.0) == 30.0)
        #expect(positiveFinite(Double("1e999") ?? 0, fallback: 30.0) == 30.0)
    }

    @Test("hexValue matches reference on all 256 byte values")
    func hexValueExhaustive() throws {
        for b: UInt8 in 0...255 {
            let want: UInt8?
            switch b {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): want = b - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): want = b - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): want = b - UInt8(ascii: "A") + 10
            default: want = nil
            }
            #expect(hexValue(b) == want)
        }
    }

    @Test("hexNibble encodes 0..<16 in both cases")
    func hexNibbleTables() throws {
        for n: UInt8 in 0..<16 {
            let lo = hexNibble(n, uppercase: false)
            let hi = hexNibble(n, uppercase: true)
            #expect(hexValue(lo) == n)
            #expect(hexValue(hi) == n)
            if n < 10 {
                #expect(lo == UInt8(ascii: "0") + n)
            } else {
                #expect(lo == UInt8(ascii: "a") + (n - 10))
                #expect(hi == UInt8(ascii: "A") + (n - 10))
            }
        }
    }

    @Test("hex round-trips through percent-encoding shape")
    func hexRoundTrip() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...32)) { bytes in
            // Every nibble survives an encode/decode round trip.
            for b in bytes {
                let hi = hexNibble((b >> 4) & 0x0F, uppercase: true)
                let lo = hexNibble(b & 0x0F, uppercase: true)
                #expect(hexValue(hi) == (b >> 4))
                #expect(hexValue(lo) == (b & 0x0F))
            }
        }
    }
}
