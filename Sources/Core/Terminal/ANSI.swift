#if Terminal
    // Sources/Core/Terminal/ANSI.swift — terminal escape-code constants.
    //
    // Pure data, zero procedures (mirrors Odin `core:terminal/ansi`). Two kinds
    // of constant live here:
    // * Fragments (`csi`, `sgr`, color/attribute parameters): composed at the
    //   use site as `csi + fgRed + sgr`, Odin-style.
    // * Complete sequences (`el`, `hideCursor`, ...): always used whole, so they
    //   ship whole. Emitting a fragment alone is a bug; emitting a complete
    //   sequence piecemeal is pointless — the split follows use, not size.

    /// Terminal control namespace: escape codes, width measurement, and the
    /// progress-bar layer. Verbs live here; the only nouns are the small
    /// `Progress` state struct and the `ANSI` constant table.
    public enum Terminal {}

    extension Terminal {
        /// ANSI escape-code constants. Fragments compose as `csi + <params> +
        /// sgr`; complete sequences (`el`, cursor visibility) are ready to emit.
        public enum ANSI {
            // Delimiters.
            public static let esc = "\u{1B}"
            public static let csi = "\u{1B}["
            public static let osc = "\u{1B}]"
            public static let st = "\u{1B}\\"
            public static let sgr = "m"

            // SGR attribute parameters.
            public static let reset = "0"
            public static let bold = "1"
            public static let faint = "2"
            public static let italic = "3"
            public static let underline = "4"
            public static let noBoldFaint = "22"
            public static let noUnderline = "24"

            // SGR foreground colors (30-37, bright 90-97).
            public static let fgBlack = "30"
            public static let fgRed = "31"
            public static let fgGreen = "32"
            public static let fgYellow = "33"
            public static let fgBlue = "34"
            public static let fgMagenta = "35"
            public static let fgCyan = "36"
            public static let fgWhite = "37"
            public static let fgDefault = "39"
            public static let fgBrightBlack = "90"
            public static let fgBrightRed = "91"
            public static let fgBrightGreen = "92"
            public static let fgBrightYellow = "93"
            public static let fgBrightBlue = "94"
            public static let fgBrightMagenta = "95"
            public static let fgBrightCyan = "96"
            public static let fgBrightWhite = "97"

            // SGR background colors (40-47, bright 100-107).
            public static let bgBlack = "40"
            public static let bgRed = "41"
            public static let bgGreen = "42"
            public static let bgYellow = "43"
            public static let bgBlue = "44"
            public static let bgMagenta = "45"
            public static let bgCyan = "46"
            public static let bgWhite = "47"
            public static let bgDefault = "49"
            public static let bgBrightBlack = "100"
            public static let bgBrightRed = "101"
            public static let bgBrightGreen = "102"
            public static let bgBrightYellow = "103"
            public static let bgBrightBlue = "104"
            public static let bgBrightMagenta = "105"
            public static let bgBrightCyan = "106"
            public static let bgBrightWhite = "107"

            // Complete sequences.
            public static let eraseLine = "\u{1B}[K"  // EL: clear to end of line
            public static let eraseLineAll = "\u{1B}[2K"  // EL 2: clear whole line
            public static let hideCursor = "\u{1B}[?25l"
            public static let showCursor = "\u{1B}[?25h"
        }
    }

#endif
