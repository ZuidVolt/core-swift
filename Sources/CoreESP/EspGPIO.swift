// Sources/CoreESP/EspGPIO.swift
//
// Zero-allocation GPIO abstraction over EspPlatform.Hooks.

import Core

public enum EspGPIO {
    public enum Direction: UInt8, Sendable, Equatable, BitwiseCopyable {
        case input = 0
        case output = 1
        case inputOutput = 2
    }

    public enum Pull: UInt8, Sendable, Equatable, BitwiseCopyable {
        case none = 0
        case up = 1
        case down = 2
    }

    public enum Level: UInt8, Sendable, Equatable, BitwiseCopyable {
        case low = 0
        case high = 1

        @inlinable
        public var inverted: Level {
            self == .low ? .high : .low
        }
    }

    public enum Error: Swift.Error, Sendable, Equatable {
        case invalidPin
        case platformFailure(Int32)
    }

    public struct Pin: Sendable, Equatable, BitwiseCopyable {
        public let number: UInt32

        @inlinable
        public init(_ number: UInt32) {
            self.number = number
        }

        @inlinable
        public func configure(direction: Direction, pull: Pull = .none) throws(Error) {
            let hooks = EspPlatform.current
            let rc = hooks.gpioConfig(hooks.context, number, direction.rawValue, pull.rawValue)
            if rc != 0 {
                throw .platformFailure(rc)
            }
        }

        @inlinable
        public func read() throws(Error) -> Level {
            let hooks = EspPlatform.current
            let rc = hooks.gpioRead(hooks.context, number)
            if rc < 0 {
                throw .platformFailure(rc)
            }
            return rc == 0 ? .low : .high
        }

        @inlinable
        public func write(_ level: Level) throws(Error) {
            let hooks = EspPlatform.current
            let rc = hooks.gpioWrite(hooks.context, number, level.rawValue)
            if rc != 0 {
                throw .platformFailure(rc)
            }
        }

        @inlinable
        public func setHigh() throws(Error) {
            try write(.high)
        }

        @inlinable
        public func setLow() throws(Error) {
            try write(.low)
        }

        @inlinable
        public func isHigh() throws(Error) -> Bool {
            try read() == .high
        }

        @inlinable
        public func toggle() throws(Error) {
            let current = try read()
            try write(current.inverted)
        }
    }
}
