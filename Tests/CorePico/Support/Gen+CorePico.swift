// Tests/CorePico/Support/Gen+CorePico.swift

import Core
import CorePico
import PropertyBased

// MARK: - SIO FIFO Operations

/// State machine operation modeling RP2040 SIO FIFO push/pop interactions.
enum SIOOp: Sendable, Equatable {
    case push(UInt32)
    case pop
}

extension Gen where Value == SIOOp {
    /// Generates a single SIO FIFO operation.
    static func sioOp() -> Generator<SIOOp, Shrink.None<SIOOp>> {
        Generator { rng in
            let isPush = Bool.random(using: &rng)
            if isPush {
                return .push(UInt32.random(in: 0...UInt32.max, using: &rng))
            } else {
                return .pop
            }
        }
    }
}

extension Gen where Value == [SIOOp] {
    /// Generates a sequence of SIO FIFO operations.
    static func sioOps(
        count: ClosedRange<Int> = 1...50
    ) -> Generator<[SIOOp], Shrink.None<[SIOOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<SIOOp>.sioOp()
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

// MARK: - GPIO Operations

/// State machine operation modeling output pin mutations.
enum GPIOOp: Sendable, Equatable {
    case setHigh
    case setLow
    case toggle
}

extension Gen where Value == GPIOOp {
    /// Generates a single GPIO operation.
    static func gpioOp() -> Generator<GPIOOp, Shrink.None<GPIOOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...2, using: &rng)
            switch kind {
            case 0: return .setHigh
            case 1: return .setLow
            default: return .toggle
            }
        }
    }
}

extension Gen where Value == [GPIOOp] {
    /// Generates a sequence of GPIO operations.
    static func gpioOps(
        count: ClosedRange<Int> = 1...50
    ) -> Generator<[GPIOOp], Shrink.None<[GPIOOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<GPIOOp>.gpioOp()
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

// MARK: - SPSC Ring Buffer Operations

/// State machine operation modeling lock-free SPSC buffer interactions.
enum SPSCOp: Sendable, Equatable {
    case push(UInt8)
    case pop
    case peek
    case clear
}

extension Gen where Value == SPSCOp {
    /// Generates a single SPSC ring buffer operation.
    static func spscOp() -> Generator<SPSCOp, Shrink.None<SPSCOp>> {
        Generator { rng in
            let kind = Int.random(in: 0...9, using: &rng)
            switch kind {
            case 0...5: // Bias towards push
                return .push(UInt8.random(in: 0...255, using: &rng))
            case 6...8: // Followed by pop
                return .pop
            case 9:
                return .peek
            default:
                return .clear
            }
        }
    }
}

extension Gen where Value == [SPSCOp] {
    /// Generates a sequence of SPSC ring buffer operations.
    static func spscOps(
        count: ClosedRange<Int> = 1...100
    ) -> Generator<[SPSCOp], Shrink.None<[SPSCOp]>> {
        Generator { rng in
            let n = Int.random(in: count, using: &rng)
            let opGen = Gen<SPSCOp>.spscOp()
            return (0..<n).map { _ in opGen.run(using: &rng) }
        }
    }
}

// MARK: - Time & Duration Generators

extension Gen where Value == UInt32 {
    /// Generates random microsecond increments for simulated time progression.
    static func picoMicroseconds(
        range: ClosedRange<UInt32> = 0...100_000
    ) -> Generator<UInt32, Shrink.None<UInt32>> {
        Generator { rng in
            UInt32.random(in: range, using: &rng)
        }
    }
}

extension Gen where Value == Duration {
    /// Generates durations scaled to microsecond embedded scales.
    static func picoDuration(
        microsRange: ClosedRange<Int64> = 1...1_000_000
    ) -> Generator<Duration, Shrink.None<Duration>> {
        Generator { rng in
            .microseconds(Int64.random(in: microsRange, using: &rng))
        }
    }
}

// MARK: - UART Payload Generators

extension Gen where Value == [UInt8] {
    /// Generates arbitrary byte buffers representing UART serial communication chunks.
    static func uartPayload(
        range: ClosedRange<Int> = 0...256
    ) -> Generator<[UInt8], Shrink.None<[UInt8]>> {
        Generator { rng in
            let count = Int.random(in: range, using: &rng)
            var result = [UInt8]()
            result.reserveCapacity(count)
            for _ in 0..<count {
                result.append(UInt8.random(in: 0...255, using: &rng))
            }
            return result
        }
    }
}
