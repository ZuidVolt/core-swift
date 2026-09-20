// Sources/CorePico/PicoPeripherals.swift

public import Core
import Synchronization

/// Peripheral handle for Raspberry Pi Pico UART0.
@frozen
public struct UART0: ~Copyable {
    public let baseAddress: UInt = PicoIO.uart0Base

    @inlinable
    public init() {}

    /// Transmits bytes from `bytes` over UART0, blocking until all bytes are sent.
    @inlinable
    public func write(_ bytes: ByteSpan) {
        #if Embedded
            bytes.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                picoUartWriteBlocking(baseAddress, base, ptr.count)
            }
        #else
            if let platform = PicoVirtualPlatform.activePlatform {
                bytes.withUnsafeBufferPointer { ptr in
                    guard let base = ptr.baseAddress else { return }
                    _ = platform.uart0.write(from: base, count: ptr.count)
                }
            }
        #endif
    }

    /// Writes a static string directly over UART0 (zero dynamic allocation).
    @inlinable
    public func write(_ string: StaticString) {
        string.withUTF8Buffer { buf in
            guard let base = buf.baseAddress else { return }
            write(ByteSpan(Span(_unsafeStart: base, count: buf.count)))
        }
    }

    /// Writes a zero-copy StringSpan directly over UART0.
    @inlinable
    public func write(_ span: StringSpan) {
        write(ByteSpan(span.asSpan()))
    }

    /// Writes a String directly over UART0.
    @inlinable
    public func write(_ string: String) {
        var str = string
        str.withUTF8 { utf8 in
            guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
            write(ByteSpan(Span(_unsafeStart: base, count: utf8.count)))
        }
    }

    /// Writes a string followed by a newline directly over UART0.
    @inlinable
    public func printLine(_ string: String = "") {
        write(string)
        write("\n")
    }

    /// Writes a static string followed by a newline directly over UART0.
    @inlinable
    public func printLine(_ string: StaticString) {
        write(string)
        write("\n")
    }

    /// Writes a string span followed by a newline directly over UART0.
    @inlinable
    public func printLine(_ span: StringSpan) {
        write(span)
        write("\n")
    }

    /// Returns a `TextOutputStream` adapter for UART0.
    @inlinable
    public var stream: UARTStream {
        UARTStream(baseAddress: baseAddress)
    }

    /// Reads incoming bytes from UART0 into `buffer`, blocking until data arrives.
    @inlinable
    public func read(into buffer: inout MutableByteSpan) -> Int {
        #if Embedded
            var count = 0
            buffer.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                picoUartReadBlocking(baseAddress, base, ptr.count)
                count = ptr.count
            }
            return count
        #else
            if let platform = PicoVirtualPlatform.activePlatform {
                return buffer.withUnsafeMutableBufferPointer { ptr in
                    guard let base = ptr.baseAddress else { return 0 }
                    let res = platform.uart0.read(into: base, count: ptr.count)
                    return max(0, res)
                }
            }
            return 0
        #endif
    }

    /// Whether UART0 has at least one character available in its receive FIFO.
    @inlinable
    public var isReadable: Bool {
        #if Embedded
            picoUartIsReadable(baseAddress)
        #else
            (PicoVirtualPlatform.activePlatform?.uart0.availableRxBytes ?? 0) > 0
        #endif
    }

    /// Whether UART0 has space available in its transmit FIFO.
    @inlinable
    public var isWritable: Bool {
        #if Embedded
            picoUartIsWritable(baseAddress)
        #else
            (PicoVirtualPlatform.activePlatform?.uart0.availableTxBytes ?? 0) < PicoIO.fifoDepth
        #endif
    }
}

/// Peripheral handle for Raspberry Pi Pico UART1.
@frozen
public struct UART1: ~Copyable {
    public let baseAddress: UInt = PicoIO.uart1Base

    @inlinable
    public init() {}

