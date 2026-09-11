// Tests/ByteSpanTests.swift
import Core
import PropertyBased
import Testing

#if !Embedded
    import Foundation
#endif

@Suite("ByteSpan Unit & Slicing Tests")
struct ByteSpanUnitTests {

    @Test("Empty ByteSpan properties")
    func testEmpty() {
        let empty = ByteSpan()
        let count = empty.count
        #expect(count == 0)
        let isEmpty = empty.isEmpty
        #expect(isEmpty)
        let containsA = empty.contains(0x42)
        #expect(!containsA)
        let firstA = empty.firstIndex(of: 0x42)
        #expect(firstA == nil)
        let crc = empty.crc32()
        #expect(crc == 0)
    }

    @Test("Basic slicing and subviews")
    func testSlicing() {
        let bytes: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80]
        bytes.withSpan { span in
            let bSpan = ByteSpan(span)
            let count = bSpan.count
            #expect(count == 8)
            let isEmpty = bSpan.isEmpty
            #expect(!isEmpty)
            let b0 = bSpan[0]
            let b7 = bSpan[7]
            #expect(b0 == 10)
            #expect(b7 == 80)

            let p = bSpan.prefix(3)
            let pCount = p.count
            #expect(pCount == 3)
            let p0 = p[0]
            let p2 = p[2]
            #expect(p0 == 10 && p2 == 30)

            let s = bSpan.suffix(3)
            let sCount = s.count
            #expect(sCount == 3)
            let s0 = s[0]
            let s2 = s[2]
            #expect(s0 == 60 && s2 == 80)

            let sub = bSpan[2..<6]
            let subCount = sub.count
            #expect(subCount == 4)
            let sub0 = sub[0]
            let sub3 = sub[3]
            #expect(sub0 == 30 && sub3 == 60)

            let d1 = bSpan.dropFirst(5)
            let d1Count = d1.count
            #expect(d1Count == 3)
            let d1_0 = d1[0]
            #expect(d1_0 == 60)

            let d2 = bSpan.dropLast(5)
            let d2Count = d2.count
            #expect(d2Count == 3)
            let d2_2 = d2[2]
            #expect(d2_2 == 30)
        }
    }

    @Test("Python-style negative index slicing")
    func testPythonSlicing() {
        let bytes: [UInt8] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
        bytes.withSpan { span in
            let bSpan = ByteSpan(span)

            // slice(start: 2, end: -2) -> [2, 3, 4, 5, 6, 7]
            let s1 = bSpan.slice(start: 2, end: -2)
            let s1Count = s1.count
            #expect(s1Count == 6)
            let s1_0 = s1[0]
            let s1_5 = s1[5]
            #expect(s1_0 == 2)
            #expect(s1_5 == 7)

            // slice(start: -4) -> [6, 7, 8, 9]
            let s2 = bSpan.slice(start: -4)
            let s2Count = s2.count
            #expect(s2Count == 4)
            let s2_0 = s2[0]
            let s2_3 = s2[3]
            #expect(s2_0 == 6)
            #expect(s2_3 == 9)

            // slice(end: -5) -> [0, 1, 2, 3, 4]
            let s3 = bSpan.slice(end: -5)
            let s3Count = s3.count
            #expect(s3Count == 5)
            let s3_4 = s3[4]
            #expect(s3_4 == 4)
        }
    }

    @Test("Unaligned multi-byte integer reading")
    func testUnalignedReads() {
        var raw: [UInt8] = [0xFF]  // offset 0 is dummy
        let u16Val: UInt16 = 0xABCD
        let u32Val: UInt32 = 0x1234_5678
        let u64Val: UInt64 = 0x0123_4567_89AB_CDEF

        raw.append(contentsOf: withUnsafeBytes(of: u16Val.littleEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: u16Val.bigEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: u32Val.littleEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: u32Val.bigEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: u64Val.littleEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: u64Val.bigEndian) { Array($0) })

        raw.withSpan { span in
            let bSpan = ByteSpan(span)
            var cur = 1

            let r16LE = bSpan.readUInt16LE(at: cur)
            #expect(r16LE == u16Val)
            cur += 2

            let r16BE = bSpan.readUInt16BE(at: cur)
            #expect(r16BE == u16Val)
            cur += 2

            let r32LE = bSpan.readUInt32LE(at: cur)
            #expect(r32LE == u32Val)
            cur += 4

            let r32BE = bSpan.readUInt32BE(at: cur)
            #expect(r32BE == u32Val)
            cur += 4

            let r64LE = bSpan.readUInt64LE(at: cur)
            #expect(r64LE == u64Val)
            cur += 8

            let r64BE = bSpan.readUInt64BE(at: cur)
            #expect(r64BE == u64Val)
        }
    }

    @Test("Fallible non-trapping readers")
    func testFallibleReads() {
        let bytes: [UInt8] = [1, 2, 3]
        bytes.withSpan { span in
            let bSpan = ByteSpan(span)

            let t8_0 = bSpan.tryReadUInt8(at: 0)
            #expect(t8_0 == 1)
            let t8_2 = bSpan.tryReadUInt8(at: 2)
            #expect(t8_2 == 3)
            let t8_3 = bSpan.tryReadUInt8(at: 3)
            #expect(t8_3 == nil)

            let t16_0 = bSpan.tryReadUInt16LE(at: 0)
            #expect(t16_0 == 0x0201)
            let t16_2 = bSpan.tryReadUInt16LE(at: 2)
            #expect(t16_2 == nil)

            let t32_0 = bSpan.tryReadUInt32LE(at: 0)
            #expect(t32_0 == nil)
            let t64_0 = bSpan.tryReadUInt64LE(at: 0)
            #expect(t64_0 == nil)
        }
    }

    @Test("Floating point reading and generic dispatch")
    func testFloatingPointReads() {
        let f32Val: Float32 = 3.14159
        let f64Val: Float64 = 2.718281828459045

        var raw: [UInt8] = []
        raw.append(contentsOf: withUnsafeBytes(of: f32Val.bitPattern.littleEndian) { Array($0) })
        raw.append(contentsOf: withUnsafeBytes(of: f64Val.bitPattern.littleEndian) { Array($0) })

        raw.withSpan { span in
            let bSpan = ByteSpan(span)
            let rF32 = bSpan.readFloat32LE(at: 0)
            #expect(abs(rF32 - f32Val) < 0.0001)

            let rF64 = bSpan.readFloat64LE(at: 4)
            #expect(abs(rF64 - f64Val) < 0.0000001)

            let genU32 = bSpan.read(UInt32.self, at: 0, endianness: .little)
            #expect(genU32 == f32Val.bitPattern)

            let genU64 = bSpan.read(UInt64.self, at: 4, endianness: .little)
            #expect(genU64 == f64Val.bitPattern)
        }
    }

    @Test("SWAR equality, search, and CRC32")
    func testSWARAndCRC32() {
        // Standard CRC32 check vector: "123456789" -> 0xCBF43926
        let digits: [UInt8] = Array("123456789".utf8)
        digits.withSpan { span in
            let bSpan = ByteSpan(span)
            let crc = bSpan.crc32()
            #expect(crc == 0xCBF4_3926)
            let idx5 = bSpan.firstIndex(of: UInt8(ascii: "5"))
            #expect(idx5 == 4)
            let idxZ = bSpan.firstIndex(of: UInt8(ascii: "z"))
            #expect(idxZ == nil)
            let has1 = bSpan.contains(UInt8(ascii: "1"))
            #expect(has1)
            let hasX = bSpan.contains(UInt8(ascii: "x"))
            #expect(!hasX)
        }

        let a1: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]
        let a2: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]
        let a3: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18]

        a1.withSpan { s1 in
            a2.withSpan { s2 in
                a3.withSpan { s3 in
                    let b1 = ByteSpan(s1)
                    let b2 = ByteSpan(s2)
                    let b3 = ByteSpan(s3)
                    let eq12 = (b1 == b2)
                    #expect(eq12)
                    let eq13 = (b1 == b3)
                    #expect(!eq13)
                    let lt13 = (b1 < b3)
                    #expect(lt13)
                }
            }
        }
    }

    @Test("Hex formatting and StringSpan bridge")
    func testHexAndStringBridge() {
        let msg: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        msg.withSpan { span in
            let bSpan = ByteSpan(span)
            var hexBuf = InlineString<16>()
            bSpan.toHex(into: &hexBuf)
            #expect(hexBuf.toString() == "deadbeef")

            #if !Embedded
                #expect(bSpan.toHex() == "deadbeef")
            #endif
        }

        let ascii: [UInt8] = Array("hello world".utf8)
        ascii.withSpan { span in
            let bSpan = ByteSpan(span)
            guard let sSpan = bSpan.asStringSpan() else {
                #expect(Bool(false), "Valid UTF-8 failed asStringSpan")
                return
            }
            #expect(sSpan.toString() == "hello world")
            let backSpan = sSpan.asByteSpan()
            let eq = (backSpan == bSpan)
            #expect(eq)
        }
    }
}

