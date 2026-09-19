// Sources/CorePico/PicoPanic.swift

public import Core

/// Bare-metal panic and crash diagnostics handler for Raspberry Pi Pico (RP2040).
///
/// Bypasses all dynamic allocations, ring buffers, and interrupt machinery:
/// - Writes panic diagnostics directly to hardware UART0 registers.
/// - Flashes the onboard LED (GPIO 25) with an SOS beacon pattern (`... --- ...`).
/// - Halts the core in a low-power sleep loop.
public enum PicoPanic {

    #if Embedded
        @usableFromInline
        internal static func writeRawUart0(_ byte: UInt8) {
            let uartBase = PicoIO.uart0Base
            // Poll UART0 Flag Register (UARTFR at offset 0x18, bit 5 = TXFF)
            guard let frPtr = UnsafePointer<UInt32>(bitPattern: uartBase + 0x18),
                let drPtr = UnsafeMutablePointer<UInt32>(bitPattern: uartBase + 0x00)
            else { return }

            while (frPtr.pointee & (1 << 5)) != 0 {}
            drPtr.pointee = UInt32(byte)
        }

        @usableFromInline
        internal static func writeRawUart0String(_ str: UnsafePointer<CChar>?) {
            guard let str else { return }
            var ptr = str
            while ptr.pointee != 0 {
                let byte = UInt8(bitPattern: ptr.pointee)
                if byte == 0x0A {  // \n -> \r\n
                    writeRawUart0(0x0D)
                }
                writeRawUart0(byte)
                ptr = ptr.advanced(by: 1)
            }
        }

        @usableFromInline
        internal static func writeRawUart0Decimal(_ value: UInt32) {
            if value == 0 {
                writeRawUart0(0x30)
                return
            }
            var buf = (
                UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0)
            )
            var n = value
            var idx = 0
            withUnsafeMutableBytes(of: &buf) { ptr in
                while n > 0 {
                    ptr[idx] = UInt8(0x30 + (n % 10))
                    n /= 10
                    idx += 1
                }
                for i in (0..<idx).reversed() {
                    writeRawUart0(ptr[i])
                }
            }
        }

        @usableFromInline
        internal static func pulseLed(delayCycles: Int) {
            // SIO_GPIO_OUT_SET (0x14) for GPIO 25 (bit 25 = 0x02000000)
            if let setPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x14) {
                setPtr.pointee = 1 << 25
            }
            var c = 0
            while c < delayCycles { c &+= 1 }
            // SIO_GPIO_OUT_CLR (0x18) for GPIO 25
            if let clrPtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x18) {
                clrPtr.pointee = 1 << 25
            }
            c = 0
            while c < delayCycles { c &+= 1 }
        }

        @usableFromInline
        internal static func flashSOS() {
            let shortPulse = 1_000_000
            let longPulse = 3_000_000

            while true {
                // 3 Short (...)
                for _ in 0..<3 { pulseLed(delayCycles: shortPulse) }
                // 3 Long (---)
                for _ in 0..<3 { pulseLed(delayCycles: longPulse) }
                // 3 Short (...)
                for _ in 0..<3 { pulseLed(delayCycles: shortPulse) }
                // Inter-word pause
                var p = 0
                while p < 5_000_000 { p &+= 1 }
            }
        }
    #endif

    /// The C-convention panic hook installed into `Core.Panic.handler`.
    public static let hook: PanicHook = { message, file, line, _ in
        #if Embedded
            writeRawUart0String("\r\n\r\n========================================\r\n")
            writeRawUart0String(" BARE-METAL PANIC: Core Assertion Failed\r\n")
            writeRawUart0String("========================================\r\n")

            if let file {
                writeRawUart0String("Location: ")
                writeRawUart0String(file)
                writeRawUart0String(":")
                writeRawUart0Decimal(line)
                writeRawUart0String("\r\n")
            }

            if let message {
                writeRawUart0String("Message:  ")
                writeRawUart0String(message)
                writeRawUart0String("\r\n")
            }

            writeRawUart0String("Halting system & blinking SOS beacon on GPIO 25...\r\n")

            // Ensure GPIO 25 is enabled as output
            if let oePtr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioBase + 0x24) {
                oePtr.pointee = 1 << 25
            }

            flashSOS()
        #else
            // In hosted simulation / test environments, record event without halting
            PicoVirtualPlatform.recordPanic(message: message, file: file, line: line)
        #endif
    }

    /// Installs this bare-metal panic handler as `Core.Panic.handler`.
    public static func install() {
        Panic.handler = PanicHandler(hook: hook)
    }
}
