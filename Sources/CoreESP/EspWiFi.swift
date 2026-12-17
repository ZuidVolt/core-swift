#if Net
    // Sources/CoreESP/EspWiFi.swift
    //
    // Zero-allocation, stack-first Wi-Fi station API for ESP32-C6 over EspPlatform.Hooks.
    // Uses InlineString<32> (IEEE 802.11 max SSID) and InlineString<64> (WPA2/WPA3 max passphrase)
    // so credentials and status never touch the heap.

    public import Core

    public enum EspWiFi {
        public enum Error: Swift.Error, Sendable, Equatable {
            case invalidCredentials
            case platformFailure(Int32)
        }

        /// Stack-allocated Wi-Fi credentials (zero heap).
        public struct Credentials: Sendable, Equatable {
            public var ssid: InlineString<32>
            public var password: InlineString<64>

            public init(ssid: InlineString<32>, password: InlineString<64>) {
                self.ssid = ssid
                self.password = password
            }
        }

        /// Current Wi-Fi station connection state.
        public enum Status: Sendable, BitwiseCopyable, Equatable {
            case disconnected
            case connecting
            case connected(ip: Net.IP, rssi: Int8)
        }

        /// Initializes the ESP32-C6 Wi-Fi subsystem (`esp_netif` + `esp_wifi_init`).
        public static func initialize() throws(Error) {
            let hooks = EspPlatform.current
            let rc = hooks.wifiInit(hooks.context)
            if rc != 0 {
                throw .platformFailure(rc)
            }
        }

        /// Connects to a Wi-Fi access point with zero-allocation `Credentials`.
        public static func connect(_ credentials: Credentials) throws(Error) {
            guard !credentials.ssid.isEmpty else { throw .invalidCredentials }
            let hooks = EspPlatform.current
            var rc: Int32 = -1
            credentials.ssid.asSpan().withUnsafeBytes { ssidRaw in
                credentials.password.asSpan().withUnsafeBytes { passRaw in
                    rc = hooks.wifiConnect(
                        hooks.context,
                        ssidRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        ssidRaw.count,
                        passRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        passRaw.count
                    )
                }
            }
            if rc != 0 {
                throw .platformFailure(rc)
            }
        }

        /// Disconnects from the current Wi-Fi access point.
        public static func disconnect() throws(Error) {
            let hooks = EspPlatform.current
            let rc = hooks.wifiDisconnect(hooks.context)
            if rc != 0 {
                throw .platformFailure(rc)
            }
        }

        /// Queries the current Wi-Fi connection status, assigned IPv4 address, and RSSI (dBm).
        public static func status() throws(Error) -> Status {
            let hooks = EspPlatform.current
            var ipv4: UInt32 = 0
            var rssi: Int8 = 0
            let rc = hooks.wifiStatus(hooks.context, &ipv4, &rssi)
            switch rc {
            case 0: return .disconnected
            case 1: return .connecting
            case 2: return .connected(ip: .v4(ipv4), rssi: rssi)
            default: throw .platformFailure(rc)
            }
        }
    }
#endif
