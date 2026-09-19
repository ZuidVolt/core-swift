// Sources/Core/Platform/HAL.swift

/// Hardware Abstraction Layer (HAL) traits for embedded and freestanding systems.
///
/// Designed to model physical hardware interfaces with zero ARC, zero existential boxing,
/// and zero runtime overhead using Swift move-only (`~Copyable`) type semantics.

/// A hardware digital output pin or driver capable of driving high/low logic levels.
public protocol DigitalOutput: ~Copyable {
    /// Drives the output to physical high level (logic 1 / VDD).
    mutating func setHigh()

    /// Drives the output to physical low level (logic 0 / GND).
    mutating func setLow()

    /// Inverts the physical output logic level.
    mutating func toggle()

    /// Sets the output to high if `high` is true, or low if false.
    mutating func set(_ high: Bool)
}

extension DigitalOutput where Self: ~Copyable {
    /// Default implementation setting output based on boolean level.
    @inlinable
    public mutating func set(_ high: Bool) {
        if high {
            setHigh()
        } else {
            setLow()
        }
    }
}

/// A hardware digital input pin or sensor capable of reading high/low logic levels.
public protocol DigitalInput: ~Copyable {
    /// Whether the physical input level is currently high (logic 1 / VDD).
    var isHigh: Bool { get }

    /// Whether the physical input level is currently low (logic 0 / GND).
    var isLow: Bool { get }
}
