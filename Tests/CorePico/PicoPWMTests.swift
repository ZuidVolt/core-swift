import Testing
import Core
@testable import CorePico

@Suite("Pico PWM and HAL Hardware Tests")
struct PicoPWMTests {
    @Test("PWMSlice wrap, compare, and duty cycles on virtual platform")
    func testPWMSliceOperations() {
        let platform = PicoVirtualPlatform()
        platform.run {
            let slice = PWMSlice(sliceNumber: 2)
            slice.setWrap(1000)
            #expect(slice.wrap == 1000)

            // Test Channel A & B compare
            slice.setChannelA(250)
            slice.setChannelB(750)
            let state1 = PicoVirtualPlatform.getPWMSlice(2)
            #expect(state1.compareA == 250)
            #expect(state1.compareB == 750)

            // Test integer permille duty cycle
            slice.setDutyCycleA(permille: 500) // 50% of 1000 = 500
            slice.setDutyCycleB(permille: 100) // 10% of 1000 = 100
            let state2 = PicoVirtualPlatform.getPWMSlice(2)
            #expect(state2.compareA == 500)
            #expect(state2.compareB == 100)

            // Test float percent duty cycle
            slice.setDutyCycleA(percent: 0.25) // 25% of 1000 = 250
            slice.setDutyCycleB(percent: 0.80) // 80% of 1000 = 800
            let state3 = PicoVirtualPlatform.getPWMSlice(2)
            #expect(state3.compareA == 250)
            #expect(state3.compareB == 800)

            // Test clock divider
            slice.setClockDivider(integer: 4, fraction: 8)
            let stateDiv = PicoVirtualPlatform.getPWMSlice(2)
            #expect(stateDiv.divInt == 4)
            #expect(stateDiv.divFrac == 8)

            // Test enable / disable
            let initEnabled = slice.isEnabled
            #expect(!initEnabled)
            slice.enable()
            let enabledAfterEnable = slice.isEnabled
            #expect(enabledAfterEnable)
            slice.disable()
            let enabledAfterDisable = slice.isEnabled
            #expect(!enabledAfterDisable)
        }
    }

    @Test("Pin intoPWM type-state transition configures GPIO pad function 4")
    func testPinIntoPWM() {
        let platform = PicoVirtualPlatform()
        platform.run {
            let pins = Pins()
            let pwmPin = pins.gpio15.intoPWM()
            _ = pwmPin
            #expect(PicoVirtualPlatform.getPinFunction(15) == PicoIO.gpioFuncPwm)
        }
    }

    @Test("Pin conformance to DigitalOutput and DigitalInput HAL traits")
    func testPinHALConformance() {
        let platform = PicoVirtualPlatform()
        platform.run {
            let pins = Pins()
            var outPin = pins.gpio25.intoOutput()

            // Verify DigitalOutput methods
            outPin.setHigh()
            let high1 = outPin.isHigh
            #expect(high1)
            #expect(PicoVirtualPlatform.getPinLevel(25) == true)

            outPin.setLow()
            let high2 = outPin.isHigh
            #expect(!high2)
            #expect(PicoVirtualPlatform.getPinLevel(25) == false)

            outPin.toggle()
            let high3 = outPin.isHigh
            #expect(high3)

            outPin.set(false)
            let high4 = outPin.isHigh
            #expect(!high4)

            // Generic driver test with Pin
            func driveHigh<D: ~Copyable & DigitalOutput>(_ dev: inout D) {
                dev.setHigh()
            }
            driveHigh(&outPin)
            let high5 = outPin.isHigh
            #expect(high5)
        }
    }

    @Test("UART streaming and UARTStream TextOutputStream on virtual platform")
    func testUARTStreaming() {
        let platform = PicoVirtualPlatform()
        platform.run {
            let uart0 = UART0()
            uart0.write("Hello UART0!")
            uart0.printLine(" Line 2")

            var stream = uart0.stream
            print("Pico telemetry: \(12345)", to: &stream)

            // Verify bytes in virtual UART0 TX buffer
            let drained = platform.uart0.drainTxString()
            #expect(drained.contains("Hello UART0!"))
            #expect(drained.contains("Line 2\n"))
            #expect(drained.contains("Pico telemetry: 12345\n"))
        }
    }

    @Test("CorePico installHeap and installAllocator wiring")
    func testCorePicoAllocators() {
        // Test installHeap
        CorePico.installHeap()
        var list = List<Int>()
        list.append(1)
        list.append(2)
        #expect(list.count == 2)

        // Test installAllocator with BufferArena
        var sram = [UInt8](repeating: 0, count: 512)
        sram.withUnsafeMutableBytes { rawBuf in
            var arena = BufferArena(buffer: rawBuf)
            withUnsafeMutablePointer(to: &arena) { arenaPtr in
                CorePico.installAllocator(arenaPtr.allocator)
                var arenaList = List<Int>()
                arenaList.append(42)
                #expect(arenaList.count == 1)
                #expect(arenaPtr.pointee.offset > 0)
            }
        }
        // Restore system allocator for following tests
        Allocator.default = .system
    }
}
