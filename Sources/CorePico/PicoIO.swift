import Core

public enum PicoIO {
    /// RP2040 UART0 peripheral base address.
    public static let uart0Base: UInt = 0x4003_4000

    /// RP2040 UART1 peripheral base address.
    public static let uart1Base: UInt = 0x4003_8000

    /// RP2040 SIO (Single-cycle I/O) base address.
    public static let sioBase: UInt = 0xD000_0000

    /// RP2040 hardware timer base address.
    public static let timerBase: UInt = 0x4005_4000

    /// RP2040 Hardware Watchdog base address.
    public static let watchdogBase: UInt = 0x4005_8000

    /// RP2040 Hardware PWM base address.
    public static let pwmBase: UInt = 0x4005_0000

    /// RP2040 PWM slice stride (20 bytes per slice).
    public static let pwmSliceStride: UInt = 0x14

    /// RP2040 IO Bank 0 base address (GPIO control).
    public static let ioBank0Base: UInt = 0x4001_4000

    /// RP2040 Pads Bank 0 base address (GPIO pad control: pull-up/down, drive strength).
    public static let padsBank0Base: UInt = 0x4001_C000

    /// RP2040 SIO FIFO Status register address.
    public static let sioFifoStatus: UInt = 0xD000_0050

    /// RP2040 SIO FIFO Write register address.
    public static let sioFifoWrite: UInt = 0xD000_0054

    /// RP2040 SIO FIFO Read register address.
    public static let sioFifoRead: UInt = 0xD000_0058

    /// RP2040 Watchdog scratch register 4 address (persists reboot telemetry).
    public static let watchdogScratch4: UInt = 0x4005_801C

    /// PL011 hardware FIFO depth (32 bytes).
    public static let fifoDepth: Int = 32

    /// Default UART baud rate.
    public static let defaultBaudRate: UInt32 = 115_200

    // MARK: - PL011 UART Register Offsets & Bitmasks

    /// PL011 Data Register offset.
    public static let uartDrOffset: UInt = 0x00

    /// PL011 Flag Register offset.
    public static let uartFrOffset: UInt = 0x18

    /// PL011 UARTFR TXFF (Transmit FIFO full) flag (bit 5).
    public static let uartFrTxFull: UInt32 = 1 << 5

    /// PL011 UARTFR RXFE (Receive FIFO empty) flag (bit 4).
    public static let uartFrRxEmpty: UInt32 = 1 << 4

    /// PL011 UARTFR BUSY (UART transmitting data) flag (bit 3).
    public static let uartFrBusy: UInt32 = 1 << 3

    // MARK: - SIO Register Offsets

    /// SIO GPIO input register (raw pin level).
    public static let sioGpioInOffset: UInt = 0x04

    /// SIO GPIO output value register.
    public static let sioGpioOutOffset: UInt = 0x10

    /// SIO GPIO output set atomic register.
    public static let sioGpioOutSetOffset: UInt = 0x14

    /// SIO GPIO output clear atomic register.
    public static let sioGpioOutClrOffset: UInt = 0x18

    /// SIO GPIO output toggle (XOR) atomic register.
    public static let sioGpioOutXorOffset: UInt = 0x1C

    /// SIO GPIO output enable set atomic register.
    public static let sioGpioOeSetOffset: UInt = 0x24

    /// SIO GPIO output enable clear atomic register.
    public static let sioGpioOeClrOffset: UInt = 0x28

    // MARK: - Hardware Timer Register Offsets

    /// Hardware Timer TIMEHR offset (upper 32-bits).
    public static let timerTimeHrOffset: UInt = 0x08

    /// Hardware Timer TIMELR offset (lower 32-bits, latches TIMEHR).
    public static let timerTimeLrOffset: UInt = 0x0C

    // MARK: - IO Bank 0 Function Selectors

    /// Selects UART function on GPIO pad (function 2).
    public static let gpioFuncUart: UInt32 = 2

    /// Selects PWM function on GPIO pad (function 4).
    public static let gpioFuncPwm: UInt32 = 4

    /// Selects SIO function on GPIO pad (function 5).
    public static let gpioFuncSio: UInt32 = 5

    // MARK: - PWM Register Offsets (relative to slice base)

    /// PWM Slice Control and Status register offset.
    public static let pwmCsrOffset: UInt = 0x00

    /// PWM Slice Clock Divider register offset.
    public static let pwmDivOffset: UInt = 0x04

    /// PWM Slice Counter register offset.
    public static let pwmCtrOffset: UInt = 0x08

    /// PWM Slice Counter Compare register offset.
    public static let pwmCcOffset: UInt = 0x0C

    /// PWM Slice Counter Wrap (TOP) register offset.
    public static let pwmTopOffset: UInt = 0x10

    // MARK: - Register Address Helpers

    /// Calculates the address of the IO_BANK0 GPIO control register for a given pin.
    @inlinable
    public static func ioBank0GpioCtrl(pin: UInt32) -> UInt {
        ioBank0Base + UInt(pin * 8 + 4)
    }

    /// Calculates the address of the PADS_BANK0 pad configuration register for a given pin.
    @inlinable
    public static func padsBank0Gpio(pin: UInt32) -> UInt {
        padsBank0Base + UInt(0x04 + pin * 4)
    }

    /// Calculates the base address of a PWM slice (0..7).
    @inlinable
    public static func pwmSliceBase(slice: UInt32) -> UInt {
        pwmBase + UInt(slice) * pwmSliceStride
    }

    // MARK: - Zero-Branch MMIO Register Accessors

    /// Returns a typed pointer to the hardware register at `address` without optional branching.
    @inlinable
    @inline(__always)
    public static func reg(_ address: UInt) -> UnsafeMutablePointer<UInt32> {
        UnsafeMutablePointer(bitPattern: address)!
    }

    /// Reads a 32-bit register value directly from hardware address without branching.
    @inlinable
    @inline(__always)
    public static func read(_ address: UInt) -> UInt32 {
        reg(address).pointee
    }

    /// Writes a 32-bit register value directly to hardware address without branching.
    @inlinable
    @inline(__always)
    public static func write(_ address: UInt, _ value: UInt32) {
        reg(address).pointee = value
    }
}
