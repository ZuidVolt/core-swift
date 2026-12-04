import Foundation
import Testing
@testable import Core

// ByteCodecTests — depth pins for the byte/text codec cluster.
//
// Covers what the generic property suites do not: cursor fail-closed
// behavior on hostile counts, the debug-quoting contract (and its
// explicit non-JSON-safety), formatter differentials against Foundation,
// and the C-string pointer's validity window.
@Suite("Byte codec depth")
struct ByteCodecTests {
    @Test("trySkip and tryReadBytes fail closed on negative counts")
    func negativeCountsFailClosed() {
        let bytes: [UInt8] = [1, 2, 3, 4]
        bytes.withByteSpan { span in
            var r = ByteReader(span)
            _ = r.readUInt8()
            #expect(r.trySkip(-1) == false)
            #expect(r.bytesRead == 1)
            let negBytes: Bool = r.tryReadBytes(-1) == nil
            #expect(negBytes)
            #expect(r.bytesRead == 1)
            // Zero counts remain legal no-ops.
            #expect(r.trySkip(0) == true)
            #expect(r.tryReadBytes(0)?.count == 0)
            #expect(r.bytesRead == 1)
        }
    }

    @Test("formatQuotedString passes C0 controls through raw: debug quoting, not JSON")
    func quotedStringContract() {
        // PureJson.encode owns JSON-safe escaping (\\b \\f \\u00XX). This
        // quoter is the debug/display spelling: structural chars escaped,
        // other bytes passed through untouched. Pinned so a future
        // "fix" that starts escaping controls must update this contract
        // deliberately, not accidentally.
        let s = "a\u{01}b\u{7F}c"
        var out = [UInt8]()
        s.withStringSpan { span in formatQuotedString(span) { out.append($0) } }
        #expect(out.first == UInt8(ascii: "\""))
        #expect(out.last == UInt8(ascii: "\""))
        #expect(out.contains(0x01))  // raw passthrough, NOT \u0001
        // Structural escapes still hold.
        var out2 = [UInt8]()
        "x\ny\"z\\".withStringSpan { span in formatQuotedString(span) { out2.append($0) } }
        #expect(String(decoding: out2, as: UTF8.self) == "\"x\\ny\\\"z\\\\\"")
    }

    @Test("formatInt64 matches String(radix:) incl Int64.min and radix 2/36")
    func intFormattingDifferential() {
        let vals: [Int64] = [0, 1, -1, 42, -42, .min, .max, 123456789, -123456789]
        for v in vals {
            for radix in [2, 8, 10, 16, 36] {
                for upper in [false, true] {
                    var out = [UInt8]()
                    formatInt64(v, radix: radix, uppercase: upper) { out.append($0) }
                    #expect(String(decoding: out, as: UTF8.self) == String(v, radix: radix, uppercase: upper))
                }
            }
        }
        // Unsigned + hex twins agree too.
        var hex = [UInt8]()
        formatHex(0xDEADBEEF, prefix: true, uppercase: true) { hex.append($0) }
        #expect(String(decoding: hex, as: UTF8.self) == "0XDEADBEEF")
    }

    @Test("formatRune matches String(scalar) at every UTF-8 length boundary")
    func runeEncodingDifferential() {
        for v: UInt32 in [0, 0x7F, 0x80, 0x7FF, 0x800, 0xFFFF, 0x10000, 0x10FFFF] {
            let s = Unicode.Scalar(v)!
            var out = [UInt8]()
            formatRune(s) { out.append($0) }
            #expect(out == Array(String(s).utf8))
        }
    }

    @Test("writer/reader round-trips bit-exact at unaligned offsets, both endians")
    func codecRoundTrip() {
        let u64s: [UInt64] = [
            0, 1, .max, 0x3FF8_0000_0000_0000, 0x7FF8_0000_0000_0001,
            0xFFF8_0000_0000_0002, 0x0000_0000_0000_0001, 0x000F_FFFF_FFFF_FFFF,
        ]
        for off in 0..<8 {
            for be in [false, true] {
                for v in u64s {
                    var buf = [UInt8](repeating: 0xAA, count: off + 8)
                    buf.withByteWriter { w in
                        w.skip(off)
                        if be { w.writeUInt64BE(v) } else { w.writeUInt64LE(v) }
                    }
                    let got: UInt64 = buf.withByteSpan { span in
                        var r = ByteReader(span)
                        r.skip(off)
                        return be ? r.readUInt64BE() : r.readUInt64LE()
                    }
                    #expect(got == v)
                }
                // Float/double passthrough preserves payloads, incl NaNs.
                for fbits in [UInt32(0x7FC0_0001), 0x7F80_0001, 0x0000_0001, 0xFF80_0000] {
                    var buf = [UInt8](repeating: 0, count: off + 4)
                    buf.withByteWriter { w in
                        w.skip(off)
                        if be { w.writeFloatBE(Float(bitPattern: fbits)) } else { w.writeFloatLE(Float(bitPattern: fbits)) }
                    }
                    let got: Float = buf.withByteSpan { span in
                        var r = ByteReader(span)
                        r.skip(off)
                        return be ? r.readFloatBE() : r.readFloatLE()
                    }
                    #expect(got.bitPattern == fbits)
                }
            }
        }
        // Fallible reads fail soft at the end, never trap.
        let tiny: [UInt8] = [1]
        tiny.withByteSpan { span in
            var r = ByteReader(span)
            #expect(r.tryReadUInt16LE() == nil)
            #expect(r.bytesRead == 0)
        }
    }

    @Test("toNullTerminatedCString reads back correctly within its validity window")
    func cstringValidityWindow() {
        var b = StringBuilder(capacity: 16)
        b.writeString("hi")
        let p = b.toNullTerminatedCString()
        #expect(String(cString: p) == "hi")
        // No growth: pointer stays valid across non-mutating reads.
        #expect(b.asStringSpan().toString() == "hi")
        #expect(String(cString: p) == "hi")
    }
}
