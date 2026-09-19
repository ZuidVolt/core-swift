import Core
import CorePico
import PropertyBased
import Testing

@Suite("Pico Property-Based Tests", .serialized)
struct PicoPropertyTests {

    @Test("Arbitrary byte chunks round-trip identically through virtual UART0")
    func testUartRoundTripProperty() async {
        await propertyCheck(input: Gen<[UInt8]>.uartPayload()) { payload in
            let platform = PicoVirtualPlatform()
            platform.run {
                payload.withSpan { span in
                    try? FS.File.standardOutput.writeAll(from: ByteSpan(span))
                }
                let captured = platform.uart0.drainTx()
                #expect(captured == payload)
            }
        }
    }

    @Test("Virtual monotonic clock increases monotonically under random time advances")
    func testClockMonotonicProperty() async {
        await propertyCheck(input: Gen<UInt32>.picoMicroseconds()) { step in
            let platform = PicoVirtualPlatform()
            platform.run {
                let t1 = Instant.now()
                platform.advanceTime(micros: UInt64(step))
                let t2 = Instant.now()
                #expect(t2 >= t1)
                #expect(t1.duration(to: t2) == .microseconds(Int64(step)))
            }
        }
    }

    @Test("Arbitrary sequences of GPIO pin operations match reference state machine")
    func testGPIOPinStateProperty() async {
        await propertyCheck(input: Gen<[GPIOOp]>.gpioOps()) { ops in
            let platform = PicoVirtualPlatform()
            platform.run {
                PicoPeripherals.resetForTesting()
                guard let peripherals = PicoPeripherals.take() else {
                    Issue.record("Failed to take peripherals")
                    return
                }

                let pins = peripherals.pins
                let pin = pins.gpio25.intoOutput()
                var expectedState = false

                for op in ops {
                    switch op {
                    case .setHigh:
                        pin.setHigh()
                        expectedState = true
                    case .setLow:
                        pin.setLow()
                        expectedState = false
                    case .toggle:
                        pin.toggle()
                        expectedState = !expectedState
                    }

                    let currentState = pin.isHigh
                    #expect(currentState == expectedState)
                }
            }
        }
    }

    @Test("Arbitrary SIO FIFO push/pop sequences match FIFO queue invariants")
    func testSIOFifoProperty() async {
        await propertyCheck(input: Gen<[SIOOp]>.sioOps()) { ops in
            let platform = PicoVirtualPlatform()
            platform.run {
                PicoPeripherals.resetForTesting()
                guard let peripherals = PicoPeripherals.take() else {
                    Issue.record("Failed to take peripherals")
                    return
                }

                platform.sioLoopback = true
                let sio = peripherals.sio
                var modelQueue: [UInt32] = []

                for op in ops {
                    switch op {
                    case .push(let val):
                        if modelQueue.count < 8 {
                            let pushed = sio.push(val)
                            #expect(pushed)
                            modelQueue.append(val)
                        } else {
                            let pushed = sio.push(val)
                            #expect(!pushed)
                        }
                    case .pop:
                        let actual = sio.pop()
                        if modelQueue.isEmpty {
                            #expect(actual == nil)
                        } else {
                            let expected = modelQueue.removeFirst()
                            #expect(actual == expected)
                        }
                    }
                }
            }
        }
    }

    @Test("Arbitrary SPSC ring buffer push/pop sequences preserve FIFO queue invariants")
    func testSPSCRingBufferProperty() async {
        await propertyCheck(input: Gen<[SPSCOp]>.spscOps()) { ops in
            var ring = SPSCRingBuffer<16, UInt8>()
            var model: [UInt8] = []

            for op in ops {
                switch op {
                case .push(let byte):
                    if model.count < 16 {
                        let pushed = ring.push(byte)
                        #expect(pushed)
                        model.append(byte)
                    } else {
                        let pushed = ring.push(byte)
                        #expect(!pushed)
                    }
                case .pop:
                    let val = ring.pop()
                    if model.isEmpty {
                        #expect(val == nil)
                    } else {
                        let expected = model.removeFirst()
                        #expect(val == expected)
                    }
                case .peek:
                    let peeked = ring.peek()
                    #expect(peeked == model.first)
                case .clear:
                    ring.clear()
                    model.removeAll()
                }

                let actualCount = ring.count
                #expect(actualCount == model.count)
                let actualEmpty = ring.isEmpty
                #expect(actualEmpty == model.isEmpty)
                let actualFull = ring.isFull
                #expect(actualFull == (model.count == 16))
            }
        }
    }
}
