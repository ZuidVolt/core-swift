#if VirtualIO
    // Sources/CorePico/PicoVirtualPlatform.swift

    #if !Embedded

        public import Core
        import Foundation

        /// In-memory virtual platform simulating a Raspberry Pi Pico (RP2040) SoC on host systems.
        ///
        /// Composes virtual hardware peripherals:
        /// - Dual PL011 UARTs (`uart0` and `uart1`), each with 32-byte FIFO hardware overrun detection.
        /// - 1-microsecond hardware timer resolution with deterministic time advancing (`advanceTime`).
        /// - RP2040 SIO 8-entry inter-core mailbox FIFO.
        /// - 30-pin GPIO directional and state registers.
        /// - Hardware Watchdog with reboot latch and scratch 4 telemetry.
        /// - Scoped execution harness (`run`) binding `Clock.backend` and standard I/O in `FS.File.backend`.
        public final class PicoVirtualPlatform: @unchecked Sendable {
            @TaskLocal
            public static var activePlatform: PicoVirtualPlatform?

            public private(set) var currentMicros: UInt64

            /// RP2040 PL011 UART0 (mapped to Standard I/O).
            public let uart0: VirtualIO.VirtualSerialPort

            /// RP2040 PL011 UART1 (secondary serial interface).
            public let uart1: VirtualIO.VirtualSerialPort

            // GPIO simulation state
            public internal(set) var pinLevels: [UInt32: Bool]
            public internal(set) var pinOutputs: [UInt32: Bool]
            public internal(set) var pinFunctions: [UInt32: UInt32]

            // PWM simulation state
            public struct VirtualPWMSliceState: Sendable, Equatable {
                public var enabled: Bool = false
                public var phaseCorrect: Bool = false
                public var divInt: UInt8 = 1
                public var divFrac: UInt8 = 0
                public var counter: UInt16 = 0
                public var top: UInt16 = 0xFFFF
                public var compareA: UInt16 = 0
                public var compareB: UInt16 = 0

                public init() {}
            }

            public internal(set) var pwmSlices: [UInt32: VirtualPWMSliceState]

            // SIO FIFO simulation state (8-entry FIFO)
            public internal(set) var sioRxQueue: [UInt32]
            public internal(set) var sioTxQueue: [UInt32]
            public var sioLoopback: Bool

            // Watchdog simulation state
            public internal(set) var watchdogTimeoutMicros: UInt32?
            public internal(set) var watchdogFed: Bool
            public internal(set) var watchdogCausedReboot: Bool
            public internal(set) var watchdogBootReason: UInt32

            public static let fifoCapacity: Int = PicoIO.fifoDepth

            public struct PanicEvent: Sendable, Equatable {
                public let message: String?
                public let file: String?
                public let line: UInt32
            }

            public internal(set) var lastPanic: PanicEvent?
            public internal(set) var virtualPendSVCount: Int

            public init(initialMicros: UInt64 = 0) {
                self.currentMicros = initialMicros
                self.uart0 = VirtualIO.VirtualSerialPort(
                    name: "uart0",
                    baudRate: PicoIO.defaultBaudRate,
                    rxCapacity: PicoIO.fifoDepth,
                    txCapacity: 65_536,
                    platform: .freestanding,
                    eofOnEmpty: true
                )
                self.uart1 = VirtualIO.VirtualSerialPort(
                    name: "uart1",
                    baudRate: PicoIO.defaultBaudRate,
                    rxCapacity: PicoIO.fifoDepth,
                    txCapacity: 65_536,
                    platform: .freestanding,
                    eofOnEmpty: true
                )
                self.pinLevels = [:]
                self.pinOutputs = [:]
                self.pinFunctions = [:]
                self.pwmSlices = [:]
                self.sioRxQueue = []
                self.sioTxQueue = []
                self.sioLoopback = false
                self.watchdogTimeoutMicros = nil
                self.watchdogFed = false
                self.watchdogCausedReboot = false
                self.watchdogBootReason = 0
                self.lastPanic = nil
                self.virtualPendSVCount = 0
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

            // MARK: - GPIO Simulation

            public static func setPinDirection(_ pin: UInt32, isOutput: Bool) {
                activePlatform?.pinOutputs[pin] = isOutput
            }

            public static func setPinLevel(_ pin: UInt32, high: Bool) {
                activePlatform?.pinLevels[pin] = high
            }

            public static func getPinLevel(_ pin: UInt32) -> Bool {
                activePlatform?.pinLevels[pin] ?? false
            }

            public static func togglePin(_ pin: UInt32) {
                guard let platform = activePlatform else { return }
                let current = platform.pinLevels[pin] ?? false
                platform.pinLevels[pin] = !current
            }

            public static func setPinFunction(_ pin: UInt32, function: UInt32) {
                activePlatform?.pinFunctions[pin] = function
            }

            public static func getPinFunction(_ pin: UInt32) -> UInt32 {
                activePlatform?.pinFunctions[pin] ?? 0
            }

            // MARK: - PWM Simulation

            public static func setPWMWrap(slice: UInt32, top: UInt16) {
                guard let platform = activePlatform else { return }
                var s = platform.pwmSlices[slice] ?? VirtualPWMSliceState()
                s.top = top
                platform.pwmSlices[slice] = s
            }

            public static func setPWMCompare(slice: UInt32, channelA: UInt16?, channelB: UInt16?) {
                guard let platform = activePlatform else { return }
                var s = platform.pwmSlices[slice] ?? VirtualPWMSliceState()
                if let a = channelA { s.compareA = a }
                if let b = channelB { s.compareB = b }
                platform.pwmSlices[slice] = s
            }

            public static func setPWMDivider(slice: UInt32, int: UInt8, frac: UInt8) {
                guard let platform = activePlatform else { return }
                var s = platform.pwmSlices[slice] ?? VirtualPWMSliceState()
                s.divInt = int
                s.divFrac = frac
                platform.pwmSlices[slice] = s
            }

            public static func setPWMEnabled(slice: UInt32, enabled: Bool) {
                guard let platform = activePlatform else { return }
                var s = platform.pwmSlices[slice] ?? VirtualPWMSliceState()
                s.enabled = enabled
                platform.pwmSlices[slice] = s
            }

            public static func getPWMSlice(_ slice: UInt32) -> VirtualPWMSliceState {
                activePlatform?.pwmSlices[slice] ?? VirtualPWMSliceState()
            }

            // MARK: - SIO FIFO Simulation

            public static var isSIOReadReady: Bool {
                !(activePlatform?.sioRxQueue.isEmpty ?? true)
            }

            public static var isSIOWriteReady: Bool {
                guard let platform = activePlatform else { return false }
                if platform.sioLoopback {
                    return platform.sioRxQueue.count < 8
                }
                return platform.sioTxQueue.count < 8
            }

            public static func pushSIO(_ value: UInt32) {
                guard let platform = activePlatform else { return }
                platform.sioTxQueue.append(value)
                if platform.sioLoopback, platform.sioRxQueue.count < 8 {
                    platform.sioRxQueue.append(value)
                }
            }

            public static func popSIO() -> UInt32? {
                guard let platform = activePlatform, !platform.sioRxQueue.isEmpty else { return nil }
                return platform.sioRxQueue.removeFirst()
            }

            /// Injects a 32-bit value into the simulated SIO receive queue from an external core.
            public func injectSIOInput(_ value: UInt32) {
                if sioRxQueue.count < 8 {
                    sioRxQueue.append(value)
                }
            }

            /// Drains values sent out by the local core into the simulated SIO transmit queue.
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Test-double drain; owned snapshot is the API")
            public func drainSIOOutput() -> [UInt32] {
                let out = sioTxQueue
                sioTxQueue.removeAll(keepingCapacity: true)
                return out
            }

            // MARK: - Watchdog Simulation

            public static func startWatchdog(timeoutMicros: UInt32) {
                activePlatform?.watchdogTimeoutMicros = timeoutMicros
                activePlatform?.watchdogFed = true
            }

            public static func feedWatchdog() {
                activePlatform?.watchdogFed = true
            }

            public func resetWatchdogFed() {
                watchdogFed = false
            }

            public static func triggerWatchdogReboot(reason: UInt32) {
                activePlatform?.watchdogCausedReboot = true
                activePlatform?.watchdogBootReason = reason
            }

            public static var watchdogCausedReboot: Bool {
                activePlatform?.watchdogCausedReboot ?? false
            }

            public static var watchdogBootReason: UInt32 {
                activePlatform?.watchdogBootReason ?? 0
            }

            // MARK: - Panic Simulation

            public static func recordPanic(
                message: UnsafePointer<CChar>?,
                file: UnsafePointer<CChar>?,
                line: UInt32
            ) {
                let msgStr = message.map { String(cString: $0) }
                let fileStr = file.map { String(cString: $0) }
                activePlatform?.lastPanic = PanicEvent(message: msgStr, file: fileStr, line: line)
            }

            // MARK: - Interrupt & PendSV Simulation

            public static func triggerVirtualPendSV() {
                activePlatform?.virtualPendSVCount += 1
            }

            // MARK: - Standard I/O Backend

            public func makeIOBackend() -> IO.Backend {
                uart0.makeBackend(platform: .freestanding)
            }

            /// Executes `body` within this virtual platform environment.
            ///
            /// Automatically installs the simulated 1µs clock into `Core.Clock.backend`
            /// and the simulated UART0 into `Core.FS.File.backend`, restoring original backends on exit.
            public func run<R, E: Error>(_ body: () throws(E) -> R) rethrows -> R {
                let clock = ClockBackend.microseconds(
                    nowTicks: picoVirtualNowHook,
                    sleepTicks: picoVirtualSleepHook,
                    wallTicks: picoVirtualWallHook,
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
            PicoVirtualPlatform.activePlatform?.currentMicros ?? 0
        }

        private func picoVirtualSleepHook(_ micros: UInt64) {
            PicoVirtualPlatform.activePlatform?.advanceTime(micros: micros)
        }

        private func picoVirtualWallHook() -> Int64 {
            Int64(PicoVirtualPlatform.activePlatform?.currentMicros ?? 0)
        }

    #endif

#endif
