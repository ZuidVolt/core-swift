import Core
import CorePico
import Foundation
import Synchronization
import Testing

@Suite("Pico I/O Tests", .serialized)
struct PicoIOTests {
    @Test("Standard output writes direct bytes to virtual UART0 TX FIFO")
    func testStandardOutputWriting() throws {
        let platform = PicoVirtualPlatform()
        try platform.run {
            try FS.File.standardOutput.writeAll(from: "Hello, Pico RP2040!\n")
            #expect(platform.uart0.peekTxString() == "Hello, Pico RP2040!\n")
            #expect(platform.uart0.drainTxString() == "Hello, Pico RP2040!\n")
            #expect(platform.uart0.peekTx().isEmpty)
        }
    }

    @Test("Standard input reads bytes injected into virtual UART0 RX FIFO")
    func testStandardInputReading() throws {
        let platform = PicoVirtualPlatform()
        try platform.run {
            platform.uart0.injectRx("PicoInput")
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
            platform.uart0.injectRx("Line 1\nLine 2\nLine 3\n")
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
        #expect(!platform.uart0.hasRxOverrun)

        // Inject exactly 32 bytes (boundary limit)
        let exact32 = [UInt8](repeating: 0x41, count: 32)
        platform.uart0.injectRx(exact32)
        #expect(!platform.uart0.hasRxOverrun)

        // Inject 1 more byte (33 bytes > 32 FIFO depth -> overrun)
        platform.uart0.injectRx([0x42])
        #expect(platform.uart0.hasRxOverrun)

        platform.uart0.clearRxOverrun()
        #expect(!platform.uart0.hasRxOverrun)
    }

    @Test("Dual-UART: UART1 communication on virtual platform")
    func testDualUARTVirtualPlatform() {
        PicoPeripherals.resetForTesting()
        defer { PicoPeripherals.resetForTesting() }
        let platform = PicoVirtualPlatform()
        platform.run {
            guard let peripherals = PicoPeripherals.take() else {
                Issue.record("Failed to take peripherals")
                return
            }
            defer { PicoPeripherals.resetForTesting() }

            let writableBefore = peripherals.uart1.isWritable
            #expect(writableBefore)
            let readableBefore = peripherals.uart1.isReadable
            #expect(!readableBefore)

            // Write over UART1
            let txBytes = Array("AT+PING\r\n".utf8)
            txBytes.withByteSpan { span in
                peripherals.uart1.write(span)
            }
            #expect(platform.uart1.drainTxString() == "AT+PING\r\n")

            // Inject reply into UART1 RX
            platform.uart1.injectRx("OK\r\n")
            let readableAfter = peripherals.uart1.isReadable
            #expect(readableAfter)

            var rxBuf = [UInt8](repeating: 0, count: 16)
            var n = 0
            rxBuf.withMutableByteSpan { span in
                n = peripherals.uart1.read(into: &span)
            }
            #expect(n == 4)
            #expect(String(decoding: rxBuf[0..<n], as: UTF8.self) == "OK\r\n")
        }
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
        PicoPeripherals.resetForTesting()
    }

    @Test("PicoPeripherals concurrent take contention guarantees exact single acquisition with zero race")
    func testPeripheralsConcurrentContention() {
        for _ in 0..<20 {
            PicoPeripherals.resetForTesting()
            let successes = Atomic<Int>(0)
            DispatchQueue.concurrentPerform(iterations: 16) { _ in
                if let p = PicoPeripherals.take() {
                    _ = p
                    successes.wrappingAdd(1, ordering: .relaxed)
                }
            }
            #expect(successes.load(ordering: .relaxed) == 1)
        }
        PicoPeripherals.resetForTesting()
    }
}
