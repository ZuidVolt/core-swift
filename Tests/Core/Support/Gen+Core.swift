import Core
import PropertyBased

/// Model operations shared by the inline and fixed small-list state machines.
/// Both `InlineList` (stack-resident) and `FixedList` (single heap allocation)
/// expose identical append/pop/update/removeAll semantics, so one operation
/// enum drives both harnesses — keeping them in sync by construction.
enum SmallListOp: Sendable, Equatable {
    case append(Int)
    case tryAppend(Int)
    case popLast
    case update(index: Int, value: Int)
    case removeAll
}

enum ListOp: Sendable, Equatable {
    case append(Int)
    case insert(index: Int, value: Int)
    case remove(index: Int)
    case swapRemove(index: Int)
    case popLast
    case update(index: Int, value: Int)
    case swapAt(i: Int, j: Int)
    case reserveCapacity(Int)
    case shrinkToFit
    case removeAll(keepingCapacity: Bool)
}

struct AllocationRequest: Sendable, Equatable {
    let size: Int
    let alignment: Int

    init(size: Int, alignment: Int) {
        self.size = size
        self.alignment = alignment
    }
}

extension Gen where Value == SmallListOp {
    /// Produces a generator of single small-list operations with bounded indices and values.
    static func smallListOp(
        maxIndex: Int = 32,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<SmallListOp, Shrink.None<SmallListOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...4, using: &rng)
            let val = Int.random(in: valueRange, using: &rng)
            switch kind {
            case 0:
                return .append(val)
            case 1:
                return .tryAppend(val)
            case 2:
                return .popLast
            case 3:
                let idx = maxIndex > 0 ? Int.random(in: 0..<maxIndex, using: &rng) : 0
                return .update(index: idx, value: val)
            default:
                return .removeAll
            }
        }
    }
}

extension Gen where Value == [SmallListOp] {
    /// Produces a generator of sequences of small-list operations.
    static func smallListOps(
        count: ClosedRange<Int> = 1...50,
        maxIndex: Int = 32,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<[SmallListOp], Shrink.None<[SmallListOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<SmallListOp>.smallListOp(maxIndex: maxIndex, valueRange: valueRange)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == ListOp {
    /// Produces a generator of single List operations.
    static func listOp(
        maxIndex: Int = 32,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<ListOp, Shrink.None<ListOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...9, using: &rng)
            let val = Int.random(in: valueRange, using: &rng)
            let idx = maxIndex > 0 ? Int.random(in: 0..<maxIndex, using: &rng) : 0
            switch kind {
            case 0:
                return .append(val)
            case 1:
                return .insert(index: idx, value: val)
            case 2:
                return .remove(index: idx)
            case 3:
                return .swapRemove(index: idx)
            case 4:
                return .popLast
            case 5:
                return .update(index: idx, value: val)
            case 6:
                let j = maxIndex > 0 ? Int.random(in: 0..<maxIndex, using: &rng) : 0
                return .swapAt(i: idx, j: j)
            case 7:
                return .reserveCapacity(Int.random(in: 0...128, using: &rng))
            case 8:
                return .shrinkToFit
            default:
                return .removeAll(keepingCapacity: Bool.random(using: &rng))
            }
        }
    }
}

extension Gen where Value == [ListOp] {
    /// Produces a generator of sequences of List operations.
    static func listOps(
        count: ClosedRange<Int> = 1...60,
        maxIndex: Int = 32,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<[ListOp], Shrink.None<[ListOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<ListOp>.listOp(maxIndex: maxIndex, valueRange: valueRange)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == AllocationRequest {
    /// Produces a generator of allocation requests with random size and power-of-two alignment.
    static func allocationRequest(
        maxSize: Int = 512,
        maxPowerOfTwoAlign: Int = 6
    ) -> Generator<AllocationRequest, Shrink.None<AllocationRequest>> {
        Generator { rng in
            let size = Int.random(in: 1...maxSize, using: &rng)
            let power = Int.random(in: 0...maxPowerOfTwoAlign, using: &rng)
            return AllocationRequest(size: size, alignment: 1 << power)
        }
    }
}

extension Gen where Value == [AllocationRequest] {
    /// Produces a generator of batches of allocation requests.
    static func allocationBatch(
        count: ClosedRange<Int> = 1...30,
        maxSize: Int = 512,
        maxPowerOfTwoAlign: Int = 6
    ) -> Generator<[AllocationRequest], Shrink.None<[AllocationRequest]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let reqGen = Gen<AllocationRequest>.allocationRequest(
                maxSize: maxSize, maxPowerOfTwoAlign: maxPowerOfTwoAlign)
            return (0..<n).map { _ in reqGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == Int {
    /// Generates power-of-two alignments from 1 up to 2^maxPower.
    static func alignmentPowerOfTwo(maxPower: Int = 6) -> Generator<Int, Shrink.None<Int>> {
        Generator { rng in
            let power = Int.random(in: 0...maxPower, using: &rng)
            return 1 << power
        }
    }
}

// ============================================================================
// JSON Generators
// ============================================================================

struct ArbitraryJSONField: Sendable, Equatable {
    let key: String
    let value: Int
}

struct ArbitraryJSONDocument: Sendable, Equatable {
    let fields: [ArbitraryJSONField]
    let jsonString: String
}

extension Gen where Value == String {
    /// Generates random JSON whitespace (spaces, tabs, newlines, carriage returns) of given length.
    static func jsonWhitespace(maxBytes: Int = 32) -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let count = Int.random(in: 0...maxBytes, using: &rng)
            let wsChars: [Character] = [" ", "\t", "\n", "\r"]
            var result = ""
            for _ in 0..<count {
                let c = wsChars[Int.random(in: 0..<wsChars.count, using: &rng)]
                result.append(c)
            }
            return result
        }
    }

    /// Generates valid alphanumeric JSON keys.
    static func jsonKey(minLength: Int = 2, maxLength: Int = 12) -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let len = Int.random(in: minLength...maxLength, using: &rng)
            let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
            let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
            var key = String(letters[Int.random(in: 0..<letters.count, using: &rng)])
            for _ in 1..<len {
                key.append(chars[Int.random(in: 0..<chars.count, using: &rng)])
            }
            return key
        }
    }

    /// Generates malformed / corrupted JSON strings for fuzz and resilience testing.
    static func malformedJSON() -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let kind = Int.random(in: 0...7, using: &rng)
            switch kind {
            case 0:
                return "{\"key\": \"val\\"
            case 1:
                return "{\"key\": \"val"
            case 2:
                return "{\"key\": 123"
            case 3:
                return "{\"key\": [1, 2}"
            case 4:
                return "{\"key\" 42}"
            case 5:
                return "{\"key\": 0123}"
            case 6:
                return String(repeating: "{\"a\":", count: 70) + "1" + String(repeating: "}", count: 70)
            default:
                let len = Int.random(in: 1...64, using: &rng)
                var bytes: [UInt8] = []
                for _ in 0..<len {
                    bytes.append(UInt8.random(in: 0...255, using: &rng))
                }
                return String(decoding: bytes, as: UTF8.self)
            }
        }
    }
}

