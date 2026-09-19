import Core

/// Peripheral handle for the RP2040 Single-cycle I/O (SIO) inter-core mailbox FIFO.
///
/// The RP2040 SIO block contains an 8-entry deep 32-bit FIFO in each direction between
/// Core 0 and Core 1. Register addresses are automatically banked by hardware according
/// to the calling core's CPUID.
@frozen
public struct SIOFifo: ~Copyable {
    @inlinable
    public init() {}

    /// Whether data is available to read from this core's receive FIFO (VLD bit).
    @inlinable
    public var isReadReady: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioFifoStatus) {
                return (ptr.pointee & 0x01) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.isSIOReadReady
        #endif
    }

    /// Whether space is available to write into this core's transmit FIFO (RDY bit).
    @inlinable
    public var isWriteReady: Bool {
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioFifoStatus) {
                return (ptr.pointee & 0x02) != 0
            }
            return false
        #else
            return PicoVirtualPlatform.isSIOWriteReady
        #endif
    }

    /// Attempts to push a 32-bit value to the other core without blocking.
    /// Returns `true` if pushed, or `false` if the transmit FIFO was full.
    @inlinable
    @discardableResult
    public func push(_ value: UInt32) -> Bool {
        guard isWriteReady else { return false }
        #if Embedded
            if let ptr = UnsafeMutablePointer<UInt32>(bitPattern: PicoIO.sioFifoWrite) {
                ptr.pointee = value
            }
        #else
            PicoVirtualPlatform.pushSIO(value)
        #endif
        return true
    }

    /// Pushes a 32-bit value to the other core, spinning until space is available.
    @inlinable
    public func pushBlocking(_ value: UInt32) {
        while !push(value) {}
    }

    /// Attempts to read a 32-bit value sent from the other core without blocking.
    /// Returns the value, or `nil` if the receive FIFO was empty.
    @inlinable
    public func pop() -> UInt32? {
        guard isReadReady else { return nil }
        #if Embedded
            if let ptr = UnsafePointer<UInt32>(bitPattern: PicoIO.sioFifoRead) {
                return ptr.pointee
            }
            return nil
        #else
            return PicoVirtualPlatform.popSIO()
        #endif
    }

    /// Reads a 32-bit value sent from the other core, spinning until data arrives.
    @inlinable
    public func popBlocking() -> UInt32 {
        while true {
            if let val = pop() {
                return val
            }
        }
    }

    /// Discards all pending entries in the receive FIFO.
    @inlinable
    public func drain() {
        while pop() != nil {}
    }
}
