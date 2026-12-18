// Tests/Core/Algorithms/EditDistanceTests.swift - Levenshtein goldens,
// oracle differentials, and metric laws.
//
// The oracle pattern: `naiveUnits` (internal, obviously right) is the
// reference every optimized path must agree with on randomized inputs.
// Laws (identity, symmetry, triangle inequality, bounds) hold for all
// three doors and would survive an engine swap.
@testable import Core
import PropertyBased
import Testing

@Suite("Edit distance")
struct EditDistanceTests {
    @Test("goldens: classic pairs, empty, identical")
    func goldens() throws {
        let ka = Array("kitten".utf8), sa = Array("sitting".utf8)
        #expect(ka.withByteSpan { a in sa.withByteSpan { b in editDistanceBytes(a, b) } } == 3)
        #expect(editDistance("saturday", "sunday") == 3)
        #expect(editDistance("", "") == 0)
        #expect(editDistance("abc", "") == 3)
        #expect(editDistance("", "abc") == 3)
        #expect(editDistance("abc", "abc") == 0)
        #expect(editDistance("abc", "abd") == 1)
    }

    @Test("arena door agrees with the plain door and only allocates past 64 units")
    func arenaDoor() throws {
        let ka = Array("kitten".utf8), sa = Array("sitting".utf8)
        var arena = Arena(capacity: 4096)
        let short = ka.withByteSpan { a in sa.withByteSpan { b in editDistanceBytes(a, b, using: &arena) } }
        #expect(short == 3)
        #expect(arena.offset == 0)  // Myers path never touches the arena

        // Longer than 64 on both sides: the DP rows come from the arena.
        let a = [UInt8](repeating: UInt8(ascii: "a"), count: 200)
        let b = (0..<150).map { UInt8(ascii: "a") + UInt8($0 % 20) }
        let expected = a.withByteSpan { x in b.withByteSpan { y in editDistanceBytes(x, y) } }
        let got = a.withByteSpan { x in b.withByteSpan { y in editDistanceBytes(x, y, using: &arena) } }
        #expect(got == expected)
        #expect(arena.offset > 0)
    }

    @Test("units are honest: scalar counts scalars, bytes count bytes")
    func units() throws {
        // \u{E9} vs e: one scalar substitution, two byte substitutions.
        #expect(editDistance("caf\u{E9}", "cafe") == 1)
        let cb = Array("caf\u{E9}".utf8), db = Array("cafe".utf8)
        #expect(cb.withByteSpan { a in db.withByteSpan { b in editDistanceBytes(a, b) } } == 2)
        // CJK: one scalar substitution, three byte substitutions.
        #expect(editDistance("日本語", "日本人") == 1)
        // ZWJ families differ by one cluster (built from explicit scalars so
        // source normalization can never merge them).
        let fam1 = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let fam2 = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F466}"
        #expect(editDistanceGraphemes(fam1, fam2) == 1)
        #expect(editDistance(fam1, fam2) == 1)  // single-codepoint swap: 1 in both units
        // Flags: two scalars each, one grapheme each — units diverge.
        let fr = "\u{1F1EB}\u{1F1F7}"
        let de = "\u{1F1E9}\u{1F1EA}"
        #expect(editDistance(fr, de) == 2)
        #expect(editDistanceGraphemes(fr, de) == 1)
        // Precomposed vs decomposed \u{E9}: 0 graphemes apart (canonical
        // equivalence), 2 scalars apart. Explicit escapes: literals must
        // not depend on source normalization.
        #expect(editDistanceGraphemes(fam1, fam1) == 0)
        // Canonical equivalence: precomposed and decomposed compare EQUAL
        // as Characters (distance 0), but differ as scalars (distance 2).
        #expect("\u{E9}" == "e\u{301}")
        #expect(editDistanceGraphemes("\u{E9}", "e\u{301}") == 0)
        #expect(editDistance("\u{E9}", "e\u{301}") == 2)
    }

    @Test("Myers agrees with naive on randomized inputs, all doors")
    func oracleAgreement() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...70)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            let t = String(decoding: bytes.reversed(), as: UTF8.self)
            let scalarsS = s.unicodeScalars.map { $0.value }
            let scalarsT = t.unicodeScalars.map { $0.value }
            let want = naiveUnits(scalarsS, scalarsT)
            #expect(editDistance(s, t) == want)
let ab = Array(s.utf8), bb = Array(t.utf8)
            #expect(ab.withByteSpan { a in bb.withByteSpan { b in editDistanceBytes(a, b) } } == naiveUnits(ab, bb))
        }
    }

    @Test("metric laws: identity, symmetry, triangle, bounds")
    func metricLaws() async {
        await propertyCheck(
            input: Gen<[UInt8]>.terminalBytes(length: 0...24),
            Gen<[UInt8]>.terminalBytes(length: 0...24),
            Gen<[UInt8]>.terminalBytes(length: 0...24)
        ) { ba, bb, bc in
            let a = String(decoding: ba, as: UTF8.self)
            let b = String(decoding: bb, as: UTF8.self)
            let c = String(decoding: bc, as: UTF8.self)
            let ab = editDistance(a, b)
            let bc = editDistance(b, c)
            let ac = editDistance(a, c)
            #expect(editDistance(a, a) == 0)
            #expect(ab == editDistance(b, a))
            #expect(ac <= ab + bc)
            #expect(ab <= max(a.count, b.count) * 4 + 8)  // loose: never explodes
            #expect(editDistanceGraphemes(a, a) == 0)
            #expect(editDistanceGraphemes(a, b) == editDistanceGraphemes(b, a))
        }
    }

    @Test("long inputs fall back without traps")
    func longFallback() throws {
        let big = String(repeating: "abcdefghij", count: 30)  // 300 units
        var other = big
        other.remove(at: other.index(other.startIndex, offsetBy: 7))
        #expect(editDistance(big, other) == 1)
        #expect(editDistance(big, big) == 0)
        #expect(editDistance(big, "") == 300)
    }

    @Test("grapheme door agrees with Character-based naive oracle")
    func graphemeOracleAgreement() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...48)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            let t = String(decoding: bytes.reversed(), as: UTF8.self)
            #expect(editDistanceGraphemes(s, t) == naiveUnits(Array(s), Array(t)))
        }
    }

    @Test("fallback path agrees with Myers path across the 64-unit boundary")
    func fallbackAgreement() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 60...80)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            let t = String(decoding: bytes.reversed(), as: UTF8.self)
            // Both long and short inputs route through the same entry points;
            // agreement with the naive oracle pins the handoff.
            let scalarsS = s.unicodeScalars.map { $0.value }
            let scalarsT = t.unicodeScalars.map { $0.value }
            #expect(editDistance(s, t) == naiveUnits(scalarsS, scalarsT))
            let ab = Array(s.utf8), bb = Array(t.utf8)
            #expect(ab.withByteSpan { a in bb.withByteSpan { b in editDistanceBytes(a, b) } } == naiveUnits(ab, bb))
        }
    }

    @Test("tight bounds: distance never exceeds the longer input")
    func tightBounds() async {
        await propertyCheck(
            input: Gen<[UInt8]>.terminalBytes(length: 0...48),
            Gen<[UInt8]>.terminalBytes(length: 0...48)
        ) { ba, bb in
            let a = String(decoding: ba, as: UTF8.self)
            let b = String(decoding: bb, as: UTF8.self)
            let sa = a.unicodeScalars.count
            let sb = b.unicodeScalars.count
            #expect(editDistance(a, b) <= max(sa, sb))
            #expect(editDistanceGraphemes(a, b) <= max(a.count, b.count))
        }
    }
}
