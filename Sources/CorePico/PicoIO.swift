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
}