@Suite("ByteReader Sequential Parsing Tests")
struct ByteReaderTests {

    @Test("Sequential binary packet decoding")
    func testPacketDecoding() {
        var raw: [UInt8] = []
        raw.append(contentsOf: withUnsafeBytes(of: UInt16(0x5A5A).littleEndian) { Array($0) })
        raw.append(1)
        raw.append(42)
        raw.append(contentsOf: withUnsafeBytes(of: UInt32(4).littleEndian) { Array($0) })
        raw.append(contentsOf: [0x10, 0x20, 0x30, 0x40])

        raw.withSpan { span in
            var reader = ByteReader(ByteSpan(span))
            let rem0 = reader.remaining
            #expect(rem0 == 12)
            let read0 = reader.bytesRead
            #expect(read0 == 0)
            let atEnd0 = reader.isAtEnd
            #expect(!atEnd0)

            let magic = reader.readUInt16LE()
            #expect(magic == 0x5A5A)
            let read2 = reader.bytesRead
            #expect(read2 == 2)

            let version = reader.readUInt8()
            #expect(version == 1)

            let cmd = reader.readUInt8()
            #expect(cmd == 42)

            let len = reader.readUInt32LE()
            #expect(len == 4)

            let payload = reader.readBytes(Int(len))
            let payloadCount = payload.count
            #expect(payloadCount == 4)
            let p0 = payload[0]
            let p3 = payload[3]
            #expect(p0 == 0x10 && p3 == 0x40)

            let atEnd = reader.isAtEnd
            #expect(atEnd)
            let remFinal = reader.remaining
            #expect(remFinal == 0)
            let readFinal = reader.bytesRead
            #expect(readFinal == 12)
        }
    }

