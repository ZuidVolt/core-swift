// Sources/CoreESP/EspVirtualPlatform.swift
//
// Host-side deterministic virtual ESP32-C6 platform for unit tests and DST.
// Compiled out on Embedded targets (#if !Embedded).

#if !Embedded
    import Core

    public final class EspVirtualPlatform: @unchecked Sendable {
        public static let pinCount = 32

        public var directions: [EspGPIO.Direction]
        public var pulls: [EspGPIO.Pull]
        public var levels: [EspGPIO.Level]
        public var clockMicros: UInt64
        public var freeHeap: UInt32
        private var rngCounter: UInt64
        private let rngKey: UInt64

        public init(seed: UInt64 = 0xE593_2C60, freeHeap: UInt32 = 461_728) {
            self.directions = Array(repeating: .input, count: Self.pinCount)
            self.pulls = Array(repeating: .none, count: Self.pinCount)
            self.levels = Array(repeating: .low, count: Self.pinCount)
            self.clockMicros = 0
            self.freeHeap = freeHeap
            self.rngCounter = 0
            self.rngKey = Squares.deriveKey(from: seed)
        }

        public func makeHooks() -> EspPlatform.Hooks {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            return EspPlatform.Hooks(
                gpioConfig: { rawCtx, pin, dir, pull in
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
                    guard let rawCtx, Int(pin) < EspVirtualPlatform.pinCount else { return -1 }
                    let plat = Unmanaged<EspVirtualPlatform>.fromOpaque(rawCtx).takeUnretainedValue()
                    return Int32(plat.levels[Int(pin)].rawValue)
                },
                gpioWrite: { rawCtx, pin, level in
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
                context: ctx
            )
        }

        /// Runs `body` with this virtual platform installed on `EspPlatform.current`
        /// and `Entropy.Backend.defaultBackend`, restoring previous state on exit.
        public func withInstalled<R, E: Swift.Error>(_ body: () throws(E) -> R) throws(E) -> R {
            let prevPlatform = EspPlatform.current
            let prevEntropy = Entropy.Backend.defaultBackend
            let prevClock = Clock.backend
            CoreESP.initialize(with: makeHooks())
            defer {
                EspPlatform.current = prevPlatform
                Entropy.Backend.defaultBackend = prevEntropy
                Clock.backend = prevClock
            }
            return try body()
        }
    }
#endif
