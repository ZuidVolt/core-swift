import Core
import CoreESP
import Testing

@Suite("CoreESP Foundation")
struct CoreESPTests {
    @Test("GPIO configure, write, read, and toggle on EspVirtualPlatform")
    func gpioRoundtrip() throws {
        let virtual = EspVirtualPlatform()
        try virtual.withInstalled {
            let led = CoreESP.XiaoESP32C6.userLED
            try led.configure(direction: .output, pull: .none)
            #expect(virtual.directions[15] == .output)

            try led.setHigh()
            #expect(try led.isHigh() == true)
            #expect(try led.read() == .high)

            try led.toggle()
            #expect(try led.isHigh() == false)
            #expect(try led.read() == .low)

            try led.setLow()
            #expect(try led.read() == .low)
        }
    }

    @Test("EspClock advances deterministically on sleep")
    func clockAdvances() {
        let virtual = EspVirtualPlatform()
        virtual.withInstalled {
            #expect(EspClock.nowMicros() == 0)
            EspClock.sleep(.milliseconds(250))
            #expect(EspClock.nowMicros() == 250_000)
            #expect(EspClock.uptime() == .milliseconds(250))
        }
    }

    @Test("EspEntropy wires deterministic virtual RNG into Core UUID.v4")
    func entropyAndUUID() throws {
        let v1 = EspVirtualPlatform(seed: 12345)
        let v2 = EspVirtualPlatform(seed: 12345)

        let u1 = try v1.withInstalled { try UUID.v4() }
        let u2 = try v2.withInstalled { try UUID.v4() }
        #expect(u1 == u2)
        #expect(v1.freeHeap == 461_728)
    }

    @Test("XiaoESP32C6 RF antenna switch configures GPIO3 and GPIO14")
    func rfAntennaSwitch() throws {
        let virtual = EspVirtualPlatform()
        try virtual.withInstalled {
            try CoreESP.XiaoESP32C6.selectAntenna(.externalUFL)
            #expect(virtual.directions[3] == .output)
            #expect(virtual.levels[3] == .low)
            #expect(virtual.directions[14] == .output)
            #expect(virtual.levels[14] == .high)

            try CoreESP.XiaoESP32C6.selectAntenna(.internalCeramic)
            #expect(virtual.levels[14] == .low)
        }
    }

    @Test("CoreESP.installStandardIO routes IO.Backend fd 0/1 through EspVirtualPlatform")
    func standardIORoundtrip() {
        let virtual = EspVirtualPlatform()
        virtual.feedConsoleInput("ping")
        virtual.withInstalled {
            let msg = "hello esp"
            let written = msg.utf8.withContiguousStorageIfAvailable { buf in
                IO.Backend.current.write(1, buf.baseAddress, buf.count)
            }
            #expect(written == 9)
            #expect(virtual.consoleOutputString == "hello esp")

            var rx = [UInt8](repeating: 0, count: 8)
            let n = rx.withUnsafeMutableBytes { raw in
                IO.Backend.current.read(0, raw.baseAddress, raw.count)
            }
            #expect(n == 4)
            #expect(String(decoding: rx[0..<4], as: UTF8.self) == "ping")
        }
    }

    #if Net
        @Test("EspWiFi connect, status, failure injection, and disconnect on EspVirtualPlatform")
        func wifiLifecycleOnVirtualPlatform() throws {
            let virtual = EspVirtualPlatform()
            try virtual.withInstalled {
                try EspWiFi.initialize()
                #expect(try EspWiFi.status() == .disconnected)

                let ssid = InlineString<32>("HomeThreadNet")
                let pass = InlineString<64>("super-secret-passphrase")
                let creds = EspWiFi.Credentials(ssid: ssid, password: pass)

                // Fault injection: simulate connection failure
                virtual.wifiFailNextConnect = true
                #expect(throws: EspWiFi.Error.platformFailure(-3)) {
                    try EspWiFi.connect(creds)
                }
                #expect(try EspWiFi.status() == .disconnected)

                // Normal connect
                try EspWiFi.connect(creds)
                #expect(virtual.wifiConnectedSSID == "HomeThreadNet")
                #expect(try EspWiFi.status() == .connected(ip: .v4(192, 168, 1, 42), rssi: -48))

                // Disconnect
                try EspWiFi.disconnect()
                #expect(try EspWiFi.status() == .disconnected)
            }
        }
    #endif

    @Test("EspWatchdog start, feed, reboot, and bootReason on EspVirtualPlatform")
    func watchdogLifecycle() {
        let virtual = EspVirtualPlatform()
        virtual.withInstalled {
            let wdt = EspWatchdog()
            let initialCaused = wdt.causedReboot
            #expect(!initialCaused)
            wdt.start(timeout: .seconds(5))
            #expect(virtual.watchdogTimeoutMicros == 5_000_000)

            wdt.feed()
            wdt.feed()
            #expect(virtual.watchdogFeedCount == 2)

            wdt.reboot(reason: 0xCAFE)
            let afterReboot = wdt.causedReboot
            #expect(afterReboot)
            #expect(EspWatchdog.bootReason == 0xCAFE)
        }
    }
}