    @Test("Fallible sequential reading")
    func testFallibleReader() {
        let bytes: [UInt8] = [0xAA, 0xBB]
        bytes.withSpan { span in
            var reader = ByteReader(ByteSpan(span))

            let b1 = reader.tryReadUInt8()
            #expect(b1 == 0xAA)

            let u16 = reader.tryReadUInt16LE()
            #expect(u16 == nil)

            let b2 = reader.tryReadUInt8()
            #expect(b2 == 0xBB)
            let atEnd = reader.isAtEnd
            #expect(atEnd)

            let b3 = reader.tryReadUInt8()
            #expect(b3 == nil)
        }
    }
}

@Suite("MutableByteSpan & ByteWriter Tests")
struct MutableByteSpanAndWriterTests {

    @Test("MutableByteSpan in-place mutations")
    func testMutableSpanMutations() {
        var buffer: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0]
        buffer.withMutableByteSpan { byteSpan in
            let count = byteSpan.count
            #expect(count == 8)

            byteSpan.writeUInt8(0x42, at: 0)
            byteSpan.writeUInt16LE(0x1234, at: 1)
            byteSpan.writeUInt32BE(0xAABB_CCDD, at: 3)
            byteSpan.writeInt8(-1, at: 7)

            let ro = byteSpan.asReadOnlySpan()
            let r0 = ro[0]
            #expect(r0 == 0x42)
            let r1 = ro.readUInt16LE(at: 1)
            #expect(r1 == 0x1234)
            let r3 = ro.readUInt32BE(at: 3)
            #expect(r3 == 0xAABB_CCDD)
            let r7 = ro.readInt8(at: 7)
            #expect(r7 == -1)
        }
    }

    @Test("ByteWriter round-trip encoding")
    func testByteWriterRoundTrip() {
        var storage: [UInt8] = Array(repeating: 0, count: 16)
        storage.withByteWriter { writer in
            let rem0 = writer.remaining
            #expect(rem0 == 16)
            let written0 = writer.bytesWritten
            #expect(written0 == 0)

            writer.writeUInt16LE(0xBEEF)
            writer.writeUInt32LE(0xCAFE_BABE)
            writer.writeUInt8(7)

            let written1 = writer.bytesWritten
            #expect(written1 == 7)
            let rem1 = writer.remaining
            #expect(rem1 == 9)
        }

        storage.withSpan { span in
            var reader = ByteReader(ByteSpan(span))
            let r16 = reader.readUInt16LE()
            #expect(r16 == 0xBEEF)
            let r32 = reader.readUInt32LE()
            #expect(r32 == 0xCAFE_BABE)
            let r8 = reader.readUInt8()
            #expect(r8 == 7)
        }
    }
}

