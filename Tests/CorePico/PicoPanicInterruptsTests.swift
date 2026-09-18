import Testing

import Core
import CorePico

@Suite("Pico Panic and Interrupts Tests")
struct PicoPanicInterruptsTests {

    @Test("Panic handler records diagnostic failure event")
    func testPanicHandlerRecording() {
        let platform = PicoVirtualPlatform()
        platform.run {
            CorePico.installPanicHandler()

            #expect(platform.lastPanic == nil)

            let msg = "Index out of range"
            let file = "Sources/MyEmbeddedApp.swift"
            let line: UInt32 = 88

            msg.withCString { msgPtr in
                file.withCString { filePtr in
                    Panic.handler.hook(msgPtr, filePtr, line, nil)
                }
            }

            guard let recorded = platform.lastPanic else {
                Issue.record("Expected panic to be recorded")
                return
            }

            #expect(recorded.message == msg)
            #expect(recorded.file == file)
            #expect(recorded.line == line)
        }
    }

    @Test("PendSV software interrupt triggering simulation")
    func testPendSVTrigger() {
        let platform = PicoVirtualPlatform()
        platform.run {
            #expect(platform.virtualPendSVCount == 0)

            PicoInterrupts.triggerPendSV()
            #expect(platform.virtualPendSVCount == 1)

            PicoInterrupts.triggerPendSV()
            PicoInterrupts.triggerPendSV()
            #expect(platform.virtualPendSVCount == 3)
        }
    }

    @Test("RP2040 NVIC hardware IRQ line number mappings")
    func testIRQConstants() {
        #expect(PicoIRQ.timer0 == 0)
        #expect(PicoIRQ.timer1 == 1)
        #expect(PicoIRQ.timer2 == 2)
        #expect(PicoIRQ.timer3 == 3)
        #expect(PicoIRQ.pwm == 4)
        #expect(PicoIRQ.usbCtrl == 5)
        #expect(PicoIRQ.dma0 == 11)
        #expect(PicoIRQ.sioProc0 == 15)
        #expect(PicoIRQ.sioProc1 == 16)
        #expect(PicoIRQ.uart0 == 20)
        #expect(PicoIRQ.uart1 == 21)
    }
}