extension Gen where Value == ArbitraryJSONDocument {
    /// Generates a valid JSON document with unique keys, integer values, and random SIMD whitespace.
    static func jsonDocument(
        fieldCount: ClosedRange<Int> = 1...10,
        maxWhitespace: Int = 32
    ) -> Generator<ArbitraryJSONDocument, Shrink.None<ArbitraryJSONDocument>> {
        Generator { rng in
            let n = Int.random(in: fieldCount, using: &rng)
            let keyGen = Gen<String>.jsonKey()
            let wsGen = Gen<String>.jsonWhitespace(maxBytes: maxWhitespace)

            var fields: [ArbitraryJSONField] = []
            var seenKeys: Set<String> = []

            for i in 0..<n {
                var k = keyGen.run(using: &rng)
                while seenKeys.contains(k) {
                    k = "\(k)_\(i)"
                }
                seenKeys.insert(k)
                let v = Int.random(in: -100_000...100_000, using: &rng)
                fields.append(ArbitraryJSONField(key: k, value: v))
            }

            var json = wsGen.run(using: &rng) + "{"
            for (idx, field) in fields.enumerated() {
                json += wsGen.run(using: &rng)
                json += "\"\(field.key)\""
                json += wsGen.run(using: &rng) + ":" + wsGen.run(using: &rng)
                json += "\(field.value)"
                if idx + 1 < fields.count {
                    json += wsGen.run(using: &rng) + ","
                }
            }
            json += wsGen.run(using: &rng) + "}" + wsGen.run(using: &rng)

            return ArbitraryJSONDocument(fields: fields, jsonString: json)
        }
    }
}

// ============================================================================
// Binary & Wire Protocol Generators
// ============================================================================

enum ByteBufferOp: Sendable, Equatable {
    case appendByte(UInt8)
    case appendBytes([UInt8])
    case appendUInt16(UInt16, Endianness)
    case appendUInt32(UInt32, Endianness)
    case appendUInt64(UInt64, Endianness)
    case removeAll(keepingCapacity: Bool)
}

enum InlineByteBufferOp: Sendable, Equatable {
    case appendByte(UInt8)
    case tryAppendByte(UInt8)
    case appendBytes([UInt8])
    case appendUInt16(UInt16, Endianness)
    case appendUInt32(UInt32, Endianness)
    case appendUInt64(UInt64, Endianness)
    case removeAll
}

struct ArbitraryBinaryPacket: Sendable, Equatable {
    let magic: UInt16
    let version: UInt8
    let commandId: UInt8
    let sequence: UInt32
    let payload: [UInt8]
    let checksum: UInt32
    let rawBytes: [UInt8]
}

struct ArbitrarySliceQuery: Sendable, Equatable {
    let start: Int?
    let end: Int?
}

