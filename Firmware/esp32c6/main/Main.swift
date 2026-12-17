// Firmware/esp32c6/main/Main.swift
//
// Seeed Studio XIAO ESP32-C6 bring-up firmware built on Core + CoreESP.
// Uses CoreESP.initializeHardware() (zero manual @_extern boilerplate),
// verifies Core cryptography + hardware TRNG UUIDs (+ EspWiFi & lwIP under -D Net),
// and blinks the onboard user LED (GPIO15).

import Core
import CoreESP

#if Net
@_extern(c, "core_esp_net_socket")
func coreEspNetSocket(_ domain: Int32, _ type: Int32, _ proto: Int32) -> Int32
#endif

private func consolePuts(_ s: StaticString) {
    _ = IO.Backend.current.write(1, s.utf8Start, s.utf8CodeUnitCount)
}

@_cdecl("core_esp_firmware_main")
public func coreEspFirmwareMain() {
    #if Net
    CoreESP.initializeHardwareWithNet()
    #else
    CoreESP.initializeHardware()
    #endif

    consolePuts("\n=== CoreESP XIAO ESP32-C6 Bring-Up ===\n")

    // Verify Ascon-Hash256 + SHA-256 + hardware TRNG UUID.v4
    let ascon = AsconHash256.hash(ByteSpan())
    let sha = SHA256.hash(ByteSpan())
    if UInt32(truncatingIfNeeded: ascon.w0) == 0x85e5_3b0b
        && UInt32(truncatingIfNeeded: sha.w0) == 0x42c4_b0e3
    {
        consolePuts("PASS: AsconHash256 + SHA256 KATs\n")
    } else {
        consolePuts("FAIL: Hash KAT mismatch\n")
    }

    do {
        let u1 = try UUID.v4()
        let u2 = try UUID.v4()
        if u1 != u2 {
            consolePuts("PASS: Hardware TRNG UUID.v4\n")
        }
    } catch {
        consolePuts("FAIL: Hardware TRNG error\n")
    }

    #if Net
    do {
        try EspWiFi.initialize()
        let st = try EspWiFi.status()
        if st == .disconnected {
            consolePuts("PASS: EspWiFi radio init (Wi-Fi 6 STA ready)\n")
        } else {
            consolePuts("FAIL: EspWiFi unexpected state\n")
        }
    } catch {
        consolePuts("FAIL: EspWiFi init error\n")
    }

    let udpFd = coreEspNetSocket(2, 2, 0) // AF_INET=2, SOCK_DGRAM=2
    if udpFd >= 0 {
        consolePuts("PASS: lwIP UDP socket created\n")
    } else {
        consolePuts("FAIL: lwIP UDP socket failed\n")
    }
    #endif

    // Configure onboard ceramic antenna + user LED (GPIO15)
    let led = CoreESP.XiaoESP32C6.userLED
    do {
        try CoreESP.XiaoESP32C6.selectAntenna(.internalCeramic)
        try led.configure(direction: .output, pull: .none)
    } catch {
        consolePuts("FAIL: GPIO init\n")
    }

    consolePuts("Blinking XIAO ESP32-C6 user LED (GPIO15)...\n")
    while true {
        do {
            try led.setLow()   // active-low: ON
            EspClock.sleep(.milliseconds(500))
            try led.setHigh()  // active-low: OFF
            EspClock.sleep(.milliseconds(500))
        } catch {
            EspClock.sleep(.seconds(1))
        }
    }
}
