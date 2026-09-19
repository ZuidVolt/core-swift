import Core

// MARK: - Pin Identifiers

/// Marker protocol for compile-time pin identification.
public protocol PinID: Sendable {
    static var pinNumber: UInt32 { get }
}

public enum Pin0: PinID { public static let pinNumber: UInt32 = 0 }
public enum Pin1: PinID { public static let pinNumber: UInt32 = 1 }
public enum Pin2: PinID { public static let pinNumber: UInt32 = 2 }
public enum Pin3: PinID { public static let pinNumber: UInt32 = 3 }
public enum Pin4: PinID { public static let pinNumber: UInt32 = 4 }
public enum Pin5: PinID { public static let pinNumber: UInt32 = 5 }
public enum Pin6: PinID { public static let pinNumber: UInt32 = 6 }
public enum Pin7: PinID { public static let pinNumber: UInt32 = 7 }
public enum Pin8: PinID { public static let pinNumber: UInt32 = 8 }
public enum Pin9: PinID { public static let pinNumber: UInt32 = 9 }
public enum Pin10: PinID { public static let pinNumber: UInt32 = 10 }
public enum Pin11: PinID { public static let pinNumber: UInt32 = 11 }
public enum Pin12: PinID { public static let pinNumber: UInt32 = 12 }
public enum Pin13: PinID { public static let pinNumber: UInt32 = 13 }
public enum Pin14: PinID { public static let pinNumber: UInt32 = 14 }
public enum Pin15: PinID { public static let pinNumber: UInt32 = 15 }
public enum Pin16: PinID { public static let pinNumber: UInt32 = 16 }
public enum Pin17: PinID { public static let pinNumber: UInt32 = 17 }
public enum Pin18: PinID { public static let pinNumber: UInt32 = 18 }
public enum Pin19: PinID { public static let pinNumber: UInt32 = 19 }
public enum Pin20: PinID { public static let pinNumber: UInt32 = 20 }
public enum Pin21: PinID { public static let pinNumber: UInt32 = 21 }
public enum Pin22: PinID { public static let pinNumber: UInt32 = 22 }
public enum Pin23: PinID { public static let pinNumber: UInt32 = 23 }
public enum Pin24: PinID { public static let pinNumber: UInt32 = 24 }
public enum Pin25: PinID { public static let pinNumber: UInt32 = 25 }
public enum Pin26: PinID { public static let pinNumber: UInt32 = 26 }
public enum Pin27: PinID { public static let pinNumber: UInt32 = 27 }
public enum Pin28: PinID { public static let pinNumber: UInt32 = 28 }
public enum Pin29: PinID { public static let pinNumber: UInt32 = 29 }

// MARK: - Pin Pull & Mode Markers

public protocol PinPull: Sendable {}
public enum PullNone: PinPull {}
public enum PullUp: PinPull {}
public enum PullDown: PinPull {}

public protocol PinMode: Sendable {}
public enum Disabled: PinMode {}
public enum Output: PinMode {}
public struct Input<Pull: PinPull>: PinMode {}
public struct Function<F: Sendable>: PinMode {}

public enum UARTFunction: Sendable {}
public enum SPIFunction: Sendable {}
public enum I2CFunction: Sendable {}
public enum PWMFunction: Sendable {}

// MARK: - Typed Pin Handle

/// Hardware GPIO pin handle parameterized by compile-time pin identifier and mode.
///
/// Follows the compile-time type-state pattern: modes can only be transformed via
/// consuming transitions (`intoOutput()`, `intoInput()`), making invalid pin states
/// impossible to represent at compile time.
@frozen
public struct Pin<ID: PinID, Mode: PinMode>: ~Copyable {
    @inlinable
    public init() {}

    /// Bitmask for this pin.
    @inlinable
    public var mask: UInt32 {
        1 << ID.pinNumber
    }

    /// Transitions this pin into single-cycle SIO Output mode.
    @inlinable
    public consuming func intoOutput() -> Pin<ID, Output> {
        #if Embedded
            // Select SIO function (5) in IO_BANK0_GPIO_CTRL
            let ctrlAddr = PicoIO.ioBank0Base + UInt(ID.pinNumber * 8 + 4)
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: ctrlAddr) {
                ptr.pointee = 5
            }
            // Set output enable in SIO_GPIO_OE_SET
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x24) {
                ptr.pointee = mask
            }
        #else
            PicoVirtualPlatform.setPinDirection(ID.pinNumber, isOutput: true)
        #endif
        return Pin<ID, Output>()
    }

    /// Transitions this pin into single-cycle SIO Input mode with specified pull.
    @inlinable
    public consuming func intoInput<Pull: PinPull>(pull: Pull.Type = Pull.self) -> Pin<ID, Input<Pull>> {
        #if Embedded
            // Clear output enable in SIO_GPIO_OE_CLR
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x28) {
                ptr.pointee = mask
            }
        #else
            PicoVirtualPlatform.setPinDirection(ID.pinNumber, isOutput: false)
        #endif
        return Pin<ID, Input<Pull>>()
    }
}

