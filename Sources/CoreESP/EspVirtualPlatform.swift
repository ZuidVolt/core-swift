// Sources/CoreESP/EspVirtualPlatform.swift
//
// Host-side deterministic virtual ESP32-C6 platform for unit tests and DST.
// Compiled out on Embedded targets (#if !Embedded).

#if !Embedded
    public import Core

    public final class EspVirtualPlatform: @unchecked Sendable {
        public static let pinCount = 32

        public var directions: [EspGPIO.Direction]
        public var pulls: [EspGPIO.Pull]
        public var levels: [EspGPIO.Level]
        public var clockMicros: UInt64
        public var freeHeap: UInt32
        public var consoleOutput: [UInt8]
        public var consoleInput: [UInt8]
        public var watchdogTimeoutMicros: UInt32? = nil
        public var watchdogFeedCount: Int = 0
        public var watchdogBootReason: UInt32 = 0
        #if Net
            public var wifiInitialized: Bool = false
            public var wifiConnectedSSID: String? = nil
            public var wifiAssignedIPv4: UInt32 = 0xC0A8_012A  // 192.168.1.42
            public var wifiSimulatedRSSI: Int8 = -48
            public var wifiFailNextConnect: Bool = false
        #endif
        private var consoleInputOffset: Int
        private var rngCounter: UInt64
        private let rngKey: UInt64

        public init(seed: UInt64 = 0xE593_2C60, freeHeap: UInt32 = 461_728) {
            self.directions = Array(repeating: .input, count: Self.pinCount)
            self.pulls = Array(repeating: .none, count: Self.pinCount)
            self.levels = Array(repeating: .low, count: Self.pinCount)
            self.clockMicros = 0
            self.freeHeap = freeHeap
            self.consoleOutput = []
            self.consoleInput = []
            self.consoleInputOffset = 0
            self.rngCounter = 0
            self.rngKey = Squares.deriveKey(from: seed)
        }

        public var consoleOutputString: String {
            String(decoding: consoleOutput, as: UTF8.self)
        }

        public func feedConsoleInput(_ text: String) {
            consoleInput.append(contentsOf: text.utf8)
        }

        public func makeHooks() -> EspPlatform.Hooks {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            var hooks = EspPlatform.Hooks(
                gpioConfig: { rawCtx, pin, dir, pull in
                    // swiftlint:disable:next prefer_self_in_static_references
                    guard let rawCtx, Int(pin) < EspVirtualPlatform.pinCount,
                        let d = EspGPIO.Direction(rawValue: dir),
                        let p = EspGPIO.Pull(rawValue: pull)
                    else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    plat.directions[Int(pin)] = d
                    plat.pulls[Int(pin)] = p
                    return 0
                },
                gpioRead: { rawCtx, pin in
                    // swiftlint:disable:next prefer_self_in_static_references
                    guard let rawCtx, Int(pin) < EspVirtualPlatform.pinCount else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    return Int32(plat.levels[Int(pin)].rawValue)
                },
                gpioWrite: { rawCtx, pin, level in
                    // swiftlint:disable:next prefer_self_in_static_references
                    guard let rawCtx, Int(pin) < EspVirtualPlatform.pinCount,
                        let l = EspGPIO.Level(rawValue: level)
                    else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    plat.levels[Int(pin)] = l
                    return 0
                },
                clockMicros: { rawCtx in
                    guard let rawCtx else { return 0 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    return plat.clockMicros
                },
                delayMicros: { rawCtx, us in
                    guard let rawCtx else { return }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    plat.clockMicros &+= us
                },
                fillRandom: { rawCtx, buf, len in
                    guard let rawCtx, let buf, len >= 0 else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    let dst = buf.assumingMemoryBound(to: UInt8.self)
                    var offset = 0
                    while offset < len {
                        var word = Squares.hash64(counter: plat.rngCounter, key: plat.rngKey)
                        plat.rngCounter &+= 1
                        let chunk = min(8, len - offset)
                        for i in 0..<chunk {
                            dst[offset + i] = UInt8(truncatingIfNeeded: word)
                            word >>= 8
                        }
                        offset += chunk
                    }
                    return 0
                },
                freeHeapBytes: { rawCtx in
                    guard let rawCtx else { return 0 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    return plat.freeHeap
                },
                consoleWrite: { rawCtx, buf, count in
                    guard let rawCtx, let buf, count >= 0 else { return -1 }
                    if count == 0 { return 0 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    let src = buf.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<count {
                        plat.consoleOutput.append(src[i])
                    }
                    return count
                },
                consoleRead: { rawCtx, buf, count in
                    guard let rawCtx, let buf, count >= 0 else { return -1 }
                    if count == 0 { return 0 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    let available = plat.consoleInput.count - plat.consoleInputOffset
                    if available <= 0 { return 0 }
                    let toCopy = min(count, available)
                    let dst = buf.assumingMemoryBound(to: UInt8.self)
                    for i in 0..<toCopy {
                        dst[i] = plat.consoleInput[plat.consoleInputOffset + i]
                    }
                    plat.consoleInputOffset += toCopy
                    return toCopy
                },
                context: ctx
            )
            hooks.watchdogStart = { rawCtx, timeoutUs in
                guard let rawCtx else { return }
                let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                plat.watchdogTimeoutMicros = timeoutUs
            }
            hooks.watchdogFeed = { rawCtx in
                guard let rawCtx else { return }
                let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                plat.watchdogFeedCount += 1
            }
            hooks.watchdogReboot = { rawCtx, reason in
                guard let rawCtx else { return }
                let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                plat.watchdogBootReason = reason
            }
            hooks.watchdogBootReason = { rawCtx in
                guard let rawCtx else { return 0 }
                let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                return plat.watchdogBootReason
            }
            #if Net
                hooks.wifiInit = { rawCtx in
                    guard let rawCtx else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    plat.wifiInitialized = true
                    return 0
                }
                hooks.wifiConnect = { rawCtx, ssidPtr, ssidLen, _, _ in
                    guard let rawCtx, let ssidPtr, ssidLen > 0 else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    guard plat.wifiInitialized else { return -2 }
                    if plat.wifiFailNextConnect {
                        plat.wifiFailNextConnect = false
                        return -3
                    }
                    let bytes = UnsafeBufferPointer(start: ssidPtr, count: ssidLen)
                    plat.wifiConnectedSSID = String(decoding: bytes, as: UTF8.self)
                    return 0
                }
                hooks.wifiDisconnect = { rawCtx in
                    guard let rawCtx else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    plat.wifiConnectedSSID = nil
                    return 0
                }
                hooks.wifiStatus = { rawCtx, outIPv4, outRSSI in
                    guard let rawCtx else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    guard plat.wifiConnectedSSID != nil else { return 0 }
                    outIPv4?.pointee = plat.wifiAssignedIPv4
                    outRSSI?.pointee = plat.wifiSimulatedRSSI
                    return 2
                }
            #endif
            return hooks
        }

        /// Runs `body` with this virtual platform scoped via `@TaskLocal` across
        /// `EspPlatform`, `Entropy.Backend`, and `IO.Backend` (safe for parallel tests).
        @diagnose(UntypedThrows, as: ignored, reason: "TaskLocal.withValue is untyped rethrows; host test double only")
        public func withInstalled<R>(_ body: () throws -> R) rethrows -> R {
            let hooks = makeHooks()
            let entropy = Entropy.Backend(
                fill: { _, ptr, len in
                    let h = EspPlatform.current
                    return h.fillRandom(h.context, ptr, len)
                },
                context: nil
            )
            let ioBackend = IO.Backend.defaultBackend.with {
                $0.readHook = { _, fd, buf, count in
                    guard fd == 0 else { return -1 }
                    let h = EspPlatform.current
                    return h.consoleRead(h.context, buf, count)
                }
                $0.writeHook = { _, fd, buf, count in
                    guard fd == 1 || fd == 2 else { return -1 }
                    let h = EspPlatform.current
                    return h.consoleWrite(h.context, buf, count)
                }
            }
            return try EspPlatform.$localHooks.withValue(hooks) {
                try Entropy.Backend.with(entropy) {
                    try IO.Backend.with(ioBackend, body)
                }
            }
        }

        /// Runs `body` with this virtual platform and a caller-provided `IO.Backend`
        /// (such as `VirtualIO().makeBackend()` for full-stack network/filesystem DST)
        /// scoped together via `@TaskLocal` alongside `Entropy.Backend`.
        @diagnose(UntypedThrows, as: ignored, reason: "TaskLocal.withValue is untyped rethrows; host test double only")
        public func withInstalled<R>(
            io ioBackend: IO.Backend,
            _ body: () throws -> R
        ) rethrows -> R {
            let hooks = makeHooks()
            let entropy = Entropy.Backend(
                fill: { _, ptr, len in
                    let h = EspPlatform.current
                    return h.fillRandom(h.context, ptr, len)
                },
                context: nil
            )
            return try EspPlatform.$localHooks.withValue(hooks) {
                try Entropy.Backend.with(entropy) {
                    try IO.Backend.with(ioBackend, body)
                }
            }
        }
    }
#endif
