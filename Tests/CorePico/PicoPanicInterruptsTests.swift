import Testing

import Core
import CorePico

@Suite("Pico Panic and Interrupts Tests")
struct PicoPanicInterruptsTests {

    @Test("Panic handler records diagnostic failure event")
    func testPanicHandlerRecording() {
        let platform = VirtualPlatform()
        platform.run {
            CorePico.installPanicHandler()

            #expect(platform.lastPanic == nil)

            let msg = "Index out of range"
            let file = "Sources/MyEmbeddedApp.swift"
            let line: UInt32 = 88

            msg.withCString { msgPtr in
                file.withCString { filePtr in
                    Core::Panic.handler.hook(msgPtr, filePtr, line, nil)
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
        let platform = VirtualPlatform()
        platform.run {
            #expect(platform.virtualPendSVCount == 0)

            Interrupts.triggerPendSV()
            #expect(platform.virtualPendSVCount == 1)

            Interrupts.triggerPendSV()
            Interrupts.triggerPendSV()
            #expect(platform.virtualPendSVCount == 3)
        }
    }

    @Test("RP2040 NVIC hardware IRQ line number mappings")
    func testIRQConstants() {
        #expect(IRQ.timer0 == 0)
        #expect(IRQ.timer1 == 1)
        #expect(IRQ.timer2 == 2)
        #expect(IRQ.timer3 == 3)
        #expect(IRQ.pwm == 4)
        #expect(IRQ.usbCtrl == 5)
        #expect(IRQ.dma0 == 11)
        #expect(IRQ.sioProc0 == 15)
        #expect(IRQ.sioProc1 == 16)
        #expect(IRQ.uart0 == 20)
        #expect(IRQ.uart1 == 21)
    }
}