// MARK: - Output Operations

extension Pin where Mode == Output {
    /// Drives the GPIO pin high (logic 1) in a single clock cycle.
    @inlinable
    public func setHigh() {
        #if Embedded
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x14) {
                ptr.pointee = mask
            }
        #else
            PicoVirtualPlatform.setPinLevel(ID.pinNumber, high: true)
        #endif
    }

    /// Drives the GPIO pin low (logic 0) in a single clock cycle.
    @inlinable
    public func setLow() {
        #if Embedded
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x18) {
                ptr.pointee = mask
            }
        #else
            PicoVirtualPlatform.setPinLevel(ID.pinNumber, high: false)
        #endif
    }

    /// Toggles the GPIO pin output state in a single clock cycle.
    @inlinable
    public func toggle() {
        #if Embedded
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x1C) {
                ptr.pointee = mask
            }
        #else
            PicoVirtualPlatform.togglePin(ID.pinNumber)
        #endif
    }

    /// Whether the output register for this pin is currently driven high.
    @inlinable
    public var isHigh: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x10) {
                return (ptr.pointee & mask) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.getPinLevel(ID.pinNumber)
        #endif
    }
}

// MARK: - Input Operations

extension Pin where Mode == Input<PullNone> {
    /// Whether the physical input pin level is currently high.
    @inlinable
    public var isHigh: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x04) {
                return (ptr.pointee & mask) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.getPinLevel(ID.pinNumber)
        #endif
    }

    /// Whether the physical input pin level is currently low.
    @inlinable
    public var isLow: Bool {
        !isHigh
    }
}

extension Pin where Mode == Input<PullUp> {
    @inlinable
    public var isHigh: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x04) {
                return (ptr.pointee & mask) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.getPinLevel(ID.pinNumber)
        #endif
    }

    @inlinable
    public var isLow: Bool {
        !isHigh
    }
}

extension Pin where Mode == Input<PullDown> {
    @inlinable
    public var isHigh: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x04) {
                return (ptr.pointee & mask) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.getPinLevel(ID.pinNumber)
        #endif
    }

    @inlinable
    public var isLow: Bool {
        !isHigh
    }
}

// MARK: - Pins Container

/// Hardware container for all 30 RP2040 user GPIO pins.
@frozen
public struct Pins: ~Copyable {
    public var gpio0 = Pin<Pin0, Disabled>()
    public var gpio1 = Pin<Pin1, Disabled>()
    public var gpio2 = Pin<Pin2, Disabled>()
    public var gpio3 = Pin<Pin3, Disabled>()
    public var gpio4 = Pin<Pin4, Disabled>()
    public var gpio5 = Pin<Pin5, Disabled>()
    public var gpio6 = Pin<Pin6, Disabled>()
    public var gpio7 = Pin<Pin7, Disabled>()
    public var gpio8 = Pin<Pin8, Disabled>()
    public var gpio9 = Pin<Pin9, Disabled>()
    public var gpio10 = Pin<Pin10, Disabled>()
    public var gpio11 = Pin<Pin11, Disabled>()
    public var gpio12 = Pin<Pin12, Disabled>()
    public var gpio13 = Pin<Pin13, Disabled>()
    public var gpio14 = Pin<Pin14, Disabled>()
    public var gpio15 = Pin<Pin15, Disabled>()
    public var gpio16 = Pin<Pin16, Disabled>()
    public var gpio17 = Pin<Pin17, Disabled>()
    public var gpio18 = Pin<Pin18, Disabled>()
    public var gpio19 = Pin<Pin19, Disabled>()
    public var gpio20 = Pin<Pin20, Disabled>()
    public var gpio21 = Pin<Pin21, Disabled>()
    public var gpio22 = Pin<Pin22, Disabled>()
    public var gpio23 = Pin<Pin23, Disabled>()
    public var gpio24 = Pin<Pin24, Disabled>()
    public var gpio25 = Pin<Pin25, Disabled>()
    public var gpio26 = Pin<Pin26, Disabled>()
    public var gpio27 = Pin<Pin27, Disabled>()
    public var gpio28 = Pin<Pin28, Disabled>()
    public var gpio29 = Pin<Pin29, Disabled>()

    @inlinable
    public init() {}
}
