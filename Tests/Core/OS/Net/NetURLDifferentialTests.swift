// Tests/Core/OS/Net/NetURLDifferentialTests.swift — percent-coding vs Foundation.
//
// Contract pinned here (all verified against `removingPercentEncoding` on
// Swift 6.4.2 this session):
// * Valid escapes (either hex case, multibyte, `%00`): byte-exact agreement.
// * Truncated/non-hex `%`: both sides fail closed (Core `false`,
//   Foundation `nil`).
// * Decoded bytes that are not valid UTF-8 (`%FF`, lone `%80`): DOCUMENTED
//   DIVERGENCE. Core is byte-faithful and fail-soft (stores the byte,
//   renders U+FFFD); Foundation refuses (`nil`). This matches the codebase
//   contract (Width/editDistance decode fail-soft per byte); the test pins
//   the split instead of hiding it.
// * Overflow: Core fails closed at capacity; Foundation is unbounded.
//   Embedded shape, deliberate.
// * `+`: untouched by default on both sides; Core's `decodePlusAsSpace`
//   is an explicit opt-in with no Foundation counterpart in this API.
import Core
import Foundation
import PropertyBased
import Testing

private func coreDecodeBytes(_ s: String, plus: Bool = false) -> [UInt8]? {
    var out = InlineString<1024>()
    let ok = s.withStringSpan { Net.URLComponents.percentDecode($0, into: &out, decodePlusAsSpace: plus) }
    guard ok else { return nil }
    return out.withStringSpan { sp in
        sp.withUnsafeBufferPointer { Array($0) }
    }
}

private func coreDecode(_ s: String, plus: Bool = false) -> String? {
    guard let bytes = coreDecodeBytes(s, plus: plus) else { return nil }
    return String(decoding: bytes, as: UTF8.self)
}

/// True when every `%` in the raw bytes is followed by two hex digits.
private func allEscapesWellFormed(_ bytes: [UInt8]) -> Bool {
    func isHex(_ b: UInt8) -> Bool {
        (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f"))
            || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "F"))
    }
    var i = 0
    while i < bytes.count {
        if bytes[i] == UInt8(ascii: "%") {
            guard i + 2 < bytes.count, isHex(bytes[i + 1]), isHex(bytes[i + 2]) else { return false }
            i += 3
        } else {
            i += 1
        }
    }
    return true
}

@Suite("URL percent-coding differential")
struct NetURLDifferentialTests {
    @Test("valid escapes agree byte-exactly with Foundation")
    func validAgreement() throws {
        let rows = ["", "abc", "%41%42", "%C3%A9", "%c3%a9", "a%20b", "a+b", "%00", "a%2Fb%3Ac", "%7E%2D%2E%5F"]
        for r in rows {
            let f = r.removingPercentEncoding
            #expect(f != nil)
            #expect(coreDecode(r) == f)
            #expect(coreDecodeBytes(r) == Array(f!.utf8))
        }
    }

    @Test("malformed escapes fail on both sides")
    func malformedFailsBoth() throws {
        for r in ["%", "100%", "abc%2", "abc%zz", "%%41", "%2", "a%2", "%4x", "x%"] {
            #expect(coreDecode(r) == nil)
            #expect(r.removingPercentEncoding == nil)
        }
    }

    @Test("invalid UTF-8 is the documented divergence: Core repairs, Foundation refuses")
    func invalidUTF8Divergence() throws {
        for r in ["%FF", "%80", "%C3%28", "a%FFb"] {
            #expect(r.removingPercentEncoding == nil)
            let bytes = coreDecodeBytes(r)
            #expect(bytes != nil)  // byte-faithful: stored, not refused
            #expect(coreDecode(r) == String(decoding: bytes!, as: UTF8.self))  // fail-soft render
        }
        // ...while valid multibyte still agrees exactly.
        #expect(coreDecode("%C3%A9") == "é")
    }

    @Test("overflow fails closed where Foundation succeeds")
    func overflowFailsClosed() throws {
        var tiny = InlineString<2>()
        let ok = "abc".withStringSpan { Net.URLComponents.percentDecode($0, into: &tiny) }
        #expect(!ok)
        #expect("abc".removingPercentEncoding == "abc")
    }

    @Test("plus is untouched by default; decodePlusAsSpace is explicit")
    func plusHandling() throws {
        #expect(coreDecode("a+b") == "a+b")
        #expect("a+b".removingPercentEncoding == "a+b")
        #expect(coreDecode("a+b", plus: true) == "a b")
        #expect(coreDecode("a%2Bb", plus: true) == "a+b")
    }

    @Test("encode: unreserved identity, uppercase %XX, slash policy")
    func encodeTable() throws {
        func enc(_ s: String, slash: Bool = false) -> String? {
            var out = InlineString<2048>()
            let ok = s.withStringSpan { Net.URLComponents.percentEncode($0, into: &out, encodeSlash: slash) }
            guard ok else { return nil }
            return out.toString()
        }
        #expect(enc("") == "")
        #expect(enc("ABCabc019-._~") == "ABCabc019-._~")
        #expect(enc("a b") == "a%20b")
        #expect(enc("a+b") == "a%2Bb")
        #expect(enc("é") == "%C3%A9")  // uppercase hex per RFC 3986 §2.1
        #expect(enc("a/b") == "a/b")  // slash preserved by default
        #expect(enc("a/b", slash: true) == "a%2Fb")
    }