@Suite("ByteBuffer Dynamic Growth Tests")
struct ByteBufferTests {

    @Test("Dynamic appending and growth")
    func testGrowth() {
        var buf = ByteBuffer(capacity: 16)
        let c0 = buf.count
        #expect(c0 == 0)
        let cap0 = buf.capacity
        #expect(cap0 >= 16)
        let empty0 = buf.isEmpty
        #expect(empty0)

        for i in 0..<100 {
            buf.append(UInt8(i & 0xFF))
        }

        let c100 = buf.count
        #expect(c100 == 100)
        let cap100 = buf.capacity
        #expect(cap100 >= 100)
        let empty100 = buf.isEmpty
        #expect(!empty100)

        do {
            let span = buf.asSpan()
            let spanCount = span.count
            #expect(spanCount == 100)
            for i in 0..<100 {
                let b = span[i]
                #expect(b == UInt8(i & 0xFF))
            }
        }

        buf.removeAll(keepingCapacity: true)
        let cReset = buf.count
        #expect(cReset == 0)
        let capReset = buf.capacity
        #expect(capReset >= 100)
    }

    @Test("Binary integer appending in ByteBuffer")
    func testBinaryAppends() {
        var buf = ByteBuffer(capacity: 32)
        buf.appendUInt16LE(0x1234)
        buf.appendUInt32BE(0x89AB_CDEF)
        buf.appendUInt64LE(0x0102_0304_0506_0708)

        let count = buf.count
        #expect(count == 14)

        let span = buf.asSpan()
        let r16 = span.readUInt16LE(at: 0)
        #expect(r16 == 0x1234)
        let r32 = span.readUInt32BE(at: 2)
        #expect(r32 == 0x89AB_CDEF)
        let r64 = span.readUInt64LE(at: 6)
        #expect(r64 == 0x0102_0304_0506_0708)
    }

    #if !Embedded
        @Test("Foundation Data bridge")
        func testFoundationBridge() {
            var buf = ByteBuffer(capacity: 16)
            buf.append(0xDE)
            buf.append(0xAD)

            let data = buf.asData
            #expect(data.count == 2)
            #expect(data[0] == 0xDE && data[1] == 0xAD)

            let roundTrip = ByteBuffer(data: data)
            let rtCount = roundTrip.count
            #expect(rtCount == 2)
            let rt0 = roundTrip.asSpan()[0]
            #expect(rt0 == 0xDE)
        }
    #endif
}

@Suite("InlineByteBuffer Stack Inline Tests")
struct InlineByteBufferTests {

    @Test("InlineByteBuffer basic operations")
    func testInlineOps() {
        var fBuf = InlineByteBuffer<32>()
        let c0 = fBuf.count
        #expect(c0 == 0)
        let cap = fBuf.capacity
        #expect(cap == 32)
        let rem0 = fBuf.remainingCapacity
        #expect(rem0 == 32)
        let empty0 = fBuf.isEmpty
        #expect(empty0)
        let full0 = fBuf.isFull
        #expect(!full0)

        fBuf.appendUInt16LE(0x55AA)
        fBuf.appendUInt32LE(0x1234_5678)
        let c6 = fBuf.count
        #expect(c6 == 6)
        let rem6 = fBuf.remainingCapacity
        #expect(rem6 == 26)

        do {
            let span = fBuf.asSpan()
            let sCount = span.count
            #expect(sCount == 6)
            let r16 = span.readUInt16LE(at: 0)
            #expect(r16 == 0x55AA)
            let r32 = span.readUInt32LE(at: 2)
            #expect(r32 == 0x1234_5678)
        }

        fBuf.withMutableSpan { mutSpan in
            mutSpan.writeUInt16LE(0x77BB, at: 0)
        }

        let r16_mut = fBuf.asSpan().readUInt16LE(at: 0)
        #expect(r16_mut == 0x77BB)
    }