    /// Transmits bytes from `bytes` over UART1, blocking until all bytes are sent.
    @inlinable
    public func write(_ bytes: ByteSpan) {
        #if Embedded
            bytes.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                picoUartWriteBlocking(baseAddress, base, ptr.count)
            }
        #else
            if let platform = PicoVirtualPlatform.activePlatform {
                bytes.withUnsafeBufferPointer { ptr in
                    guard let base = ptr.baseAddress else { return }
                    _ = platform.uart1.write(from: base, count: ptr.count)
                }
            }
        #endif
    }

    /// Writes a static string directly over UART1 (zero dynamic allocation).
    @inlinable
    public func write(_ string: StaticString) {
        string.withUTF8Buffer { buf in
            guard let base = buf.baseAddress else { return }
            write(ByteSpan(Span(_unsafeStart: base, count: buf.count)))
        }
    }

    /// Writes a zero-copy StringSpan directly over UART1.
    @inlinable
    public func write(_ span: StringSpan) {
        write(ByteSpan(span.asSpan()))
    }

    /// Writes a String directly over UART1.
    @inlinable
    public func write(_ string: String) {
        var str = string
        str.withUTF8 { utf8 in
            guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
            write(ByteSpan(Span(_unsafeStart: base, count: utf8.count)))
        }
    }

    /// Writes a string followed by a newline directly over UART1.
    @inlinable
    public func printLine(_ string: String = "") {
        write(string)
        write("\n")
    }

    /// Writes a static string followed by a newline directly over UART1.
    @inlinable
    public func printLine(_ string: StaticString) {
        write(string)
        write("\n")
    }

    /// Writes a string span followed by a newline directly over UART1.
    @inlinable
    public func printLine(_ span: StringSpan) {
        write(span)
        write("\n")
    }

    /// Returns a `TextOutputStream` adapter for UART1.
    @inlinable
    public var stream: UARTStream {
        UARTStream(baseAddress: baseAddress)
    }

    /// Reads incoming bytes from UART1 into `buffer`, blocking until data arrives.
    @inlinable
    public func read(into buffer: inout MutableByteSpan) -> Int {
        #if Embedded
            var count = 0
            buffer.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                picoUartReadBlocking(baseAddress, base, ptr.count)
                count = ptr.count
            }
            return count
        #else
            if let platform = PicoVirtualPlatform.activePlatform {
                return buffer.withUnsafeMutableBufferPointer { ptr in
                    guard let base = ptr.baseAddress else { return 0 }
                    let res = platform.uart1.read(into: base, count: ptr.count)
                    return max(0, res)
                }
            }
            return 0
        #endif
    }

    /// Whether UART1 has at least one character available in its receive FIFO.
    @inlinable
    public var isReadable: Bool {
        #if Embedded
            picoUartIsReadable(baseAddress)
        #else
            (PicoVirtualPlatform.activePlatform?.uart1.availableRxBytes ?? 0) > 0
        #endif
    }

    /// Whether UART1 has space available in its transmit FIFO.
    @inlinable
    public var isWritable: Bool {
        #if Embedded
            picoUartIsWritable(baseAddress)
        #else
            (PicoVirtualPlatform.activePlatform?.uart1.availableTxBytes ?? 0) < PicoIO.fifoDepth
        #endif
    }
}

/// A lightweight `TextOutputStream` handle over an RP2040 UART peripheral.
@frozen
public struct UARTStream: TextOutputStream, Sendable {
    public let baseAddress: UInt

    @inlinable
    public init(baseAddress: UInt) {
        self.baseAddress = baseAddress
    }

    @inlinable
    public mutating func write(_ string: String) {
        guard !string.isEmpty else { return }
        var str = string
        str.withUTF8 { utf8 in
            guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
            #if Embedded
                picoUartWriteBlocking(baseAddress, base, utf8.count)
            #else
                if let platform = PicoVirtualPlatform.activePlatform {
                    if baseAddress == PicoIO.uart0Base {
                        _ = platform.uart0.write(from: base, count: utf8.count)
                    } else if baseAddress == PicoIO.uart1Base {
                        _ = platform.uart1.write(from: base, count: utf8.count)
                    }
                }
            #endif
        }
    }
}

/// Hardware Peripheral Access Controller (PAC) for Raspberry Pi Pico microcontrollers.
///
/// Follows the single-ownership singleton pattern: peripherals can only be taken once
/// via `PicoPeripherals.take()`. Taking peripherals automatically initializes the RP2040
/// 64-bit hardware timer and installs it into `Core.Clock.backend`.
@frozen
public struct PicoPeripherals: ~Copyable {
    private static let _taken = Atomic<Bool>(false)

    public var uart0: UART0
    public var uart1: UART1
    public var pins: Pins
    public var sio: SIOFifo
    public var watchdog: Watchdog
    public var pwm: PWM

    private init() {
        self.uart0 = UART0()
        self.uart1 = UART1()
        self.pins = Pins()
        self.sio = SIOFifo()
        self.watchdog = Watchdog()
        self.pwm = PWM()
    }

    /// Acquires exclusive ownership of the hardware peripherals.
    ///
    /// Returns `nil` if the peripherals have already been claimed elsewhere in the firmware.
    /// Automatically installs the hardware timer into `Core.Clock.backend`.
    public static func take() -> Self? {
        let (exchanged, _) = _taken.compareExchange(
            expected: false,
            desired: true,
            ordering: .acquiringAndReleasing
        )
        guard exchanged else { return nil }
        CorePico.installClock()
        return Self()
    }

    #if !Embedded
        /// Resets peripheral singleton ownership. Used exclusively in unit tests.
        public static func resetForTesting() {
            _taken.store(false, ordering: .releasing)
        }
    #endif

    /// Explicitly binds standard I/O (fd 0 for stdin, fd 1, 2 for stdout/stderr)
    /// to RP2040 UART0.
    public mutating func bindStandardIO() {
        CorePico.installStandardIO()
    }

    /// Explicitly binds `uart0` to standard input (fd 0) and standard output/error (fd 1, 2)
    /// in `Core.FS.File`.
    ///
    /// Consumes `uart0` to guarantee at compile-time that it cannot be accessed directly
    /// elsewhere in firmware once bound to standard I/O.
    public func bindStandardIO(uart0: consuming UART0) {
        CorePico.installStandardIO()
        _ = uart0
    }
}
