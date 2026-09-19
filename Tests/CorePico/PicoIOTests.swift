import Core
import CorePico
import Testing

@Suite("Pico I/O Tests", .serialized)
struct PicoIOTests {
    @Test("Standard output writes direct bytes to virtual UART0 TX FIFO")
    func testStandardOutputWriting() throws {
        let platform = PicoVirtualPlatform()
        try platform.run {
            try FS.File.standardOutput.writeAll(from: "Hello, Pico RP2040!\n")
            #expect(platform.peekUartOutputString() == "Hello, Pico RP2040!\n")
            #expect(platform.drainUartOutputString() == "Hello, Pico RP2040!\n")
            #expect(platform.peekUartOutput().isEmpty)
        }
    }

    @Test("Standard input reads bytes injected into virtual UART0 RX FIFO")
    func testStandardInputReading() throws {
        let platform = PicoVirtualPlatform()
        try platform.run {
            platform.injectUartInput("PicoInput")
            var buffer = [UInt8](repeating: 0, count: 16)
            var bytesRead = 0
            try buffer.withUnsafeMutableBufferPointer { ptr in
                var span = MutableByteSpan(MutableSpan(_unsafeElements: ptr))
                bytesRead = try FS.File.standardInput.read(into: &span)
            }
            #expect(bytesRead == 9)
            let received = String(decoding: buffer.prefix(9), as: UTF8.self)
            #expect(received == "PicoInput")
        }
    }

    @Test("BufferedReader streams lines across virtual UART")
    func testBufferedReaderOverVirtualUART() throws {
        let platform = PicoVirtualPlatform()
        try platform.run {
            platform.injectUartInput("Line 1\nLine 2\nLine 3\n")
            let stdin = FS.File.standardInput
            var reader = IO.BufferedReader<64>(stdin)
            var list = List<UInt8>()

            let ok1 = try reader.readLine(into: &list, strippingNewline: true)
            #expect(ok1)
            #expect(String(decoding: Array(list), as: UTF8.self) == "Line 1")

            list.removeAll()
            let ok2 = try reader.readLine(into: &list, strippingNewline: true)
            #expect(ok2)
            #expect(String(decoding: Array(list), as: UTF8.self) == "Line 2")

            list.removeAll()
            let ok3 = try reader.readLine(into: &list, strippingNewline: true)
            #expect(ok3)
            #expect(String(decoding: Array(list), as: UTF8.self) == "Line 3")

            list.removeAll()
            let ok4 = try reader.readLine(into: &list, strippingNewline: true)
            #expect(!ok4)
        }
    }

    @Test("PL011 32-byte FIFO overrun detection")
    func testFifoOverrunDetection() {
        let platform = PicoVirtualPlatform()
        #expect(!platform.uartRxOverrun)

        // Inject exactly 32 bytes (boundary limit)
        let exact32 = [UInt8](repeating: 0x41, count: 32)
        platform.injectUartInput(exact32)
        #expect(!platform.uartRxOverrun)

        // Inject 1 more byte (33 bytes > 32 FIFO depth -> overrun)
        platform.injectUartInput([0x42])
        #expect(platform.uartRxOverrun)

        platform.clearOverrun()
        #expect(!platform.uartRxOverrun)
    }

    @Test("PicoPeripherals singleton take and consumption binding")
    func testPeripheralsSingleton() {
        PicoPeripherals.resetForTesting()
        guard var peripherals = PicoPeripherals.take() else {
            Issue.record("Expected first PicoPeripherals.take() to succeed")
            return
        }

        // Second take must fail
        if PicoPeripherals.take() != nil {
            Issue.record("Expected second PicoPeripherals.take() to return nil")
        }

        // Bind UART0 to standard I/O
        peripherals.bindStandardIO()

        // After reset, take succeeds again
        PicoPeripherals.resetForTesting()
        if let secondTake = PicoPeripherals.take() {
            _ = secondTake
        } else {
            Issue.record("Expected take() to succeed after reset")
        }
    }
}