struct UnalignedBinaryBuffer: Sendable, Equatable {
    let offset: Int
    let raw: [UInt8]
}

extension Gen where Value == UInt8 {
    /// Generates a single random byte in 0...255.
    static func byte() -> Generator<UInt8, Shrink.None<UInt8>> {
        Generator { rng in
            UInt8.random(in: 0...255, using: &rng)
        }
    }

    /// Generates a single byte within a restricted range.
    static func byte(in range: ClosedRange<UInt8>) -> Generator<UInt8, Shrink.None<UInt8>> {
        Generator { rng in
            UInt8.random(in: range, using: &rng)
        }
    }
}

extension Gen where Value == Endianness {
    /// Generates random endianness (.little or .big).
    static func endianness() -> Generator<Endianness, Shrink.None<Endianness>> {
        Generator { rng in
            Bool.random(using: &rng) ? .little : .big
        }
    }
}

extension Gen where Value == [UInt8] {
    /// Generates random byte sequences of variable length.
    static func bytes(
        count: ClosedRange<Int> = 0...256
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            var result = [UInt8]()
            result.reserveCapacity(n)
            for _ in 0..<n {
                result.append(UInt8.random(in: 0...255, using: &rng))
            }
            return result
        }
    }

    /// Generates repeating structured byte patterns for SIMD SWAR fuzzing.
    static func patternBytes(
        pattern: [UInt8],
        repeatCount: ClosedRange<Int> = 1...16
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            let reps = Int.random(in: repeatCount, using: &rng)
            var result = [UInt8]()
            result.reserveCapacity(pattern.count * reps)
            for _ in 0..<reps {
                result.append(contentsOf: pattern)
            }
            return result
        }
    }

    /// Fuzzes an existing byte payload by applying bit flips, substitutions, truncations, and insertions.
    static func fuzzedBytes(
        base: [UInt8],
        mutationCount: ClosedRange<Int> = 1...5
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            guard !base.isEmpty else {
                return [UInt8.random(in: 0...255, using: &rng)]
            }
            var mutated = base
            let mutations = Int.random(in: mutationCount, using: &rng)
            for _ in 0..<mutations {
                let kind = Int.random(in: 0...4, using: &rng)
                switch kind {
                case 0:
                    // Bit flip
                    let idx = Int.random(in: 0..<mutated.count, using: &rng)
                    let bit = 1 << Int.random(in: 0...7, using: &rng)
                    mutated[idx] ^= UInt8(bit)
                case 1:
                    // Replace byte
                    let idx = Int.random(in: 0..<mutated.count, using: &rng)
                    mutated[idx] = UInt8.random(in: 0...255, using: &rng)
                case 2:
                    // Truncate
                    if mutated.count > 1 {
                        mutated.removeLast()
                    }
                case 3:
                    // Insert byte
                    let idx = Int.random(in: 0...mutated.count, using: &rng)
                    mutated.insert(UInt8.random(in: 0...255, using: &rng), at: idx)
                default:
                    // Duplicate random slice
                    if mutated.count >= 2 {
                        let i1 = Int.random(in: 0..<mutated.count - 1, using: &rng)
                        let i2 = Int.random(in: i1 + 1..<mutated.count, using: &rng)
                        let slice = Array(mutated[i1...i2])
                        mutated.append(contentsOf: slice)
                    }
                }
            }
            return mutated
        }
    }
}

extension Gen where Value == UnalignedBinaryBuffer {
    /// Generates a payload prefixed by a random padding offset (0...7 bytes) to force unaligned access.
    static func unalignedBuffer(
        payload: [UInt8],
        maxPadding: Int = 7
    ) -> Generator<UnalignedBinaryBuffer, Shrink.None<UnalignedBinaryBuffer>> {
        Generator { rng in
            let padding = Int.random(in: 0...maxPadding, using: &rng)
            var raw = [UInt8]()
            raw.reserveCapacity(padding + payload.count)
            for _ in 0..<padding {
                raw.append(UInt8.random(in: 0...255, using: &rng))
            }
            raw.append(contentsOf: payload)
            return UnalignedBinaryBuffer(offset: padding, raw: raw)
        }
    }
}

