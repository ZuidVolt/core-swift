// Sources/CoreESP/Entropy.swift
//
// Bridges Platform.Hooks.fillRandom (ESP32-C6 hardware TRNG via esp_fill_random)
// into Core's Entropy.Backend.

public import Core

public enum Entropy {
    /// Builds a Core `Entropy.Backend` backed by `Platform.current.fillRandom`.
    public static func makeBackend() -> Core::Entropy.Backend {
        Core::Entropy.Backend(
            fill: { _, ptr, len in
                let hooks = Platform.current
                return hooks.fillRandom(hooks.context, ptr, len)
            },
            context: nil
        )
    }

    /// Installs the ESP hardware RNG as `Entropy.Backend.defaultBackend`.
    public static func install() {
        Core::Entropy.Backend.defaultBackend = makeBackend()
    }
}
