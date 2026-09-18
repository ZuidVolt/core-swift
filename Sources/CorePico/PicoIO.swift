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

    /// PL011 hardware FIFO depth (32 bytes).
    public static let fifoDepth: Int = 32

    /// Default UART baud rate.
    public static let defaultBaudRate: UInt32 = 115_200
}