extension Gen where Value == ArbitraryBinaryPacket {
    /// Generates a valid wire-format binary packet with verified CRC32 checksum.
    static func packet(
        maxPayloadSize: Int = 128
    ) -> Generator<ArbitraryBinaryPacket, Shrink.None<ArbitraryBinaryPacket>> {
        Generator { rng in
            let magic: UInt16 = 0x5A5A
            let version: UInt8 = UInt8.random(in: 1...4, using: &rng)
            let commandId: UInt8 = UInt8.random(in: 0...255, using: &rng)
            let sequence: UInt32 = UInt32.random(in: 0...UInt32.max, using: &rng)
            let payloadLen = Int.random(in: 0...maxPayloadSize, using: &rng)
            var payload = [UInt8]()
            payload.reserveCapacity(payloadLen)
            for _ in 0..<payloadLen {
                payload.append(UInt8.random(in: 0...255, using: &rng))
            }

            var header = [UInt8]()
            header.reserveCapacity(12 + payloadLen)
            // Magic 2 bytes LE
            header.append(UInt8(truncatingIfNeeded: magic))
            header.append(UInt8(truncatingIfNeeded: magic >> 8))
            // Version 1 byte
            header.append(version)
            // Command ID 1 byte
            header.append(commandId)
            // Sequence 4 bytes LE
            for i in 0..<4 {
                header.append(UInt8(truncatingIfNeeded: sequence >> (i * 8)))
            }
            // Payload Length 4 bytes LE
            let lenU32 = UInt32(payloadLen)
            for i in 0..<4 {
                header.append(UInt8(truncatingIfNeeded: lenU32 >> (i * 8)))
            }
            header.append(contentsOf: payload)

            let checksum = header.withSpan { span in
                ByteSpan(span).crc32()
            }

            var rawBytes = header
            // Checksum 4 bytes LE
            for i in 0..<4 {
                rawBytes.append(UInt8(truncatingIfNeeded: checksum >> (i * 8)))
            }

            return ArbitraryBinaryPacket(
                magic: magic,
                version: version,
                commandId: commandId,
                sequence: sequence,
                payload: payload,
                checksum: checksum,
                rawBytes: rawBytes
            )
        }
    }

    /// Generates a corrupted packet (bad magic, bad CRC, truncated header/payload) for fuzzing parser resilience.
    static func corruptedPacket(
        maxPayloadSize: Int = 128
    ) -> Generator<ArbitraryBinaryPacket, Shrink.None<ArbitraryBinaryPacket>> {
        Generator { rng in
            let valid = Gen<ArbitraryBinaryPacket>.packet(maxPayloadSize: maxPayloadSize).run(using: &rng)
            var raw = valid.rawBytes
            let kind = Int.random(in: 0...3, using: &rng)
            switch kind {
            case 0:
                // Corrupt magic header
                raw[0] ^= 0xFF
            case 1:
                // Corrupt checksum
                let lastIdx = raw.count - 1
                raw[lastIdx] ^= 0x55
            case 2:
                // Truncate packet
                let chop = Int.random(in: 1...min(8, raw.count), using: &rng)
                raw.removeLast(chop)
            default:
                // Flip bit in payload
                if valid.payload.count > 0 {
                    let offset = 12 + Int.random(in: 0..<valid.payload.count, using: &rng)
                    raw[offset] ^= 0x80
                } else {
                    raw[0] ^= 0x11
                }
            }
            return ArbitraryBinaryPacket(
                magic: valid.magic,
                version: valid.version,
                commandId: valid.commandId,
                sequence: valid.sequence,
                payload: valid.payload,
                checksum: valid.checksum,
                rawBytes: raw
            )
        }
    }
}

extension Gen where Value == ByteBufferOp {
    /// Generates a single operation on a dynamic ByteBuffer.
    static func byteBufferOp(
        maxBytesLength: Int = 32
    ) -> Generator<ByteBufferOp, Shrink.None<ByteBufferOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...5, using: &rng)
            let endianness: Endianness = Bool.random(using: &rng) ? .little : .big
            switch kind {
            case 0:
                return .appendByte(UInt8.random(in: 0...255, using: &rng))
            case 1:
                let len = Int.random(in: 0...maxBytesLength, using: &rng)
                var bytes = [UInt8]()
                for _ in 0..<len {
                    bytes.append(UInt8.random(in: 0...255, using: &rng))
                }
                return .appendBytes(bytes)
            case 2:
                return .appendUInt16(UInt16.random(in: 0...UInt16.max, using: &rng), endianness)
            case 3:
                return .appendUInt32(UInt32.random(in: 0...UInt32.max, using: &rng), endianness)
            case 4:
                return .appendUInt64(UInt64.random(in: 0...UInt64.max, using: &rng), endianness)
            default:
                return .removeAll(keepingCapacity: Bool.random(using: &rng))
            }
        }
    }
}

extension Gen where Value == [ByteBufferOp] {
    /// Generates a sequence of operations on a dynamic ByteBuffer.
    static func byteBufferOps(
        count: ClosedRange<Int> = 1...50,
        maxBytesLength: Int = 32
    ) -> Generator<[ByteBufferOp], Shrink.None<[ByteBufferOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<ByteBufferOp>.byteBufferOp(maxBytesLength: maxBytesLength)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == InlineByteBufferOp {
    /// Generates a single operation on an inline InlineByteBuffer.
    static func inlineByteBufferOp(
        maxBytesLength: Int = 8
    ) -> Generator<InlineByteBufferOp, Shrink.None<InlineByteBufferOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...6, using: &rng)
            let endianness: Endianness = Bool.random(using: &rng) ? .little : .big
            switch kind {
            case 0:
                return .appendByte(UInt8.random(in: 0...255, using: &rng))
            case 1:
                return .tryAppendByte(UInt8.random(in: 0...255, using: &rng))
            case 2:
                let len = Int.random(in: 0...maxBytesLength, using: &rng)
                var bytes = [UInt8]()
                for _ in 0..<len {
                    bytes.append(UInt8.random(in: 0...255, using: &rng))
                }
                return .appendBytes(bytes)
            case 3:
                return .appendUInt16(UInt16.random(in: 0...UInt16.max, using: &rng), endianness)
            case 4:
                return .appendUInt32(UInt32.random(in: 0...UInt32.max, using: &rng), endianness)
            case 5:
                return .appendUInt64(UInt64.random(in: 0...UInt64.max, using: &rng), endianness)
            default:
                return .removeAll
            }
        }
    }
}