    @Test("InlineByteBuffer tryAppend bounds enforcement")
    func testInlineBounds() {
        var fBuf = InlineByteBuffer<4>()
        let app1 = fBuf.tryAppend(1)
        #expect(app1)
        let app2 = fBuf.tryAppend(2)
        #expect(app2)
        let app3 = fBuf.tryAppend(3)
        #expect(app3)
        let app4 = fBuf.tryAppend(4)
        #expect(app4)
        let full = fBuf.isFull
        #expect(full)
        let app5 = fBuf.tryAppend(5)
        #expect(!app5)
        let count = fBuf.count
        #expect(count == 4)

        fBuf.removeAll()
        let cReset = fBuf.count
        #expect(cReset == 0)
        let empty = fBuf.isEmpty
        #expect(empty)
    }
}

@Suite("Binary Fuzz & Property-Based Tests")
struct BinaryPropertyTests {

    @Test("SWAR equality matches standard array equality")
    func testSWARMemcmpProperty() async {
        let bytesGen = Gen<[UInt8]>.bytes(count: 0...64)
        await propertyCheck(input: bytesGen, bytesGen) { a1, a2 in
            a1.withSpan { s1 in
                a2.withSpan { s2 in
                    let b1 = ByteSpan(s1)
                    let b2 = ByteSpan(s2)
                    let eq = (b1 == b2)
                    let expectedEq = (a1 == a2)
                    #expect(eq == expectedEq)

                    let lt = (b1 < b2)
                    let expectedLt = a1.lexicographicallyPrecedes(a2)
                    #expect(lt == expectedLt)
                }
            }
        }
    }

    @Test("SIMD byte find equivalence to linear search")
    func testSIMDByteFindProperty() async {
        let bytesGen = Gen<[UInt8]>.bytes(count: 0...128)
        let targetGen = Gen<UInt8>.byte()
        await propertyCheck(input: bytesGen, targetGen) { bytes, target in
            bytes.withSpan { span in
                let bSpan = ByteSpan(span)
                let idx = bSpan.firstIndex(of: target)
                let expectedIdx = bytes.firstIndex(of: target)
                #expect(idx == expectedIdx)

                let contains = bSpan.contains(target)
                let expectedContains = bytes.contains(target)
                #expect(contains == expectedContains)
            }
        }
    }

    @Test("CRC32 detects single-byte and bit-flip corruptions")
    func testCRC32FuzzSensitivity() async {
        let bytesGen = Gen<[UInt8]>.bytes(count: 4...64)
        await propertyCheck(input: bytesGen) { bytes in
            let origCRC = bytes.withSpan { ByteSpan($0).crc32() }

            var corrupted = bytes
            let flipIdx = corrupted.count / 2
            corrupted[flipIdx] ^= 0x01

            let corruptedCRC = corrupted.withSpan { ByteSpan($0).crc32() }
            #expect(origCRC != corruptedCRC)
        }
    }

    @Test("Unaligned reading produces identical integers across all byte offsets")
    func testUnalignedReadingProperty() async {
        let u16Gen = Gen<UInt16>.value(in: 0...UInt16.max)
        let u32Gen = Gen<UInt32>.value(in: 0...UInt32.max)
        let u64Gen = Gen<UInt64>.value(in: 0...UInt64.max)
        let padGen = Gen<Int>.value(in: 0...7)

        await propertyCheck(input: u16Gen, u32Gen, u64Gen, padGen) { u16, u32, u64, pad in
            var raw = [UInt8](repeating: 0xEE, count: pad)
            raw.append(contentsOf: withUnsafeBytes(of: u16.littleEndian) { Array($0) })
            raw.append(contentsOf: withUnsafeBytes(of: u16.bigEndian) { Array($0) })
            raw.append(contentsOf: withUnsafeBytes(of: u32.littleEndian) { Array($0) })
            raw.append(contentsOf: withUnsafeBytes(of: u32.bigEndian) { Array($0) })
            raw.append(contentsOf: withUnsafeBytes(of: u64.littleEndian) { Array($0) })
            raw.append(contentsOf: withUnsafeBytes(of: u64.bigEndian) { Array($0) })

            raw.withSpan { span in
                let bSpan = ByteSpan(span)
                var cur = pad

                let r16LE = bSpan.readUInt16LE(at: cur)
                #expect(r16LE == u16)
                cur += 2

                let r16BE = bSpan.readUInt16BE(at: cur)
                #expect(r16BE == u16)
                cur += 2

                let r32LE = bSpan.readUInt32LE(at: cur)
                #expect(r32LE == u32)
                cur += 4

                let r32BE = bSpan.readUInt32BE(at: cur)
                #expect(r32BE == u32)
                cur += 4

                let r64LE = bSpan.readUInt64LE(at: cur)
                #expect(r64LE == u64)
                cur += 8

                let r64BE = bSpan.readUInt64BE(at: cur)
                #expect(r64BE == u64)
            }
        }
    }

