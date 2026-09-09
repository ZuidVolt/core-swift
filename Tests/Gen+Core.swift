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
