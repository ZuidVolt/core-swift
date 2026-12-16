#if Terminal
    // Sources/Core/Terminal/Query.swift — terminal dimension and kind queries.
    //
    // `terminalWidth` prefers the COLUMNS override (piped output on wide
    // terminals, CI, deterministic tests), then asks the backend (ioctl on the
    // host leg), then falls back. `isTerminal` reports whether a descriptor
    // refers to a terminal, for the emit-or-log decision. Both go through the
    // `IO.Backend` hooks so virtual legs can answer deterministically; see
    // `VirtualIO.terminalColumns` / `MockBackend.onIsTerminal`.

    extension Terminal {
        /// Width of the terminal in columns. COLUMNS wins when set to a positive
        /// integer (override for pipes, CI, tests); otherwise the backend is
        /// asked (ioctl on host, returning 0 when there is no tty); otherwise
        /// `defaultColumns`.
        public static func terminalWidth(defaultColumns: Int = 80) -> Int {
            if let cols = getenvValue("COLUMNS"), let n = Int(cols), n > 0 {
                return n
            }
            let w = Int(IO.Backend.current.terminalWidth())
            if w > 0 {
                return w
            }
            return defaultColumns
        }

        /// Whether `fd` refers to a terminal (as opposed to a pipe or file).
        /// Route progress-bar ANSI through this: emit escape codes only when
        /// true, plain lines otherwise.
        public static func isTerminal(_ fd: Int32 = 1) -> Bool {
            IO.Backend.current.isTerminal(fd) != 0
        }
    }

#endif
