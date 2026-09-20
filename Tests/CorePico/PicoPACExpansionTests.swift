import Core
import CorePico
import Testing

@Suite("Pico PAC Expansions Tests", .serialized)
struct PicoPACExpansionTests {

    @Test("GPIO Pin type-state transitions and output operations")
    func testGPIOPinOperations() {
        let platform = PicoVirtualPlatform()
        platform.run {
            PicoPeripherals.resetForTesting()
            guard let peripherals = PicoPeripherals.take() else {
                Issue.record("Failed to take peripherals")
                return
            }

            let pins = peripherals.pins
            let led = pins.gpio25.intoOutput()

            let initiallyHigh = led.isHigh
            #expect(!initiallyHigh)

            led.setHigh()
            let highAfterSet = led.isHigh
            #expect(highAfterSet)

            led.setLow()
            let lowAfterSet = led.isHigh
            #expect(!lowAfterSet)

            led.toggle()
            let toggledHigh = led.isHigh
            #expect(toggledHigh)

            led.toggle()
            let toggledLow = led.isHigh
            #expect(!toggledLow)
        }
    }

    @Test("GPIO Input pin reading and virtual level simulation")
    func testGPIOInputPin() {
        let platform = PicoVirtualPlatform()
        platform.run {
            PicoPeripherals.resetForTesting()
            guard let peripherals = PicoPeripherals.take() else {
                Issue.record("Failed to take peripherals")
                return
            }

            let pins = peripherals.pins
            let button = pins.gpio16.intoInput(pull: PullUp.self)

            // Initially low in simulation
            let isLow0 = button.isLow
            #expect(isLow0)

            // Simulate external button press (high)
            PicoVirtualPlatform.setPinLevel(16, high: true)
            let isHigh1 = button.isHigh
            #expect(isHigh1)
            let isLow1 = button.isLow
            #expect(!isLow1)

            // Simulate release
            PicoVirtualPlatform.setPinLevel(16, high: false)
            let isLow2 = button.isLow
            #expect(isLow2)
        }
    }

    @Test("SIO Inter-Core Mailbox FIFO push, pop, and capacity")
    func testSIOFifo() {
        let platform = PicoVirtualPlatform()
        platform.run {
            PicoPeripherals.resetForTesting()
            guard let peripherals = PicoPeripherals.take() else {
                Issue.record("Failed to take peripherals")
                return
            }

            let sio = peripherals.sio
            let writeReady = sio.isWriteReady
            #expect(writeReady)
            let readReady0 = sio.isReadReady
            #expect(!readReady0)

            // Push 8 items into transmit queue
            for i in 1...8 {
                let pushed = sio.push(UInt32(i * 100))
                #expect(pushed)
            }

            // 9th push should fail because SIO FIFO is 8-deep
            let overPushed = sio.push(999)
            #expect(!overPushed)

            let transmitted = platform.drainSIOOutput()
            #expect(transmitted == [100, 200, 300, 400, 500, 600, 700, 800])

            // Inject input from Core 1
            platform.injectSIOInput(42)
            platform.injectSIOInput(84)
            let readReady2 = sio.isReadReady
            #expect(readReady2)

            let r1 = sio.pop()
            let r2 = sio.pop()
            #expect(r1 == 42)
            #expect(r2 == 84)
            let r3 = sio.pop()
            #expect(r3 == nil)
        }
    }

    @Test("Watchdog countdown start, feed, and scratch boot reason telemetry")
    func testWatchdogTelemetry() {
        let platform = PicoVirtualPlatform()
        platform.run {
            PicoPeripherals.resetForTesting()
            guard let peripherals = PicoPeripherals.take() else {
                Issue.record("Failed to take peripherals")
                return
            }

            let watchdog = peripherals.watchdog

            // Start watchdog with 1 second timeout
            watchdog.start(timeout: .seconds(1))
            #expect(platform.watchdogTimeoutMicros == 1_000_000)
            #expect(platform.watchdogFed)

            // Feed watchdog
            platform.resetWatchdogFed()
            watchdog.feed()
            #expect(platform.watchdogFed)

            // Clean boot initially
            let causedReboot0 = watchdog.causedReboot
            #expect(!causedReboot0)
            let bootReason0 = Watchdog.bootReason
            #expect(bootReason0 == 0)

            // Simulate previous crash reset with error code 0xDEAD_BEEF
            PicoVirtualPlatform.triggerWatchdogReboot(reason: 0xDEAD_BEEF)
            let causedReboot1 = watchdog.causedReboot
            #expect(causedReboot1)
            let bootReason1 = Watchdog.bootReason
            #expect(bootReason1 == 0xDEAD_BEEF)
        }
    }
}
