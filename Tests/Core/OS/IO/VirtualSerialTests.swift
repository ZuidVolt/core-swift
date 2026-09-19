// Tests/Core/OS/IO/VirtualSerialTests.swift

import Core
import Testing

@Suite("Virtual Serial Stream & UART Simulation Tests")
struct VirtualSerialTests {

    @Test("VirtualSerialPort RX injection and TX draining")
    func testSerialRxTx() {
        let port = VirtualIO.VirtualSerialPort(name: "uart0", baudRate: 115_200, capacity: 1024)
        #expect(port.name == "uart0")
        #expect(port.baudRate == 115_200)
        #expect(port.availableRxBytes == 0)
        #expect(port.availableTxBytes == 0)

        // Inject data into RX
        port.injectRx("PING\n")
        #expect(port.availableRxBytes == 5)

        // Drain pending TX (initially empty)
        #expect(port.drainTx().isEmpty)

        // Reset
        port.reset()
        #expect(port.availableRxBytes == 0)
    }

    @Test("VirtualSerialPort backend integration with FS.File")
    func testSerialBackendIntegration() {
        let port = VirtualIO.VirtualSerialPort(name: "uart0", capacity: 512)
        let backend = port.makeBackend()

        // Preload incoming payload into virtual RX
        port.injectRx("COMMAND: STATUS\n")

        FS.File.withBackend(backend) {
            // Read incoming serial frame using standardInput
            var buf = [UInt8](repeating: 0, count: 64)
            var readCount = 0
            buf.withMutableByteSpan { span in
                readCount = (try? FS.File.standardInput.read(into: &span)) ?? 0
            }
            #expect(readCount == 16)
            let received = String(decoding: buf[0..<readCount], as: UTF8.self)
            #expect(received == "COMMAND: STATUS\n")

            // Write telemetry response through standardOutput
            let reply = "REPLY: ACTIVE\n"
            reply.withCString { cStr in
                _ = backend.write(1, cStr, reply.utf8.count)
            }

            // Peek before draining
            #expect(port.peekTxString() == "REPLY: ACTIVE\n")

            // Drain transmitted bytes from virtual port
            let transmitted = port.drainTxString()
            #expect(transmitted == "REPLY: ACTIVE\n")
            #expect(port.peekTx().isEmpty)
        }
    }

    @Test("VirtualSerialPort capacity backpressure and hardware overrun detection")
    func testSerialCapacityAndOverrun() {
        let port = VirtualIO.VirtualSerialPort(name: "uart0", capacity: 10)
        #expect(!port.hasRxOverrun)

        // Inject within capacity
        port.injectRx([1, 2, 3, 4, 5])
        #expect(!port.hasRxOverrun)
        #expect(port.availableRxBytes == 5)

        // Inject exceeding remaining capacity (space is 5, inject 10)
        port.injectRx([UInt8](repeating: 0xFF, count: 10))
        #expect(port.hasRxOverrun)
        #expect(port.availableRxBytes == 10) // capped at capacity

        port.clearRxOverrun()
        #expect(!port.hasRxOverrun)
    }

    @Test("VirtualSerialPort empty RX behavior with eofOnEmpty flag")
    func testEmptyRxBehavior() {
        let portNonBlocking = VirtualIO.VirtualSerialPort(name: "uart0", capacity: 64, eofOnEmpty: false)
        var buf: UInt8 = 0
        let resNonBlocking = withUnsafeMutablePointer(to: &buf) { ptr in
            portNonBlocking.read(into: ptr, count: 1)
        }
        #expect(resNonBlocking == -1) // wouldBlock

        let portEof = VirtualIO.VirtualSerialPort(name: "uart0", capacity: 64, eofOnEmpty: true)
        let resEof = withUnsafeMutablePointer(to: &buf) { ptr in
            portEof.read(into: ptr, count: 1)
        }
        #expect(resEof == 0) // EOF
    }

    @Test("VirtualSerialPort vectored writev and readv")
    func testVectoredIO() {
        let port = VirtualIO.VirtualSerialPort(name: "uart0", capacity: 256)
        let backend = port.makeBackend()

        var part1 = [UInt8]("HELLO ".utf8)
        var part2 = [UInt8]("WORLD\n".utf8)

        part1.withUnsafeMutableBytes { p1 in
            part2.withUnsafeMutableBytes { p2 in
                var iovs = [
                    IOVec(base: p1.baseAddress, len: p1.count),
                    IOVec(base: p2.baseAddress, len: p2.count)
                ]
                iovs.withUnsafeMutableBufferPointer { iovBuf in
                    let written = backend.writev(1, iovBuf.baseAddress, Int32(iovBuf.count))
                    #expect(written == 12)
                }
            }
        }
        #expect(port.drainTxString() == "HELLO WORLD\n")
    }
}
