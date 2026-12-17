// Sources/CoreESP/ADC.swift
//
// Zero-allocation, move-only (`~Copyable`) one-shot ADC primitive with
// calibrated millivolt reads and host-side `VirtualADC` simulation.

public enum ADCAttenuation: UInt8, Sendable, BitwiseCopyable {
    case db0 = 0
    case db2_5 = 1
    case db6 = 2
    case db12 = 3
}

public enum ADCError: Error, Sendable, Equatable {
    case unconfigured
    case invalidChannel
    case readFailed(Int32)

    @inlinable
    internal static func fromCode(_ code: Int32) -> Self {
        switch code {
        case -1: .unconfigured
        case -2: .invalidChannel
        default: .readFailed(code)
        }
    }
}

public enum ADC {
    public typealias ConfigureHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ unit: UInt8, _ channel: UInt8, _ atten: UInt8) -> Int32
    public typealias ReadHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ unit: UInt8, _ channel: UInt8, _ outValue: UnsafeMutablePointer<Int32>?) -> Int32

    public struct Hooks: @unchecked Sendable {
        public var context: UnsafeMutableRawPointer?
        public var configure: ConfigureHook?
        public var readRaw: ReadHook?
        public var readMillivolts: ReadHook?

        public init(
            context: UnsafeMutableRawPointer? = nil,
            configure: ConfigureHook? = nil,
            readRaw: ReadHook? = nil,
            readMillivolts: ReadHook? = nil
        ) {
            self.context = context
            self.configure = configure
            self.readRaw = readRaw
            self.readMillivolts = readMillivolts
        }
    }

    public static nonisolated(unsafe) var globalHooks = Hooks()

    #if !Embedded
    @TaskLocal public static var localHooks: Hooks?
    #endif

    @inlinable
    public static var currentHooks: Hooks {
        #if !Embedded
        return localHooks ?? globalHooks
        #else
        return globalHooks
        #endif
    }

    /// Move-only (`~Copyable`) one-shot ADC channel handle.
    public struct Channel: ~Copyable {
        public let unit: UInt8
        public let channel: UInt8

        public init(unit: UInt8 = 0, channel: UInt8, attenuation: ADCAttenuation = .db12) throws(ADCError) {
            let h = ADC.currentHooks
            guard let fn = h.configure else { throw .unconfigured }
            let rc = fn(h.context, unit, channel, attenuation.rawValue)
            if rc != 0 { throw ADCError.fromCode(rc) }
            self.unit = unit
            self.channel = channel
        }

        public func readRaw() throws(ADCError) -> Int32 {
            let h = ADC.currentHooks
            guard let fn = h.readRaw else { throw .unconfigured }
            var val: Int32 = 0
            let rc = fn(h.context, unit, channel, &val)
            if rc != 0 { throw ADCError.fromCode(rc) }
            return val
        }

        public func readMillivolts() throws(ADCError) -> Int32 {
            let h = ADC.currentHooks
            guard let fn = h.readMillivolts else { throw .unconfigured }
            var mv: Int32 = 0
            let rc = fn(h.context, unit, channel, &mv)
            if rc != 0 { throw ADCError.fromCode(rc) }
            return mv
        }
    }
}

#if !Embedded
extension ADC {
    /// Host-side deterministic virtual ADC for unit & DST testing.
    public final class VirtualADC: @unchecked Sendable {
        public var rawValues: [UInt8: Int32] = [:]
        public var millivolts: [UInt8: Int32] = [:]

        public init() {}

        public func set(channel: UInt8, raw: Int32, millivolts mv: Int32) {
            rawValues[channel] = raw
            millivolts[channel] = mv
        }

        public func makeHooks() -> Hooks {
            let raw = Unmanaged.passUnretained(self).toOpaque()
            return Hooks(
                context: raw,
                configure: { _, _, _, _ in 0 },
                readRaw: { ctx, _, ch, out in
                    guard let ctx, let out else { return -1 }
                    let adc = Unmanaged<VirtualADC>.fromOpaque(ctx).takeUnretainedValue()
                    out.pointee = adc.rawValues[ch] ?? 0
                    return 0
                },
                readMillivolts: { ctx, _, ch, out in
                    guard let ctx, let out else { return -1 }
                    let adc = Unmanaged<VirtualADC>.fromOpaque(ctx).takeUnretainedValue()
                    out.pointee = adc.millivolts[ch] ?? 0
                    return 0
                }
            )
        }

        @diagnose(UntypedThrows, as: ignored, reason: "TaskLocal.withValue is untyped rethrows; host test double only")
        public func withInstalled<R>(_ body: () throws -> R) rethrows -> R {
            try ADC.$localHooks.withValue(makeHooks(), operation: body)
        }
    }
}
#endif
