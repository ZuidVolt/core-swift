import PropertyBased

enum FixedArrayOp: Sendable, Equatable {
    case append(Int)
    case tryAppend(Int)
    case popLast
    case update(index: Int, value: Int)
    case removeAll
}

enum ArenaArrayOp: Sendable, Equatable {
    case append(Int)
    case popLast
    case update(index: Int, value: Int)
    case removeAll
}

struct AllocationRequest: Sendable, Equatable {
    let size: Int
    let alignment: Int

    init(size: Int, alignment: Int) {
        self.size = size
        self.alignment = alignment
    }
}

extension Gen where Value == FixedArrayOp {
    /// Produces a generator of single FixedArray operations with bounded indices and values.
    static func fixedArrayOp(
        maxIndex: Int = 16,
        valueRange: ClosedRange<Int> = -100...100
    ) -> Generator<FixedArrayOp, Shrink.None<FixedArrayOp>> {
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

extension Gen where Value == [FixedArrayOp] {
    /// Produces a generator of sequences of FixedArray operations.
    static func fixedArrayOps(
        count: ClosedRange<Int> = 1...50,
        maxIndex: Int = 16,
        valueRange: ClosedRange<Int> = -100...100
    ) -> Generator<[FixedArrayOp], Shrink.None<[FixedArrayOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<FixedArrayOp>.fixedArrayOp(maxIndex: maxIndex, valueRange: valueRange)
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

extension Gen where Value == ArenaArrayOp {
    /// Produces a generator of single ArenaArray operations.
    static func arenaArrayOp(
        maxIndex: Int = 64,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<ArenaArrayOp, Shrink.None<ArenaArrayOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...3, using: &rng)
            let val = Int.random(in: valueRange, using: &rng)
            switch kind {
            case 0:
                return .append(val)
            case 1:
                return .popLast
            case 2:
                let idx = maxIndex > 0 ? Int.random(in: 0..<maxIndex, using: &rng) : 0
                return .update(index: idx, value: val)
            default:
                return .removeAll
            }
        }
    }
}

extension Gen where Value == [ArenaArrayOp] {
    /// Produces a generator of sequences of ArenaArray operations.
    static func arenaArrayOps(
        count: ClosedRange<Int> = 1...50,
        maxIndex: Int = 64,
        valueRange: ClosedRange<Int> = -1000...1000
    ) -> Generator<[ArenaArrayOp], Shrink.None<[ArenaArrayOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<ArenaArrayOp>.arenaArrayOp(maxIndex: maxIndex, valueRange: valueRange)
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

