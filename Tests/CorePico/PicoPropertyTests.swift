import Core
import CorePico
import PropertyBased
import Testing

@Suite("Pico Property-Based Tests", .serialized)
struct PicoPropertyTests {
    @Test("Arbitrary byte chunks round-trip identically through virtual UART0")
    func testUartRoundTripProperty() async {
        let bytesGen = Generator<[UInt8], Shrink.None<[UInt8]>> { rng in
            let count = Int.random(in: 0...256, using: &rng)
            var result = [UInt8]()
            result.reserveCapacity(count)
            for _ in 0..<count {
                result.append(UInt8.random(in: 0...255, using: &rng))
            }
            return result
        }

        await propertyCheck(input: bytesGen) { payload in
            let platform = PicoVirtualPlatform()
            platform.run {
                payload.withSpan { span in
                    try? FS.File.standardOutput.writeAll(from: ByteSpan(span))
                }
                let captured = platform.drainUartOutput()
                #expect(captured == payload)
            }
        }
    }

    @Test("Virtual monotonic clock increases monotonically under random time advances")
    func testClockMonotonicProperty() async {
        let stepGen = Generator<UInt32, Shrink.None<UInt32>> { rng in
            UInt32.random(in: 0...100_000, using: &rng)
        }

        await propertyCheck(input: stepGen) { step in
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
}