extension Gen where Value == [InlineByteBufferOp] {
    /// Generates a sequence of operations on an inline InlineByteBuffer.
    static func inlineByteBufferOps(
        count: ClosedRange<Int> = 1...30,
        maxBytesLength: Int = 8
    ) -> Generator<[InlineByteBufferOp], Shrink.None<[InlineByteBufferOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<InlineByteBufferOp>.inlineByteBufferOp(maxBytesLength: maxBytesLength)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == ArbitrarySliceQuery {
    /// Generates Python-style slice queries including negative and nil bounds.
    static func sliceQuery(
        bufferLength: Int
    ) -> Generator<ArbitrarySliceQuery, Shrink.None<ArbitrarySliceQuery>> {
        Generator { rng in
            let spanLen = max(1, bufferLength)
            let range = -(spanLen + 5)...(spanLen + 5)

            let hasStart = Bool.random(using: &rng)
            let hasEnd = Bool.random(using: &rng)

            let start: Int? = hasStart ? Int.random(in: range, using: &rng) : nil
            let end: Int? = hasEnd ? Int.random(in: range, using: &rng) : nil

            return ArbitrarySliceQuery(start: start, end: end)
        }
    }
}

// MARK: - I/O Property Testing Generators

enum DescriptorOp: Sendable, Equatable {
    case write([UInt8])
    case read(count: Int)
    case seek(offset: Int64, whence: FS.SeekOrigin)
    case sync
    case truncate(Int64)
    case setNonBlocking(Bool)
}

extension Gen where Value == [UInt8] {
    /// Generates arbitrary byte arrays with common I/O boundary lengths (0, 1, 16, 512, 4096, 8192).
    static func ioBytes(
        sizeRange: ClosedRange<Int> = 0...8192
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            // Bias toward boundary sizes strictly within the caller's requested sizeRange
            let candidates = [sizeRange.lowerBound, sizeRange.lowerBound + 1, 4095, 4096, 4097, sizeRange.upperBound]
                .filter { sizeRange.contains($0) }
            let len: Int
            if !candidates.isEmpty && Bool.random(using: &rng) {
                len = candidates.randomElement(using: &rng)!
            } else {
                len = Int.random(in: sizeRange, using: &rng)
            }
            var bytes = [UInt8]()
            bytes.reserveCapacity(len)
            for _ in 0..<len {
                bytes.append(UInt8.random(in: 0...255, using: &rng))
            }
            return bytes
        }
    }
}

extension Gen where Value == DescriptorOp {
    /// Generates a single operation for testing FileDescriptor state transitions.
    static func descriptorOp(
        maxPayloadSize: Int = 1024,
        maxSeekOffset: Int64 = 4096
    ) -> Generator<DescriptorOp, Shrink.None<DescriptorOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...5, using: &rng)
            switch kind {
            case 0:
                let len = Int.random(in: 0...maxPayloadSize, using: &rng)
                var bytes = [UInt8]()
                for _ in 0..<len {
                    bytes.append(UInt8.random(in: 0...255, using: &rng))
                }
                return .write(bytes)
            case 1:
                let count = Int.random(in: 0...maxPayloadSize, using: &rng)
                return .read(count: count)
            case 2:
                let offset = Int64.random(in: -maxSeekOffset...maxSeekOffset, using: &rng)
                let whenceKind = Int.random(in: 0...2, using: &rng)
                let whence: FS.SeekOrigin = whenceKind == 0 ? .start : (whenceKind == 1 ? .current : .end)
                return .seek(offset: offset, whence: whence)
            case 3:
                return .sync
            case 4:
                let len = Int64.random(in: 0...maxSeekOffset, using: &rng)
                return .truncate(len)
            default:
                let nonBlock = Bool.random(using: &rng)
                return .setNonBlocking(nonBlock)
            }
        }
    }
}

