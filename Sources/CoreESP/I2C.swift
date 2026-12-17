// Sources/CoreESP/I2C.swift
//
// Zero-allocation, move-only (`~Copyable`) I2C master primitive with typed
// 7-bit addresses, typed errors, and host-side `VirtualBus` simulation.

public import Core

/// Validated 7-bit I2C device address (`0x00...0x7F`).
public struct I2CAddress: Sendable, BitwiseCopyable, Equatable, Hashable {
    public let rawValue: UInt8

    @inlinable
    public init?(_ address: UInt8) {
        guard address <= 0x7F else { return nil }
        self.rawValue = address
    }

    @inlinable
    public init(unchecked address: UInt8) {
        self.rawValue = address & 0x7F
    }
}

public enum I2CError: Error, Sendable, Equatable {
    case unconfigured
    case invalidConfig
    case nack
    case timeout
    case busBusy
    case ioFailed(Int32)

    @inlinable
    internal static func fromCode(_ code: Int32) -> Self {
        switch code {
        case -1: .unconfigured
        case -2: .invalidConfig
        case -3: .nack
        case -4: .timeout
        case -5: .busBusy
        default: .ioFailed(code)
        }
    }
}

public enum I2C {
    public typealias ConfigureHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ port: UInt8, _ sda: UInt32, _ scl: UInt32, _ hz: UInt32) -> Int32
    public typealias WriteHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ port: UInt8, _ addr: UInt8, _ tx: UnsafePointer<UInt8>?, _ txLen: Int) -> Int32
    public typealias ReadHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ port: UInt8, _ addr: UInt8, _ rx: UnsafeMutablePointer<UInt8>?, _ rxLen: Int) -> Int32
    public typealias WriteReadHook =
        @convention(c) (
            _ ctx: UnsafeMutableRawPointer?,
            _ port: UInt8,
            _ addr: UInt8,
            _ tx: UnsafePointer<UInt8>?,
            _ txLen: Int,
            _ rx: UnsafeMutablePointer<UInt8>?,
            _ rxLen: Int
        ) -> Int32
    public typealias ProbeHook =
        @convention(c) (_ ctx: UnsafeMutableRawPointer?, _ port: UInt8, _ addr: UInt8) -> Int32

    public struct Hooks: @unchecked Sendable {
        public var context: UnsafeMutableRawPointer?
        public var configure: ConfigureHook?
        public var write: WriteHook?
        public var read: ReadHook?
        public var writeRead: WriteReadHook?
        public var probe: ProbeHook?

        public init(
            context: UnsafeMutableRawPointer? = nil,
            configure: ConfigureHook? = nil,
            write: WriteHook? = nil,
            read: ReadHook? = nil,
            writeRead: WriteReadHook? = nil,
            probe: ProbeHook? = nil
        ) {
            self.context = context
            self.configure = configure
            self.write = write
            self.read = read
            self.writeRead = writeRead
            self.probe = probe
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

    /// Move-only (`~Copyable`) I2C master bus handle.
    public struct Bus: ~Copyable {
        public let port: UInt8

        public init(port: UInt8 = 0, sda: UInt32, scl: UInt32, frequencyHz: UInt32 = 400_000) throws(I2CError) {
            let h = I2C.currentHooks
            guard let fn = h.configure else { throw .unconfigured }
            let rc = fn(h.context, port, sda, scl, frequencyHz)
            if rc != 0 { throw I2CError.fromCode(rc) }
            self.port = port
        }

        public func write(to address: I2CAddress, bytes: ByteSpan) throws(I2CError) {
            let h = I2C.currentHooks
            guard let fn = h.write else { throw .unconfigured }
            var rc: Int32 = 0
            bytes.withUnsafeBufferPointer { buf in
                rc = fn(h.context, port, address.rawValue, buf.baseAddress, buf.count)
            }
            if rc != 0 { throw I2CError.fromCode(rc) }
        }

        public func read(from address: I2CAddress, into buffer: inout MutableByteSpan) throws(I2CError) {
            let h = I2C.currentHooks
            guard let fn = h.read else { throw .unconfigured }
            var rc: Int32 = 0
            buffer.withUnsafeMutableBufferPointer { dst in
                rc = fn(h.context, port, address.rawValue, dst.baseAddress, dst.count)
            }
            if rc != 0 { throw I2CError.fromCode(rc) }
        }

        public func writeRead(
            address: I2CAddress,
            tx: ByteSpan,
            rx: inout MutableByteSpan
        ) throws(I2CError) {
            let h = I2C.currentHooks
            guard let fn = h.writeRead else { throw .unconfigured }
            var rc: Int32 = 0
            tx.withUnsafeBufferPointer { txBuf in
                rx.withUnsafeMutableBufferPointer { rxBuf in
                    rc = fn(
                        h.context,
                        port,
                        address.rawValue,
                        txBuf.baseAddress,
                        txBuf.count,
                        rxBuf.baseAddress,
                        rxBuf.count
                    )
                }
            }
            if rc != 0 { throw I2CError.fromCode(rc) }
        }

        public func probe(_ address: I2CAddress) -> Bool {
            let h = I2C.currentHooks
            guard let fn = h.probe else { return false }
            return fn(h.context, port, address.rawValue) == 0
        }

        /// Scans standard 7-bit addresses (`0x08...0x77`) and writes responding
        /// addresses into `outAddresses`, returning the number found.
        public func scan(into outAddresses: inout MutableByteSpan) -> Int {
            var count = 0
            let limit = outAddresses.count
            for raw: UInt8 in 0x08...0x77 {
                guard count < limit else { break }
                if probe(I2CAddress(unchecked: raw)) {
                    outAddresses[count] = raw
                    count += 1
                }
            }
            return count
        }
    }
}

#if !Embedded
extension I2C {
    /// Host-side deterministic virtual I2C bus for unit & DST testing.
    public final class VirtualBus: @unchecked Sendable {
        public var devices: [UInt8: [UInt8]] = [:]
        public var lastWritten: [UInt8: [UInt8]] = [:]

        public init() {}

        public func registerDevice(address: UInt8, response: [UInt8]) {
            devices[address] = response
        }

        public func makeHooks() -> Hooks {
            let raw = Unmanaged.passUnretained(self).toOpaque()
            return Hooks(
                context: raw,
                configure: { _, _, _, _, _ in 0 },
                write: { ctx, _, addr, tx, txLen in
                    guard let ctx else { return -1 }
                    let bus = Unmanaged<VirtualBus>.fromOpaque(ctx).takeUnretainedValue()
                    guard bus.devices[addr] != nil else { return -3 }
                    if let tx, txLen > 0 {
                        bus.lastWritten[addr] = Array(UnsafeBufferPointer(start: tx, count: txLen))
                    }
                    return 0
                },
                read: { ctx, _, addr, rx, rxLen in
                    guard let ctx else { return -1 }
                    let bus = Unmanaged<VirtualBus>.fromOpaque(ctx).takeUnretainedValue()
                    guard let resp = bus.devices[addr] else { return -3 }
                    if let rx, rxLen > 0 {
                        for i in 0..<min(rxLen, resp.count) { rx[i] = resp[i] }
                    }
                    return 0
                },
                writeRead: { ctx, _, addr, tx, txLen, rx, rxLen in
                    guard let ctx else { return -1 }
                    let bus = Unmanaged<VirtualBus>.fromOpaque(ctx).takeUnretainedValue()
                    guard let resp = bus.devices[addr] else { return -3 }
                    if let tx, txLen > 0 {
                        bus.lastWritten[addr] = Array(UnsafeBufferPointer(start: tx, count: txLen))
                    }
                    if let rx, rxLen > 0 {
                        for i in 0..<min(rxLen, resp.count) { rx[i] = resp[i] }
                    }
                    return 0
                },
                probe: { ctx, _, addr in
                    guard let ctx else { return -1 }
                    let bus = Unmanaged<VirtualBus>.fromOpaque(ctx).takeUnretainedValue()
                    return bus.devices[addr] != nil ? 0 : -3
                }
            )
        }

        @diagnose(UntypedThrows, as: ignored, reason: "TaskLocal.withValue is untyped rethrows; host test double only")
        public func withInstalled<R>(_ body: () throws -> R) rethrows -> R {
            try I2C.$localHooks.withValue(makeHooks(), operation: body)
        }
    }
}
#endif
