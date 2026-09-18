import Core

#if Embedded
    @usableFromInline
    @_silgen_name("time_us_64")
    func timeUs64() -> UInt64

    @usableFromInline
    @_silgen_name("sleep_us")
    func sleepUs(_ us: UInt64)

    @usableFromInline
    @_silgen_name("uart_write_blocking")
    func uartWriteBlocking(
        _ uart: UnsafeMutableRawPointer,
        _ src: UnsafePointer<UInt8>,
        _ len: Int
    )

    @usableFromInline
    @_silgen_name("uart_read_blocking")
    func uartReadBlocking(
        _ uart: UnsafeMutableRawPointer,
        _ dst: UnsafeMutablePointer<UInt8>,
        _ len: Int
    )

    @usableFromInline
    @_silgen_name("uart_is_readable")
    func uartIsReadable(_ uart: UnsafeMutableRawPointer) -> Bool

    @usableFromInline
    @_silgen_name("uart_is_writable")
    func uartIsWritable(_ uart: UnsafeMutableRawPointer) -> Bool

    private func picoMonotonicNow() -> UInt64 {
        timeUs64() &* 1_000
    }

    private func picoSleepNanos(_ nanos: UInt64) {
        sleepUs(nanos / 1_000)
    }

    private func picoWallNow() -> Int64 {
        Int64(timeUs64() &* 1_000)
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
        guard let uartPtr = UnsafeMutableRawPointer(bitPattern: PicoIO.uart0Base) else { return -1 }
        uartWriteBlocking(uartPtr, ptr, count)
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
        guard let uartPtr = UnsafeMutableRawPointer(bitPattern: PicoIO.uart0Base) else { return -1 }
        uartReadBlocking(uartPtr, ptr, count)
        return count
    }
#endif

/// Main entry point for initializing Core primitives on Raspberry Pi Pico.
public enum CorePico {
    /// Configures `Core.Clock.backend` with the RP2040 64-bit hardware timer (`time_us_64`).
    public static func installClock() {
        #if Embedded
            Clock.backend = ClockBackend(
                nowNanos: picoMonotonicNow,
                sleepNanos: picoSleepNanos,
                wallNanos: picoWallNow,
                minimumResolution: PicoClock.minimumResolution
            )
        #endif
    }

    /// Configures `Core.FS.File.defaultBackend` to route `standardOutput` and `standardInput`
    /// through RP2040 UART0.
    public static func installStandardIO() {
        #if Embedded
            FS.File.defaultBackend = FS.File.defaultBackend.overriding(
                read: picoReadHook,
                write: picoWriteHook
            )
        #endif
    }

    /// Configures `Core.Panic.handler` to report crash diagnostics over raw UART0 and pulse GPIO 25.
    public static func installPanicHandler() {
        PicoPanic.install()
    }

    /// Complete device bring-up: installs hardware timer clock, UART0 standard I/O, and panic handler.
    public static func install() {
        installClock()
        installStandardIO()
        installPanicHandler()
    }
}