    @Test("round-trip: encode then decode is the identity")
    func roundTrip() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...40)) { bytes in
            let s = String(decoding: bytes, as: UTF8.self)
            var encoded = InlineString<2048>()
            let eok = s.withStringSpan { Net.URLComponents.percentEncode($0, into: &encoded) }
            #expect(eok)
            // Encoded output is pure ASCII: always decodable.
            let back = encoded.withStringSpan { sp in
                var out = InlineString<2048>()
                let ok = Net.URLComponents.percentDecode(sp, into: &out)
                return ok ? out.toString() : nil
            }
            // `s` is a valid String by construction; encode escapes every
            // non-unreserved byte losslessly, decode restores the exact
            // bytes, and `String(decoding:)` of valid UTF-8 is the identity.
            // (The lossy step, if any, is bytes→s above — outside the trip.)
            #expect(back == s)
        }
    }

    @Test("property: randomized agreement with Foundation")
    func randomizedAgreement() async {
        await propertyCheck(input: Gen<[UInt8]>.terminalBytes(length: 0...40)) { bytes in
            // Compare on the decoded-string level: lossy `String(decoding:)`
            // may repair hostile bytes before either side sees them.
            let s = String(decoding: bytes, as: UTF8.self)
            let sBytes = Array(s.utf8)
            let f = s.removingPercentEncoding
            if let f {
                #expect(coreDecode(s) == f)
                #expect(coreDecodeBytes(s) == Array(f.utf8))
            } else if !allEscapesWellFormed(sBytes) {
                #expect(coreDecode(s) == nil)  // malformed: both refuse
            } else {
                // Well-formed escapes, invalid UTF-8: Core repairs (see
                // invalidUTF8Divergence). Random corpus rarely generates
                // this; the table above is the load-bearing pin.
                #expect(coreDecode(s) != nil)
            }
        }
    }
}

@Suite("URL component-split differential")
struct NetURLSplitDifferentialTests {
    private func coreSplit(_ s: String) -> (
        scheme: String, user: String?, host: String, port: UInt16?, path: String, query: String?, frag: String?
    )? {
        let bytes = Array(s.utf8)
        guard let r = try? s.withStringSpan({ try Net.URLComponents.parseRanges($0) }) else { return nil }
        func sl(_ r: Range<Int>) -> String { String(decoding: bytes[r], as: UTF8.self) }
        return (
            scheme: sl(r.schemeRange),
            user: r.userinfoRange.map(sl),
            host: sl(r.hostRange),
            port: r.port,
            path: sl(r.pathRange),
            query: r.queryRange.map(sl),
            frag: r.fragmentRange.map(sl)
        )
    }

    @Test("plain URLs split identically to Foundation")
    func plainAgreement() throws {
        let rows = [
            "https://example.com/a/b?x=1&y=2#frag",
            "https://example.com",
            "https://example.com:443/x",
            "https://example.com?flag",
            "https://example.com?",
            "https://example.com/a?x=1#",
            "ftp://host.com/file.txt",
            "https://example.com/a/b/../c",
            "https://EXAMPLE.COM/UPPER",
        ]
        for r in rows {
            let f = try #require(URLComponents(string: r))
            let c = try #require(coreSplit(r))
            #expect(c.scheme == f.scheme)
            #expect(c.host == f.host)
            #expect(c.port == f.port.map { UInt16($0) })
            #expect(c.path == f.path)
            #expect(c.query == f.query)
            #expect(c.frag == f.fragment)
            #expect(c.user == nil)
        }
    }

    @Test("documented divergences: verbatim spans, not Foundation normalization")
    func documentedDivergences() throws {
        // Userinfo: Foundation splits user/password; Core keeps one span.
        let u = try #require(coreSplit("https://user:pass@example.com:8080/p"))
        #expect(u.user == "user:pass")
        #expect(URLComponents(string: "https://user:pass@example.com:8080/p")?.user == "user")
        // IPv6: Foundation keeps brackets; Core's host span excludes them
        // (the Builder re-adds brackets on render — see NetURLTests).
        let v6 = try #require(coreSplit("https://[::1]:8080/ipv6"))
        #expect(v6.host == "::1")
        #expect(URLComponents(string: "https://[::1]:8080/ipv6")?.host == "[::1]")
        // Percent-encoding: Foundation decodes at parse; Core keeps raw
        // spans — decoding is a separate explicit step (see percentDecode).
        let p = try #require(coreSplit("https://example.com/a%20b?x=%41"))
        #expect(p.path == "/a%20b")
        #expect(p.query == "x=%41")
        let f = try #require(URLComponents(string: "https://example.com/a%20b?x=%41"))
        #expect(f.path == "/a b")
        #expect(f.query == "x=A")
    }
}
