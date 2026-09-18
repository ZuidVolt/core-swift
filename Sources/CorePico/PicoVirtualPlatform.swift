// Sources/CorePico/PicoVirtualPlatform.swift

#if !Embedded

    public import Core
    import Foundation

    /// In-memory virtual platform simulating a Raspberry Pi Pico (RP2040) environment on host systems.
    ///
    /// Provides:
    /// - Exact 1-microsecond hardware timer resolution.
    /// - Deterministic time advancing (`advanceTime`).
    /// - Standard I/O loopback simulating RP2040 PL011 UART0 (32-byte hardware FIFO).
    /// - Receive FIFO overrun error detection when unread input exceeds 32 bytes.
    /// - Scoped execution harness (`run`) that automatically binds and restores `Clock.backend` and `FS.File.backend`.
    public final class PicoVirtualPlatform: @unchecked Sendable {
        @TaskLocal
        internal static var activePlatform: PicoVirtualPlatform?

        public private(set) var currentMicros: UInt64
        public private(set) var uart0RxBuffer: [UInt8]
        public private(set) var uart0TxBuffer: [UInt8]
        public private(set) var uartRxOverrun: Bool

        /// Capacity of the PL011 UART receive FIFO.
        public static let fifoCapacity: Int = PicoIO.fifoDepth

        public init(initialMicros: UInt64 = 0) {
            self.currentMicros = initialMicros
            self.uart0RxBuffer = []
            self.uart0TxBuffer = []
            self.uartRxOverrun = false
        }

        /// The current virtual monotonic time in nanoseconds.
        public var currentNanos: UInt64 {
            currentMicros * 1_000
        }

        /// Advances virtual monotonic time by the given duration.
        public func advanceTime(by duration: Duration) {
            let micros = UInt64(max(0, duration.nanoseconds / 1_000))
            currentMicros += micros
        }

        /// Advances virtual monotonic time by a specific number of microseconds.
        public func advanceTime(micros: UInt64) {
            currentMicros += micros
        }

        /// Injects bytes into the virtual UART0 receive FIFO.
        ///
        /// If total buffered unread bytes exceed 32 (`fifoCapacity`), sets `uartRxOverrun` to `true`.
        public func injectUartInput(_ bytes: [UInt8]) {
            uart0RxBuffer.append(contentsOf: bytes)
            if uart0RxBuffer.count > Self.fifoCapacity {
                uartRxOverrun = true
            }
        }

        /// Injects an ASCII/UTF-8 string into the virtual UART0 receive FIFO.
        public func injectUartInput(_ string: String) {
            injectUartInput(Array(string.utf8))
        }

        /// Clears the overrun error flag (analogous to writing to UARTECR on RP2040).
        public func clearOverrun() {
            uartRxOverrun = false
        }

        /// Returns and drains all bytes written to UART0 transmit FIFO.
        public func drainUartOutput() -> [UInt8] {
            let out = uart0TxBuffer
            uart0TxBuffer.removeAll(keepingCapacity: true)
            return out
        }

        /// Inspects bytes written to UART0 transmit FIFO without clearing.
        public func peekUartOutput() -> [UInt8] {
            uart0TxBuffer
        }

        /// Returns and drains all bytes written to UART0 as a UTF-8 string.
        public func drainUartOutputString() -> String {
            String(decoding: drainUartOutput(), as: UTF8.self)
        }

        /// Inspects bytes written to UART0 as a UTF-8 string without clearing.
        public func peekUartOutputString() -> String {
            String(decoding: peekUartOutput(), as: UTF8.self)
        }

        /// Internal virtual read handler invoked by the I/O backend.
        internal func virtualRead(fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
            guard let buf, count > 0 else { return 0 }
            guard fd == 0 else { return -1 }
            let toRead = min(count, uart0RxBuffer.count)
            if toRead == 0 { return 0 }
            let readSlice = uart0RxBuffer.prefix(toRead)
            readSlice.withUnsafeBufferPointer { ptr in
                buf.copyMemory(from: ptr.baseAddress!, byteCount: toRead)
            }
            uart0RxBuffer.removeFirst(toRead)
            return toRead
        }

        /// Internal virtual write handler invoked by the I/O backend.
        internal func virtualWrite(fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
            guard let buf, count > 0 else { return 0 }
            guard fd == 1 || fd == 2 else { return -1 }
            let ptr = buf.assumingMemoryBound(to: UInt8.self)
            let buffer = UnsafeBufferPointer(start: ptr, count: count)
            uart0TxBuffer.append(contentsOf: buffer)
            return count
        }

        /// Internal virtual writev handler.
        internal func virtualWritev(fd: Int32, iov: UnsafeRawPointer?, iovcnt: Int32) -> Int {
            guard let iov, iovcnt > 0 else { return 0 }
            let vecs = iov.assumingMemoryBound(to: IOVec.self)
            var total = 0
            for i in 0..<Int(iovcnt) {
                let v = vecs[i]
                guard let base = v.base, v.len > 0 else { continue }
                let w = virtualWrite(fd: fd, buf: base, count: v.len)
                if w < 0 { return total > 0 ? total : w }
                total += w
            }
            return total
        }

        /// Internal virtual readv handler.
        internal func virtualReadv(fd: Int32, iov: UnsafeMutableRawPointer?, iovcnt: Int32) -> Int {
            guard let iov, iovcnt > 0 else { return 0 }
            let vecs = iov.assumingMemoryBound(to: IOVec.self)
            var total = 0
            for i in 0..<Int(iovcnt) {
                let v = vecs[i]
                guard let base = v.base, v.len > 0 else { continue }
                let r = virtualRead(fd: fd, buf: base, count: v.len)
                if r <= 0 { return total > 0 ? total : r }
                total += r
            }
            return total
        }

        public func makeIOBackend() -> IO.Backend {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            var backend = IO.Backend(
                open: { _, _, _, _ in -1 },
                close: { _, _ in 0 },
                read: { ctx, fd, buf, count in
                    guard let ctx else { return -1 }
                    let platform = Unmanaged<PicoVirtualPlatform>.fromOpaque(ctx).takeUnretainedValue()
                    return platform.virtualRead(fd: fd, buf: buf, count: count)
                },
                write: { ctx, fd, buf, count in
                    guard let ctx else { return -1 }
                    let platform = Unmanaged<PicoVirtualPlatform>.fromOpaque(ctx).takeUnretainedValue()
                    return platform.virtualWrite(fd: fd, buf: buf, count: count)
                },
                pread: { _, _, _, _, _ in -1 },
                pwrite: { _, _, _, _, _ in -1 },
                seek: { _, _, _, _ in -1 },
                sync: { _, _ in 0 },
                pipe: { _, _, _ in -1 },
                flock: { _, _, _ in 0 },
                stat: { _, _, _, _, _ in -1 },
                truncate: { _, _, _ in -1 },
                duplicate: { _, fd in fd },
                isNonBlocking: { _, _ in 0 },
                setNonBlocking: { _, _, _ in 0 },
                writev: { ctx, fd, iov, iovcnt in
                    guard let ctx else { return -1 }
                    let platform = Unmanaged<PicoVirtualPlatform>.fromOpaque(ctx).takeUnretainedValue()
                    return platform.virtualWritev(fd: fd, iov: iov, iovcnt: iovcnt)
                },
                readv: { ctx, fd, iov, iovcnt in
                    guard let ctx else { return -1 }
                    let platform = Unmanaged<PicoVirtualPlatform>.fromOpaque(ctx).takeUnretainedValue()
                    return platform.virtualReadv(fd: fd, iov: iov, iovcnt: iovcnt)
                },
                platform: .freestanding,
                context: ctx
            )
            backend.owner = self
            return backend
        }

        /// Executes `body` within this virtual platform environment.
        ///
        /// Automatically installs the simulated 1µs clock into `Core.Clock.backend`
        /// and the simulated UART0 into `Core.FS.File.backend`, restoring original backends on exit.
        public func run<R>(_ body: () throws -> R) rethrows -> R {
            let clock = ClockBackend(
                nowNanos: picoVirtualNowHook,
                sleepNanos: picoVirtualSleepHook,
                wallNanos: picoVirtualWallHook,
                minimumResolution: PicoClock.minimumResolution
            )

            return try Self.$activePlatform.withValue(self) {
                try Clock.withBackend(clock) {
                    try FS.File.withBackend(makeIOBackend()) {
                        try body()
                    }
                }
            }
        }
    }

    private func picoVirtualNowHook() -> UInt64 {
        PicoVirtualPlatform.activePlatform?.currentNanos ?? 0
    }

    private func picoVirtualSleepHook(_ nanos: UInt64) {
        PicoVirtualPlatform.activePlatform?.advanceTime(micros: nanos / 1_000)
    }

    private func picoVirtualWallHook() -> Int64 {
        Int64(PicoVirtualPlatform.activePlatform?.currentNanos ?? 0)
    }

#endif
