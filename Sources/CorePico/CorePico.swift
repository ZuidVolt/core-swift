public import Core

#if Embedded
    @usableFromInline
    @_silgen_name("sleep_us")
    func sleepUs(_ us: UInt64)

    /// Direct register reading of RP2040 64-bit microsecond hardware timer.
    /// Reading TIMELR latches TIMEHR automatically in RP2040 silicon.
    @usableFromInline
    @inline(__always)
    func rp2040TimeUs64() -> UInt64 {
        let low = UInt64(PicoIO.read(PicoIO.timerBase + PicoIO.timerTimeLrOffset))
        let high = UInt64(PicoIO.read(PicoIO.timerBase + PicoIO.timerTimeHrOffset))
        return (high << 32) | low
    }

    /// Pure Swift PL011 blocking transmission.
    @usableFromInline
    func picoUartWriteBlocking(_ base: UInt, _ src: UnsafePointer<UInt8>, _ len: Int) {
        let frAddr = base + PicoIO.uartFrOffset
        let drAddr = base + PicoIO.uartDrOffset
        for i in 0..<len {
            while (PicoIO.read(frAddr) & PicoIO.uartFrTxFull) != 0 {}
            PicoIO.write(drAddr, UInt32(src[i]))
        }
    }

    /// Pure Swift PL011 blocking reception.
    @usableFromInline
    func picoUartReadBlocking(_ base: UInt, _ dst: UnsafeMutablePointer<UInt8>, _ len: Int) {
        let frAddr = base + PicoIO.uartFrOffset
        let drAddr = base + PicoIO.uartDrOffset
        for i in 0..<len {
            while (PicoIO.read(frAddr) & PicoIO.uartFrRxEmpty) != 0 {}
            dst[i] = UInt8(truncatingIfNeeded: PicoIO.read(drAddr))
        }
    }

    /// Whether UART receive FIFO has at least one character available.
    @usableFromInline
    @inline(__always)
    func picoUartIsReadable(_ base: UInt) -> Bool {
        (PicoIO.read(base + PicoIO.uartFrOffset) & PicoIO.uartFrRxEmpty) == 0
    }

    /// Whether UART transmit FIFO has space available.
    @usableFromInline
    @inline(__always)
    func picoUartIsWritable(_ base: UInt) -> Bool {
        (PicoIO.read(base + PicoIO.uartFrOffset) & PicoIO.uartFrTxFull) == 0
    }

    private func picoWallTicks() -> Int64 {
        Int64(bitPattern: rp2040TimeUs64())
    }

    private func picoWriteHook(
        _ ctx: UnsafeMutableRawPointer?,
        _ fd: Int32,
        _ buf: UnsafeRawPointer?,
        _ count: Int
    ) -> Int {
        guard let buf, count > 0 else { return 0 }
        guard fd == 1 || fd == 2 else { return -1 }
        let ptr = buf.assumingMemoryBound(to: UInt8.self)
        picoUartWriteBlocking(PicoIO.uart0Base, ptr, count)
        return count
    }

    private func picoReadHook(
        _ ctx: UnsafeMutableRawPointer?,
        _ fd: Int32,
        _ buf: UnsafeMutableRawPointer?,
        _ count: Int
    ) -> Int {
        guard let buf, count > 0 else { return 0 }
        guard fd == 0 else { return -1 }
        let ptr = buf.assumingMemoryBound(to: UInt8.self)
        picoUartReadBlocking(PicoIO.uart0Base, ptr, count)
        return count
    }
#endif

/// Main entry point for initializing Core primitives on Raspberry Pi Pico.
public enum CorePico {
    /// Configures `Core.Clock.backend` with the RP2040 64-bit hardware timer (`time_us_64`).
    public static func installClock() {
        #if Embedded
            Clock.backend = ClockBackend.microseconds(
                nowTicks: rp2040TimeUs64,
                sleepTicks: sleepUs,
                wallTicks: picoWallTicks,
                minimumResolution: PicoClock.minimumResolution
            )
        #endif
    }

    /// Configures `Core.FS.File.defaultBackend` to route `standardOutput` and `standardInput`
    /// through RP2040 UART0, ensuring GPIO 0 (TX) and GPIO 1 (RX) are multiplexed to UART mode.
    public static func installStandardIO() {
        #if Embedded
            // Configure GPIO 0 (TX) and GPIO 1 (RX) to UART function (2)
            PicoIO.write(PicoIO.ioBank0GpioCtrl(pin: 0), PicoIO.gpioFuncUart)
            PicoIO.write(PicoIO.ioBank0GpioCtrl(pin: 1), PicoIO.gpioFuncUart)
            IO.Backend.defaultBackend = IO.Backend.defaultBackend.with {
                $0.readHook = picoReadHook
                $0.writeHook = picoWriteHook
            }
        #endif
    }

    /// Configures `Core.IO.Backend.defaultBackend` to route stdio through custom
    /// `@convention(c)` read/write hooks (e.g., `PicoUSB.CDCDevice` instead of UART0).
    public static func installStandardIO(
        read: ReadHook,
        write: WriteHook
    ) {
        IO.Backend.defaultBackend = IO.Backend.defaultBackend.with {
            $0.readHook = read
            $0.writeHook = write
        }
    }

    /// Configures `Core.Panic.handler` to report crash diagnostics over raw UART0 and pulse GPIO 25.
    public static func installPanicHandler() {
        PicoPanic.install()
    }

    /// Opt-in: initializes `Core.Allocator.default` using the platform heap (`malloc`/`free`).
    ///
    /// By default, `CorePico.install()` leaves `Allocator.default` zero-heap. Call this method
    /// during boot if dynamic heap allocation is desired and `pico_malloc` is linked.
    public static func installHeap() {
        Allocator.default = .system
    }

    /// Opt-in: initializes `Core.Allocator.default` using a custom procedural allocator (e.g. `BufferArena`).
    public static func installAllocator(_ allocator: Allocator) {
        Allocator.default = allocator
    }

    /// Complete device bring-up: installs hardware timer clock, UART0 standard I/O, and panic handler.
    ///
    /// Leaves `Allocator.default` strictly zero-heap by default. Use `installHeap()` or `installAllocator(_:)`
    /// to opt into dynamic or static SRAM allocation.
    public static func install() {
        installClock()
        installStandardIO()
        installPanicHandler()
    }
}