extension Gen where Value == [DescriptorOp] {
    /// Generates a sequence of descriptor operations for state-machine testing.
    static func descriptorOps(
        count: ClosedRange<Int> = 1...20,
        maxPayloadSize: Int = 512
    ) -> Generator<[DescriptorOp], Shrink.None<[DescriptorOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<DescriptorOp>.descriptorOp(maxPayloadSize: maxPayloadSize)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == FS.Options {
    /// Generates randomized FS.Options configurations for testing flag translation.
    static func openOptions() -> Generator<FS.Options, Shrink.None<FS.Options>> {
        Generator { rng in
            var opts = FS.Options()
            opts = opts.read(Bool.random(using: &rng))
            opts = opts.write(Bool.random(using: &rng))
            opts = opts.append(Bool.random(using: &rng))
            opts = opts.truncate(Bool.random(using: &rng))
            opts = opts.create(Bool.random(using: &rng))
            opts = opts.createNew(Bool.random(using: &rng))
            opts = opts.nonBlocking(Bool.random(using: &rng))
            opts = opts.closeOnExec(Bool.random(using: &rng))
            opts = opts.sync(Bool.random(using: &rng))
            return opts
        }
    }
}

// MARK: - Net Generative Models

enum NetSocketOp: Sendable, Equatable {
    case write(bytes: [UInt8])
    case read(count: Int)
    case setNonBlocking(Bool)
    case shutdown(Net.ShutdownMode)
}

extension Gen where Value == NetSocketOp {
    static func socketOp(maxPayloadSize: Int = 256) -> Generator<NetSocketOp, Shrink.None<NetSocketOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...3, using: &rng)
            switch kind {
            case 0:
                let count = Int.random(in: 1...maxPayloadSize, using: &rng)
                var bytes = [UInt8](repeating: 0, count: count)
                for i in 0..<count {
                    bytes[i] = UInt8.random(in: 0...255, using: &rng)
                }
                return .write(bytes: bytes)
            case 1:
                let count = Int.random(in: 1...maxPayloadSize, using: &rng)
                return .read(count: count)
            case 2:
                let nonBlock = Bool.random(using: &rng)
                return .setNonBlocking(nonBlock)
            default:
                let modeKind = Int.random(in: 0...2, using: &rng)
                let mode: Net.ShutdownMode = modeKind == 0 ? .read : (modeKind == 1 ? .write : .both)
                return .shutdown(mode)
            }
        }
    }
}

