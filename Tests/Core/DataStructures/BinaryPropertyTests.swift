import Core
import PropertyBased
import Testing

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
