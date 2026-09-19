import Core

/// A single hardware Pulse Width Modulation (PWM) slice on the RP2040 microcontroller.
///
/// The RP2040 PWM peripheral consists of 8 identical slices (0..7), each driving two
/// PWM output channels: Channel A (even GPIO) and Channel B (odd GPIO).
///
/// Models move-only (`~Copyable`) PAC peripheral semantics with zero-branch MMIO.
@frozen
public struct PWMSlice: ~Copyable {
    public let sliceNumber: UInt32
    public let baseAddress: UInt

    @inlinable
    public init(sliceNumber: UInt32) {
        self.sliceNumber = sliceNumber
        self.baseAddress = PicoIO.pwmSliceBase(slice: sliceNumber)
    }

    /// Sets the counter wrap value (TOP register).
    ///
    /// The counter counts from 0 up to `top` before wrapping back to 0.
    /// Frequency = (SysClock / (div_int + div_frac/16)) / (top + 1).
    @inlinable
    public func setWrap(_ top: UInt16) {
        #if Embedded
            PicoIO.write(baseAddress + PicoIO.pwmTopOffset, UInt32(top))
        #else
            PicoVirtualPlatform.setPWMWrap(slice: sliceNumber, top: top)
        #endif
    }

    /// Reads the current wrap value (TOP register).
    @inlinable
    public var wrap: UInt16 {
        #if Embedded
            UInt16(truncatingIfNeeded: PicoIO.read(baseAddress + PicoIO.pwmTopOffset))
        #else
            PicoVirtualPlatform.getPWMSlice(sliceNumber).top
        #endif
    }

    /// Sets the compare value for Channel A (0..TOP).
    ///
    /// The channel output is high when `counter < compare` (in standard free-running mode).
    @inlinable
    public func setChannelA(_ compare: UInt16) {
        #if Embedded
            let current = PicoIO.read(baseAddress + PicoIO.pwmCcOffset)
            let updated = (current & 0xFFFF_0000) | UInt32(compare)
            PicoIO.write(baseAddress + PicoIO.pwmCcOffset, updated)
        #else
            PicoVirtualPlatform.setPWMCompare(slice: sliceNumber, channelA: compare, channelB: nil)
        #endif
    }

    /// Sets the compare value for Channel B (0..TOP).
    ///
    /// The channel output is high when `counter < compare` (in standard free-running mode).
    @inlinable
    public func setChannelB(_ compare: UInt16) {
        #if Embedded
            let current = PicoIO.read(baseAddress + PicoIO.pwmCcOffset)
            let updated = (current & 0x0000_FFFF) | (UInt32(compare) << 16)
            PicoIO.write(baseAddress + PicoIO.pwmCcOffset, updated)
        #else
            PicoVirtualPlatform.setPWMCompare(slice: sliceNumber, channelA: nil, channelB: compare)
        #endif
    }

    /// Sets both Channel A and Channel B compare values atomically.
    @inlinable
    public func setChannels(a: UInt16, b: UInt16) {
        #if Embedded
            let value = UInt32(a) | (UInt32(b) << 16)
            PicoIO.write(baseAddress + PicoIO.pwmCcOffset, value)
        #else
            PicoVirtualPlatform.setPWMCompare(slice: sliceNumber, channelA: a, channelB: b)
        #endif
    }

    /// Sets the duty cycle for Channel A using an integer permille value (`0..1000`).
    ///
    /// Pure integer arithmetic avoids software floating-point emulation on Cortex-M0+.
    /// A value of 0 is fully off (0%), 500 is 50%, and 1000 is fully on (100%).
    @inlinable
    public func setDutyCycleA(permille: UInt16) {
        let clamped = min(permille, 1_000)
        let topVal = UInt32(wrap)
        let compare = UInt16((topVal * UInt32(clamped) + 500) / 1_000)
        setChannelA(compare)
    }