extension Gen where Value == [NetSocketOp] {
    static func socketOps(
        count: ClosedRange<Int> = 1...20,
        maxPayloadSize: Int = 256
    ) -> Generator<[NetSocketOp], Shrink.None<[NetSocketOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<NetSocketOp>.socketOp(maxPayloadSize: maxPayloadSize)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == Net.Address {
    static func address() -> Generator<Net.Address, Shrink.None<Net.Address>> {
        Generator { rng in
            let kind = Int.random(in: 0...2, using: &rng)
            switch kind {
            case 0:
                let o1 = UInt8.random(in: 0...255, using: &rng)
                let o2 = UInt8.random(in: 0...255, using: &rng)
                let o3 = UInt8.random(in: 0...255, using: &rng)
                let o4 = UInt8.random(in: 0...255, using: &rng)
                let port = UInt16.random(in: 0...65535, using: &rng)
                let addr32 = (UInt32(o1) << 24) | (UInt32(o2) << 16) | (UInt32(o3) << 8) | UInt32(o4)
                return .ipv4(address: addr32, port: port)
            case 1:
                var octets = InlineArray<16, UInt8>(repeating: 0)
                for i in 0..<16 {
                    octets[i] = UInt8.random(in: 0...255, using: &rng)
                }
                let port = UInt16.random(in: 0...65535, using: &rng)
                return .ipv6(octets: octets, port: port, flowInfo: 0, scopeId: 0)
            default:
                let len = Int.random(in: 1...20, using: &rng)
                let chars = "abcdefghijklmnopqrstuvwxyz0123456789_-"
                var path = "/tmp/"
                for _ in 0..<len {
                    let idx = chars.index(chars.startIndex, offsetBy: Int.random(in: 0..<chars.count, using: &rng))
                    path.append(chars[idx])
                }
                path.append(".sock")
                return Net.Address.unix(path)!
            }
        }
    }
}

struct URLTestData: Sendable, Equatable {
    let scheme: String
    let host: String
    let port: UInt16?
    let path: String
    let query: String?
    let fragment: String?
    let rendered: String
}

extension Gen where Value == URLTestData {
    static func urlData() -> Generator<URLTestData, Shrink.None<URLTestData>> {
        Generator { rng in
            let schemes = ["http", "https", "ws", "wss", "ftp"]
            let scheme = schemes[Int.random(in: 0..<schemes.count, using: &rng)]
            let hosts = ["localhost", "example.com", "api.github.com", "127.0.0.1"]
            let host = hosts[Int.random(in: 0..<hosts.count, using: &rng)]
            let hasPort = Bool.random(using: &rng)
            let port: UInt16? = hasPort ? UInt16.random(in: 1...65534, using: &rng) : nil
            let paths = ["/", "/index.html", "/v1/api/items", "/user/profile"]
            let path = paths[Int.random(in: 0..<paths.count, using: &rng)]
            let hasQuery = Bool.random(using: &rng)
            let queries = ["page=1", "query=swift&sort=desc", "filter=active"]
            let query: String? = hasQuery ? queries[Int.random(in: 0..<queries.count, using: &rng)] : nil
            let hasFrag = Bool.random(using: &rng)
            let fragments = ["top", "section-1", "heading"]
            let fragment: String? = hasFrag ? fragments[Int.random(in: 0..<fragments.count, using: &rng)] : nil

            var rendered = "\(scheme)://\(host)"
            if let port {
                rendered += ":\(port)"
            }
            if !path.isEmpty {
                if !path.hasPrefix("/") {
                    rendered += "/"
                }
                rendered += path
            }
            if let query {
                rendered += "?\(query)"
            }
            if let fragment {
                rendered += "#\(fragment)"
            }
            return URLTestData(
                scheme: scheme,
                host: host,
                port: port,
                path: path.isEmpty ? "" : (path.hasPrefix("/") ? path : "/" + path),
                query: query,
                fragment: fragment,
                rendered: rendered
            )
        }
    }
}

// MARK: - IPv6 Generative Models

struct IPv6EndpointData: Sendable, Equatable {
    let originalAddress: Net.Address
    let stringRepresentation: String
    let expectedPort: UInt16
}

extension Gen where Value == IPv6EndpointData {
    static func ipv6Endpoint() -> Generator<IPv6EndpointData, Shrink.None<IPv6EndpointData>> {
        Generator { rng in
            var groups = [UInt16](repeating: 0, count: 8)
            for i in 0..<8 {
                groups[i] = UInt16.random(in: 0...65535, using: &rng)
            }
            let hasPort = Bool.random(using: &rng)
            let port: UInt16 = hasPort ? UInt16.random(in: 1...65534, using: &rng) : 0

            let compStyle = Int.random(in: 0...3, using: &rng)
            var str = ""
            var octets = InlineArray<16, UInt8>(repeating: 0)

            switch compStyle {
            case 0:
                str = groups.map { String($0, radix: 16) }.joined(separator: ":")
                for i in 0..<8 {
                    octets[i * 2] = UInt8(groups[i] >> 8)
                    octets[i * 2 + 1] = UInt8(groups[i] & 0xFF)
                }
            case 1:
                let zeroStart = Int.random(in: 1...4, using: &rng)
                let zeroCount = Int.random(in: 2...3, using: &rng)
                for i in zeroStart..<(zeroStart + zeroCount) {
                    groups[i] = 0
                }
                for i in 0..<8 {
                    octets[i * 2] = UInt8(groups[i] >> 8)
                    octets[i * 2 + 1] = UInt8(groups[i] & 0xFF)
                }
                let prefix = groups[0..<zeroStart].map { String($0, radix: 16) }.joined(separator: ":")
                let suffix = groups[(zeroStart + zeroCount)...].map { String($0, radix: 16) }.joined(separator: ":")
                str = "\(prefix)::\(suffix)"
            case 2:
                for i in 0..<7 { groups[i] = 0 }
                for i in 0..<8 {
                    octets[i * 2] = UInt8(groups[i] >> 8)
                    octets[i * 2 + 1] = UInt8(groups[i] & 0xFF)
                }
                str = "::\(String(groups[7], radix: 16))"
            default:
                for i in 1..<8 { groups[i] = 0 }
                for i in 0..<8 {
                    octets[i * 2] = UInt8(groups[i] >> 8)
                    octets[i * 2 + 1] = UInt8(groups[i] & 0xFF)
                }
                str = "\(String(groups[0], radix: 16))::"
            }

            let rendered: String
            if hasPort {
                rendered = "[\(str)]:\(port)"
            } else if Bool.random(using: &rng) {
                rendered = "[\(str)]"
            } else {
                rendered = str
            }

            let expectedAddr = Net.Address.ipv6(octets: octets, port: port, flowInfo: 0, scopeId: 0)
            return IPv6EndpointData(originalAddress: expectedAddr, stringRepresentation: rendered, expectedPort: port)
        }
    }
}

// MARK: - Stream Halves Generative Models

enum SplitStreamOp: Sendable, Equatable {
    case write(bytes: [UInt8])
    case read(count: Int)
    case pollWrite(bytes: [UInt8])
    case pollRead(count: Int)
}

extension Gen where Value == SplitStreamOp {
    static func splitOp(maxPayloadSize: Int = 128) -> Generator<SplitStreamOp, Shrink.None<SplitStreamOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...3, using: &rng)
            let count = Int.random(in: 1...maxPayloadSize, using: &rng)
            var bytes = [UInt8](repeating: 0, count: count)
            for i in 0..<count {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
            switch kind {
            case 0: return .write(bytes: bytes)
            case 1: return .read(count: count)
            case 2: return .pollWrite(bytes: bytes)
            default: return .pollRead(count: count)
            }
        }
    }
}

