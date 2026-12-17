// Sources/CoreESP/EspEntropy.swift
//
// Bridges EspPlatform.Hooks.fillRandom (ESP32-C6 hardware TRNG via esp_fill_random)
// into Core's Entropy.Backend.

public import Core

public enum EspEntropy {
    /// Builds a Core `Entropy.Backend` backed by `EspPlatform.current.fillRandom`.
    public static func makeBackend() -> Entropy.Backend {
        Entropy.Backend(
            fill: { _, ptr, len in
                let hooks = EspPlatform.current
                return hooks.fillRandom(hooks.context, ptr, len)
            },
            context: nil
        )
    }

    /// Installs the ESP hardware RNG as `Entropy.Backend.defaultBackend`.
    public static func install() {
        Entropy.Backend.defaultBackend = makeBackend()
    }
}