    /// Sets the duty cycle for Channel B using an integer permille value (`0..1000`).
    @inlinable
    public func setDutyCycleB(permille: UInt16) {
        let clamped = min(permille, 1_000)
        let topVal = UInt32(wrap)
        let compare = UInt16((topVal * UInt32(clamped) + 500) / 1_000)
        setChannelB(compare)
    }

    /// Sets the duty cycle for Channel A using a floating-point percentage (`0.0..1.0`).
    @inlinable
    public func setDutyCycleA(percent: Float) {
        let clamped = max(0.0, min(1.0, percent))
        let compare = UInt16(Float(wrap) * clamped)
        setChannelA(compare)
    }

    /// Sets the duty cycle for Channel B using a floating-point percentage (`0.0..1.0`).
    @inlinable
    public func setDutyCycleB(percent: Float) {
        let clamped = max(0.0, min(1.0, percent))
        let compare = UInt16(Float(wrap) * clamped)
        setChannelB(compare)
    }

    /// Configures the clock divider for this PWM slice.
    ///
    /// - Parameters:
    ///   - integer: 8-bit integer divider (1..255; 0 acts as 256).
    ///   - fraction: 4-bit fractional divider (0..15, representing n/16).
    @inlinable
    public func setClockDivider(integer: UInt8, fraction: UInt8 = 0) {
        #if Embedded
            let val = (UInt32(integer) << 4) | UInt32(fraction & 0x0F)
            PicoIO.write(baseAddress + PicoIO.pwmDivOffset, val)
        #else
            PicoVirtualPlatform.setPWMDivider(slice: sliceNumber, int: integer, frac: fraction)
        #endif
    }

    /// Enables this PWM slice counter.
    @inlinable
    public func enable() {
        #if Embedded
            let current = PicoIO.read(baseAddress + PicoIO.pwmCsrOffset)
            PicoIO.write(baseAddress + PicoIO.pwmCsrOffset, current | 1)
        #else
            PicoVirtualPlatform.setPWMEnabled(slice: sliceNumber, enabled: true)
        #endif
    }

    /// Disables this PWM slice counter.
    @inlinable
    public func disable() {
        #if Embedded
            let current = PicoIO.read(baseAddress + PicoIO.pwmCsrOffset)
            PicoIO.write(baseAddress + PicoIO.pwmCsrOffset, current & ~1)
        #else
            PicoVirtualPlatform.setPWMEnabled(slice: sliceNumber, enabled: false)
        #endif
    }

    /// Whether this PWM slice is currently enabled.
    @inlinable
    public var isEnabled: Bool {
        #if Embedded
            (PicoIO.read(baseAddress + PicoIO.pwmCsrOffset) & 1) != 0
        #else
            PicoVirtualPlatform.getPWMSlice(sliceNumber).enabled
        #endif
    }

    /// Reads the current 16-bit counter value.
    @inlinable
    public var counter: UInt16 {
        #if Embedded
            UInt16(truncatingIfNeeded: PicoIO.read(baseAddress + PicoIO.pwmCtrOffset))
        #else
            PicoVirtualPlatform.getPWMSlice(sliceNumber).counter
        #endif
    }
}

/// Hardware container for all 8 RP2040 PWM slices (0..7).
@frozen
public struct PWM: ~Copyable {
    public var slice0: PWMSlice
    public var slice1: PWMSlice
    public var slice2: PWMSlice
    public var slice3: PWMSlice
    public var slice4: PWMSlice
    public var slice5: PWMSlice
    public var slice6: PWMSlice
    public var slice7: PWMSlice

    @inlinable
    public init() {
        self.slice0 = PWMSlice(sliceNumber: 0)
        self.slice1 = PWMSlice(sliceNumber: 1)
        self.slice2 = PWMSlice(sliceNumber: 2)
        self.slice3 = PWMSlice(sliceNumber: 3)
        self.slice4 = PWMSlice(sliceNumber: 4)
        self.slice5 = PWMSlice(sliceNumber: 5)
        self.slice6 = PWMSlice(sliceNumber: 6)
        self.slice7 = PWMSlice(sliceNumber: 7)
    }
}
