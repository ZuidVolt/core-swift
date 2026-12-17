// Sources/CoreESP/EspPlatform.swift
//
// Pure C11 hook table decoupling CoreESP from ESP-IDF headers.
// On real ESP32-C6 hardware, a thin C shim (Firmware/esp32c6/main/core_esp_shim.c)
// populates these hooks using ESP-IDF APIs (driver/gpio.h, esp_timer.h,
// esp_random.h, FreeRTOS). On host tests, EspVirtualPlatform installs
// deterministic in-memory hooks.

import Core

public enum EspPlatform {
    public typealias GpioConfigHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt32,  // pin
            UInt8,  // direction (0=in, 1=out, 2=inout)
            UInt8  // pull (0=none, 1=up, 2=down)
        ) -> Int32

    public typealias GpioReadHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt32  // pin
        ) -> Int32

    public typealias GpioWriteHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt32,  // pin
            UInt8  // level (0=low, 1=high)
        ) -> Int32

    public typealias ClockMicrosHook =
        @convention(c) (
            UnsafeMutableRawPointer?
        ) -> UInt64

    public typealias DelayMicrosHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt64
        ) -> Void

    public typealias FillRandomHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UnsafeMutableRawPointer?,
            Int
        ) -> Int32

    public typealias FreeHeapHook =
        @convention(c) (
            UnsafeMutableRawPointer?
        ) -> UInt32

    public typealias ConsoleWriteHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UnsafeRawPointer?,
            Int
        ) -> Int

    public typealias ConsoleReadHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UnsafeMutableRawPointer?,
            Int
        ) -> Int

    public typealias WatchdogStartHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt32
        ) -> Void

    public typealias WatchdogFeedHook =
        @convention(c) (
            UnsafeMutableRawPointer?
        ) -> Void

    public typealias WatchdogRebootHook =
        @convention(c) (
            UnsafeMutableRawPointer?,
            UInt32
        ) -> Void

    public typealias WatchdogBootReasonHook =
        @convention(c) (
            UnsafeMutableRawPointer?
        ) -> UInt32

    #if Net
        public typealias WifiInitHook =
            @convention(c) (
                UnsafeMutableRawPointer?
            ) -> Int32

        public typealias WifiConnectHook =
            @convention(c) (
                UnsafeMutableRawPointer?,
                UnsafePointer<UInt8>?,
                Int,
                UnsafePointer<UInt8>?,
                Int
            ) -> Int32

        public typealias WifiDisconnectHook =
            @convention(c) (
                UnsafeMutableRawPointer?
            ) -> Int32

        public typealias WifiStatusHook =
            @convention(c) (
                UnsafeMutableRawPointer?,
                UnsafeMutablePointer<UInt32>?,
                UnsafeMutablePointer<Int8>?
            ) -> Int32
    #endif

    public struct Hooks: Copyable, @unchecked Sendable {
        public var gpioConfig: GpioConfigHook
        public var gpioRead: GpioReadHook
        public var gpioWrite: GpioWriteHook
        public var clockMicros: ClockMicrosHook
        public var delayMicros: DelayMicrosHook
        public var fillRandom: FillRandomHook
        public var freeHeapBytes: FreeHeapHook
        public var consoleWrite: ConsoleWriteHook
        public var consoleRead: ConsoleReadHook
        public var watchdogStart: WatchdogStartHook
        public var watchdogFeed: WatchdogFeedHook
        public var watchdogReboot: WatchdogRebootHook
        public var watchdogBootReason: WatchdogBootReasonHook
        #if Net
            public var wifiInit: WifiInitHook
            public var wifiConnect: WifiConnectHook
            public var wifiDisconnect: WifiDisconnectHook
            public var wifiStatus: WifiStatusHook
        #endif
        public var context: UnsafeMutableRawPointer?

        public init(
            gpioConfig: GpioConfigHook? = nil,
            gpioRead: GpioReadHook? = nil,
            gpioWrite: GpioWriteHook? = nil,
            clockMicros: ClockMicrosHook? = nil,
            delayMicros: DelayMicrosHook? = nil,
            fillRandom: FillRandomHook? = nil,
            freeHeapBytes: FreeHeapHook? = nil,
            consoleWrite: ConsoleWriteHook? = nil,
            consoleRead: ConsoleReadHook? = nil,
            context: UnsafeMutableRawPointer? = nil
        ) {
            self.gpioConfig = gpioConfig ?? { _, _, _, _ in -1 }
            self.gpioRead = gpioRead ?? { _, _ in -1 }
            self.gpioWrite = gpioWrite ?? { _, _, _ in -1 }
            self.clockMicros = clockMicros ?? { _ in 0 }
            self.delayMicros = delayMicros ?? { _, _ in }
            self.fillRandom = fillRandom ?? { _, _, _ in -1 }
            self.freeHeapBytes = freeHeapBytes ?? { _ in 0 }
            self.consoleWrite = consoleWrite ?? { _, _, _ in -1 }
            self.consoleRead = consoleRead ?? { _, _, _ in -1 }
            self.watchdogStart = { _, _ in }
            self.watchdogFeed = { _ in }
            self.watchdogReboot = { _, _ in }
            self.watchdogBootReason = { _ in 0 }
            #if Net
                self.wifiInit = { _ in -1 }
                self.wifiConnect = { _, _, _, _, _ in -1 }
                self.wifiDisconnect = { _ in -1 }
                self.wifiStatus = { _, _, _ in -1 }
            #endif
            self.context = context
        }

        @inlinable
        public func with<E: Swift.Error>(
            _ configure: (inout Self) throws(E) -> Void
        ) throws(E) -> Self {
            var copy = self
            try configure(&copy)
            return copy
        }
    }

    public nonisolated(unsafe) static var defaultHooks = Hooks()

    #if !Embedded
        @TaskLocal
        public static var localHooks: Hooks?

        public static var current: Hooks {
            get { localHooks ?? defaultHooks }
            set { defaultHooks = newValue }
        }
    #else
        public static var current: Hooks {
            get { defaultHooks }
            set { defaultHooks = newValue }
        }
    #endif

    // MARK: - Unconfigured stubs

    public static func unconfiguredGpioConfig(
        _: UnsafeMutableRawPointer?, _: UInt32, _: UInt8, _: UInt8
    ) -> Int32 { -1 }

    public static func unconfiguredGpioRead(
        _: UnsafeMutableRawPointer?, _: UInt32
    ) -> Int32 { -1 }

    public static func unconfiguredGpioWrite(
        _: UnsafeMutableRawPointer?, _: UInt32, _: UInt8
    ) -> Int32 { -1 }

    public static func unconfiguredClockMicros(
        _: UnsafeMutableRawPointer?
    ) -> UInt64 { 0 }

    public static func unconfiguredDelayMicros(
        _: UnsafeMutableRawPointer?, _: UInt64
    ) {}

    public static func unconfiguredFillRandom(
        _: UnsafeMutableRawPointer?, _: UnsafeMutableRawPointer?, _: Int
    ) -> Int32 { -1 }

    public static func unconfiguredFreeHeap(
        _: UnsafeMutableRawPointer?
    ) -> UInt32 { 0 }
}
