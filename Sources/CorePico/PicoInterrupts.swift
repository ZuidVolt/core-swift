import Core

/// Hardware interrupt identifiers and NVIC configuration for RP2040.
public enum PicoIRQ {
    /// Timer Alarm 0 IRQ (Interrupt 0).
    public static let timer0: UInt32 = 0
    /// Timer Alarm 1 IRQ (Interrupt 1).
    public static let timer1: UInt32 = 1
    /// Timer Alarm 2 IRQ (Interrupt 2).
    public static let timer2: UInt32 = 2
    /// Timer Alarm 3 IRQ (Interrupt 3).
    public static let timer3: UInt32 = 3
    /// PWM wrap IRQ (Interrupt 4).
    public static let pwm: UInt32 = 4
    /// USB controller IRQ (Interrupt 5).
    public static let usbCtrl: UInt32 = 5
    /// DMA Channel 0 IRQ (Interrupt 11).
    public static let dma0: UInt32 = 11
    /// SIO Inter-Core FIFO IRQ for Core 0 (Interrupt 15).
    public static let sioProc0: UInt32 = 15
    /// SIO Inter-Core FIFO IRQ for Core 1 (Interrupt 16).
    public static let sioProc1: UInt32 = 16
    /// PL011 UART0 IRQ (Interrupt 20).
    public static let uart0: UInt32 = 20
    /// PL011 UART1 IRQ (Interrupt 21).
    public static let uart1: UInt32 = 21
}

/// Interrupt-driven UART subsystem and PendSV software interrupt dispatcher.
///
/// Ensures all Swift `UnsafeContinuation` resumptions occur in **Thread mode**
/// on the process stack (via ARM PendSV), preventing task frames from executing
/// in Handler mode on the Main Stack Pointer (MSP).
public enum PicoInterrupts {

    /// Address of ARM Cortex-M0+ Interrupt Control and State Register (ICSR).
    public static let icsrAddress: UInt = 0xE000_ED04

    /// Address of ARM Cortex-M0+ NVIC Set-Enable Register (NVIC_ISER).
    public static let nvicIserAddress: UInt = 0xE000_E100

    /// Address of ARM Cortex-M0+ NVIC Clear-Enable Register (NVIC_ICER).
    public static let nvicIcerAddress: UInt = 0xE000_E180

    /// Bit position of PENDSVSET in ICSR (bit 28).
    public static let pendSvSetBit: UInt32 = 1 << 28

    /// Enables a hardware interrupt in the ARM Cortex-M0+ NVIC.
    @inlinable
    public static func enableIRQ(_ irq: UInt32) {
        #if Embedded
            if let iser = UnsafeMutablePointer<UInt32>(bitPattern: nvicIserAddress) {
                iser.pointee = 1 << irq
            }
        #endif
    }

    /// Disables a hardware interrupt in the ARM Cortex-M0+ NVIC.
    @inlinable
    public static func disableIRQ(_ irq: UInt32) {
        #if Embedded
            if let icer = UnsafeMutablePointer<UInt32>(bitPattern: nvicIcerAddress) {
                icer.pointee = 1 << irq
            }
        #endif
    }

    /// Triggers a PendSV software interrupt on the Cortex-M0+ processor.
    @inlinable
    public static func triggerPendSV() {
        #if Embedded
            if let icsr = UnsafeMutablePointer<UInt32>(bitPattern: icsrAddress) {
                icsr.pointee = pendSvSetBit
            }
        #else
            PicoVirtualPlatform.triggerVirtualPendSV()
        #endif
    }
}