    @Test("Wire packet parsing and checksum verification")
    func testPacketWireFuzzing() async {
        let packetGen = Gen<ArbitraryBinaryPacket>.packet(maxPayloadSize: 64)
        await propertyCheck(input: packetGen) { packet in
            packet.rawBytes.withSpan { span in
                var reader = ByteReader(ByteSpan(span))
                let magic = reader.readUInt16LE()
                #expect(magic == packet.magic)

                let version = reader.readUInt8()
                #expect(version == packet.version)

                let cmd = reader.readUInt8()
                #expect(cmd == packet.commandId)

                let seq = reader.readUInt32LE()
                #expect(seq == packet.sequence)

                let len = reader.readUInt32LE()
                #expect(len == UInt32(packet.payload.count))

                let payloadSpan = reader.readBytes(Int(len))
                let pCount = payloadSpan.count
                #expect(pCount == packet.payload.count)
                for i in 0..<pCount {
                    let b = payloadSpan[i]
                    #expect(b == packet.payload[i])
                }

                let crc = reader.readUInt32LE()
                #expect(crc == packet.checksum)

                let atEnd = reader.isAtEnd
                #expect(atEnd)
            }
        }
    }

    @Test("ByteBuffer differential fuzzing against standard array")
    func testByteBufferStateMachineFuzz() async {
        let opsGen = Gen<[ByteBufferOp]>.byteBufferOps(count: 1...25, maxBytesLength: 16)
        await propertyCheck(input: opsGen) { ops in
            var buf = ByteBuffer(capacity: 16)
            var ref = [UInt8]()

            for op in ops {
                switch op {
                case .appendByte(let b):
                    buf.append(b)
                    ref.append(b)
                case .appendBytes(let bytes):
                    bytes.withSpan { s in
                        buf.append(bytes: ByteSpan(s))
                    }
                    ref.append(contentsOf: bytes)
                case .appendUInt16(let val, let endian):
                    if endian == .little {
                        buf.appendUInt16LE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.littleEndian) { Array($0) })
                    } else {
                        buf.appendUInt16BE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.bigEndian) { Array($0) })
                    }
                case .appendUInt32(let val, let endian):
                    if endian == .little {
                        buf.appendUInt32LE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.littleEndian) { Array($0) })
                    } else {
                        buf.appendUInt32BE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.bigEndian) { Array($0) })
                    }
                case .appendUInt64(let val, let endian):
                    if endian == .little {
                        buf.appendUInt64LE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.littleEndian) { Array($0) })
                    } else {
                        buf.appendUInt64BE(val)
                        ref.append(contentsOf: withUnsafeBytes(of: val.bigEndian) { Array($0) })
                    }
                case .removeAll(let keepCap):
                    buf.removeAll(keepingCapacity: keepCap)
                    ref.removeAll()
                }
            }

            let bCount = buf.count
            #expect(bCount == ref.count)
            let span = buf.asSpan()
            for i in 0..<ref.count {
                let b = span[i]
                #expect(b == ref[i])
            }
        }
    }

    @Test("Python-style slicing equivalence across arbitrary bounds")
    func testPythonSliceFuzz() async {
        let bytesGen = Gen<[UInt8]>.bytes(count: 1...20)
        let queryGen = Gen<ArbitrarySliceQuery>.sliceQuery(bufferLength: 20)

        await propertyCheck(input: bytesGen, queryGen) { bytes, query in
            bytes.withSpan { span in
                let bSpan = ByteSpan(span)
                let sub = bSpan.slice(start: query.start, end: query.end)

                let len = bytes.count
                var s = query.start ?? 0
                if s < 0 { s += len }
                s = max(0, min(len, s))

                var e = query.end ?? len
                if e < 0 { e += len }
                e = max(0, min(len, e))

                let expectedCount = max(0, e - s)
                let subCount = sub.count
                #expect(subCount == expectedCount)

                for i in 0..<expectedCount {
                    let b = sub[i]
                    #expect(b == bytes[s + i])
                }
            }
        }
    }
}
