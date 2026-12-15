import Core
import CoreESP
import Testing

@Suite("CoreESP Foundation", .serialized)
struct CoreESPTests {
    @Test("GPIO configure, write, read, and toggle on EspVirtualPlatform")
    func gpioRoundtrip() throws {
        let virtual = EspVirtualPlatform()
        try virtual.withInstalled {
            let led = CoreESP.XiaoESP32C6.userLED
            try led.configure(direction: .output, pull: .none)
            #expect(virtual.directions[15] == .output)

            try led.setHigh()
            #expect(try led.isHigh() == true)
            #expect(try led.read() == .high)

            try led.toggle()
            #expect(try led.isHigh() == false)
            #expect(try led.read() == .low)

            try led.setLow()
            #expect(try led.read() == .low)
        }
    }

    @Test("EspClock advances deterministically on sleep")
    func clockAdvances() {
        let virtual = EspVirtualPlatform()
        virtual.withInstalled {
            #expect(EspClock.nowMicros() == 0)
            EspClock.sleep(.milliseconds(250))
            #expect(EspClock.nowMicros() == 250_000)
            #expect(EspClock.uptime() == .milliseconds(250))
        }
    }

    @Test("EspEntropy wires deterministic virtual RNG into Core UUID.v4")
    func entropyAndUUID() throws {
        let v1 = EspVirtualPlatform(seed: 12345)
        let v2 = EspVirtualPlatform(seed: 12345)

        let u1 = try v1.withInstalled { try UUID.v4() }
        let u2 = try v2.withInstalled { try UUID.v4() }
        #expect(u1 == u2)
        #expect(CoreESP.freeHeapBytes() == 0 || v1.freeHeap == 461_728)
    }
}
