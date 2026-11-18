// Tests/Core/Terminal/VirtualTerminal.swift — minimal terminal grid for tests.
//
// Test double, not an emulator: parses exactly what `Terminal.emitBar`
// emits (\r to restart the line, EL `ESC[K` to clear it, `\n` to commit it,
// SGR `ESC[...m` dropped). Anything else (cursor moves, alternate screen,
// OSC) is out of scope until a widget needs it — extend both together.
// Rows are kept as decoded strings; input is always valid UTF-8 from our
// own composer, with lossy decode as the backstop.
struct VirtualTerminal {
    private(set) var rows: [String] = []
    private var pending: [UInt8] = []
    private var esc = false
    private var csi = false

    mutating func feed(_ bytes: [UInt8]) {
        for b in bytes { step(b) }
    }

    mutating func feed(_ text: String) {
        feed(Array(text.utf8))
    }

    /// Committed rows plus the in-progress line, if any.
    var snapshot: [String] {
        rows + (pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)])
    }

    var visibleText: String { snapshot.joined(separator: "\n") }

    private mutating func step(_ b: UInt8) {
        if csi {
            // CSI ... <letter>: act on EL (K), drop everything else (SGR m).
            if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) {
                if b == UInt8(ascii: "K") { pending.removeAll(keepingCapacity: true) }
                csi = false
                esc = false
            }
            return
        }
        if esc {
            esc = false
            if b == UInt8(ascii: "[") { csi = true }
            return
        }
        switch b {
        case 0x1B: esc = true
        case UInt8(ascii: "\r"): pending.removeAll(keepingCapacity: true)
        case UInt8(ascii: "\n"):
            rows.append(String(decoding: pending, as: UTF8.self))
            pending.removeAll(keepingCapacity: true)
        default: pending.append(b)
        }
    }
}