extension Gen where Value == [SplitStreamOp] {
    static func splitOps(count: ClosedRange<Int> = 1...15, maxPayloadSize: Int = 128) -> Generator<
        [SplitStreamOp], Shrink.None<[SplitStreamOp]>
    > {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<SplitStreamOp>.splitOp(maxPayloadSize: maxPayloadSize)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

// MARK: - Subprocess Generative Models (VirtualIO-only)
//
// All values avoid NUL bytes (C argv/envp truncation boundary) and newlines
// (env builtin is line-delimited). Handlers echo back through pipes so
// properties assert exact roundtrips without launching host processes.

/// One generated argv + env case for subprocess roundtrip properties.
struct SubprocessArgEnvCase: Sendable, Equatable {
    /// Arguments excluding argv[0] (the resolved executable path).
    let args: [String]
    /// Pre-formed `KEY=VALUE` entries with unique keys.
    let envEntries: [String]
}

extension Gen where Value == String {
    /// Generates a single argv token: no spaces, NUL, newlines, or unit separators.
    static func argToken(
        length: ClosedRange<Int> = 0...32
    ) -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let n = Int.random(in: length, using: &rng)
            let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.=/+:@%")
            var result = ""
            result.reserveCapacity(n)
            for _ in 0..<n {
                result.append(alphabet[Int.random(in: 0..<alphabet.count, using: &rng)])
            }
            return result
        }
    }

    /// Generates an environment key: `[A-Z_][A-Z0-9_]*`.
    static func envKey(
        length: ClosedRange<Int> = 1...16
    ) -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let n = Int.random(in: length, using: &rng)
            let first = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ_")
            let rest = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
            var result = String(first[Int.random(in: 0..<first.count, using: &rng)])
            for _ in 1..<n {
                result.append(rest[Int.random(in: 0..<rest.count, using: &rng)])
            }
            return result
        }
    }

    /// Generates an environment value: visible ASCII plus spaces, no NUL/newline.
    static func envValue(
        length: ClosedRange<Int> = 0...64
    ) -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let n = Int.random(in: length, using: &rng)
            var result = ""
            result.reserveCapacity(n)
            for _ in 0..<n {
                let scalar = UnicodeScalar(Int.random(in: 32...126, using: &rng))!
                result.append(Character(scalar))
            }
            return result
        }
    }

    /// Generates a pre-formed `KEY=VALUE` environment entry.
    static func envEntry() -> Generator<String, Shrink.None<String>> {
        Generator { rng in
            let k = Gen<String>.envKey().run(using: &rng)
            let v = Gen<String>.envValue().run(using: &rng)
            return "\(k)=\(v)"
        }
    }
}

extension Gen where Value == [String] {
    /// Generates argv lists (excluding argv[0]).
    static func argList(
        count: ClosedRange<Int> = 0...8
    ) -> Generator<[String], Shrink.None<[String]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let tokenGen = Gen<String>.argToken()
            return (0..<n).map { _ in tokenGen.run(using: &rng) }
        }
    }

    /// Generates argv lists where each token carries one interior-or-leading NUL
    /// byte, exercising C-string truncation at the argv packing boundary.
    static func argListWithNUL(
        count: ClosedRange<Int> = 0...6
    ) -> Generator<[String], Shrink.None<[String]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let tokenGen = Gen<String>.argToken(length: 1...24)
            return (0..<n).map { _ in
                var token = tokenGen.run(using: &rng)
                let at = Int.random(in: 0...token.count, using: &rng)
                let idx = token.index(token.startIndex, offsetBy: at)
                token.insert("\0", at: idx)
                return token
            }
        }
    }

    /// Generates `KEY=VALUE` environment entries with unique keys.
    static func envEntries(
        count: ClosedRange<Int> = 0...8
    ) -> Generator<[String], Shrink.None<[String]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            var entries: [String] = []
            var seenKeys: Set<String> = []
            while entries.count < n {
                let k = Gen<String>.envKey().run(using: &rng)
                guard !seenKeys.contains(k) else { continue }
                seenKeys.insert(k)
                let v = Gen<String>.envValue().run(using: &rng)
                entries.append("\(k)=\(v)")
            }
            return entries
        }
    }
}

extension Gen where Value == Int {
    /// Generates process exit codes in the 8-bit wait-status range.
    static func exitCode() -> Generator<Int, Shrink.None<Int>> {
        Generator { rng in
            Int.random(in: 0...255, using: &rng)
        }
    }
}

extension Gen where Value == SubprocessArgEnvCase {
    /// Generates a combined argv + env workload case.
    static func argEnvCase(
        argCount: ClosedRange<Int> = 0...8,
        envCount: ClosedRange<Int> = 0...8
    ) -> Generator<SubprocessArgEnvCase, Shrink.None<SubprocessArgEnvCase>> {
        Generator { rng in
            let args = Gen<[String]>.argList(count: argCount).run(using: &rng)
            let envEntries = Gen<[String]>.envEntries(count: envCount).run(using: &rng)
            return SubprocessArgEnvCase(args: args, envEntries: envEntries)
        }
    }
}
