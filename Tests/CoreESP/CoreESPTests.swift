import Core
import CoreESP
import Testing

@Suite("CoreESP Foundation")
struct CoreESPTests {
    @Test("GPIO configure, write, read, and toggle on VirtualPlatform")
    func gpioRoundtrip() throws {
        let virtual = VirtualPlatform()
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

    @Test("CoreESP::Clock advances deterministically on sleep")
    func clockAdvances() {
        let virtual = VirtualPlatform()
        virtual.withInstalled {
            #expect(CoreESP::Clock.nowMicros() == 0)
            CoreESP::Clock.sleep(.milliseconds(250))
            #expect(CoreESP::Clock.nowMicros() == 250_000)
            #expect(CoreESP::Clock.uptime() == .milliseconds(250))
        }
    }

    @Test("CoreESP::Entropy wires deterministic virtual RNG into Core UUID.v4")
    func entropyAndUUID() throws {
        let v1 = VirtualPlatform(seed: 12345)
        let v2 = VirtualPlatform(seed: 12345)

        let u1 = try v1.withInstalled { try UUID.v4() }
        let u2 = try v2.withInstalled { try UUID.v4() }
        #expect(u1 == u2)
        #expect(v1.freeHeap == 461_728)
    }

    @Test("XiaoESP32C6 RF antenna switch configures GPIO3 and GPIO14")
    func rfAntennaSwitch() throws {
        let virtual = VirtualPlatform()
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

    @Test("CoreESP.installStandardIO routes IO.Backend fd 0/1 through VirtualPlatform")
    func standardIORoundtrip() {
        let virtual = VirtualPlatform()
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
        @Test("WiFi connect, status, failure injection, and disconnect on VirtualPlatform")
        func wifiLifecycleOnVirtualPlatform() throws {
            let virtual = VirtualPlatform()
            try virtual.withInstalled {
                try WiFi.initialize()
                #expect(try WiFi.status() == .disconnected)

                let ssid = InlineString<32>("HomeThreadNet")
                let pass = InlineString<64>("super-secret-passphrase")
                let creds = WiFi.Credentials(ssid: ssid, password: pass)

                // Fault injection: simulate connection failure
                virtual.wifiFailNextConnect = true
                #expect(throws: WiFi.Error.platformFailure(-3)) {
                    try WiFi.connect(creds)
                }
                #expect(try WiFi.status() == .disconnected)

                // Normal connect
                try WiFi.connect(creds)
                #expect(virtual.wifiConnectedSSID == "HomeThreadNet")
                #expect(try WiFi.status() == .connected(ip: .v4(192, 168, 1, 42), rssi: -48))

                // Disconnect
                try WiFi.disconnect()
                #expect(try WiFi.status() == .disconnected)
            }
        }
    #endif

    @Test("Watchdog start, feed, reboot, and bootReason on VirtualPlatform")
    func watchdogLifecycle() {
        let virtual = VirtualPlatform()
        virtual.withInstalled {
            let wdt = Watchdog()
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
            #expect(Watchdog.bootReason == 0xCAFE)
        }
    }

    @Test("I2C.Bus writeRead, probe, and scan on I2C.VirtualBus")
    func i2cVirtualBusOperations() throws {
        let vbus = I2C.VirtualBus()
        vbus.registerDevice(address: 0x3C, response: [0xDE, 0xAD])
        vbus.registerDevice(address: 0x76, response: [0x60])

        try vbus.withInstalled {
            let bus = try I2C.Bus(port: 0, sda: 22, scl: 23, frequencyHz: 400_000)
            let oled = try #require(I2CAddress(0x3C))
            let foundOled = bus.probe(oled)
            let foundMissing = bus.probe(I2CAddress(unchecked: 0x55))
            #expect(foundOled)
            #expect(!foundMissing)

            let txBytes: [UInt8] = [0x00, 0xAF]
            var rxBytes = [UInt8](repeating: 0, count: 2)
            try txBytes.withUnsafeBufferPointer { txBuf in
                try rxBytes.withUnsafeMutableBufferPointer { rxBuf in
                    var rxSpan = MutableByteSpan(MutableSpan(_unsafeElements: rxBuf))
                    try bus.writeRead(
                        address: oled,
                        tx: ByteSpan(Span(_unsafeElements: txBuf)),
                        rx: &rxSpan
                    )
                }
            }
            #expect(rxBytes == [0xDE, 0xAD])
            #expect(vbus.lastWritten[0x3C] == [0x00, 0xAF])

            var found = [UInt8](repeating: 0, count: 8)
            let count = found.withUnsafeMutableBufferPointer { buf in
                var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
                return bus.scan(into: &span)
            }
            #expect(count == 2)
            #expect(Array(found.prefix(2)) == [0x3C, 0x76])
        }
    }

    @Test("ADC.Channel readRaw and readMillivolts on ADC.VirtualADC")
    func adcVirtualOperations() throws {
        let vadc = ADC.VirtualADC()
        vadc.set(channel: 0, raw: 2048, millivolts: 1650)

        try vadc.withInstalled {
            let ch = try ADC.Channel(unit: 0, channel: 0, attenuation: .db12)
            #expect(try ch.readRaw() == 2048)
            #expect(try ch.readMillivolts() == 1650)
        }
    }
}
