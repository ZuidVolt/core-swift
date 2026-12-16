#if Process
    // Sources/Core/OS/Process/ThisProcess.swift

    #if !Embedded
        #if canImport(Darwin)
            import Darwin
        #elseif canImport(Glibc)
            import Glibc
        #elseif canImport(Musl)
            import Musl
        #endif

        /// Current-process identity and termination primitives (distinct from `Subprocess`,
        /// which manages child processes). Hosted-only.
        public enum ThisProcess {
            /// This process's POSIX process ID (`getpid(2)`).
            public static var id: Int32 {
                #if canImport(Darwin)
                    return Darwin.getpid()
                #elseif canImport(Glibc)
                    return Glibc.getpid()
                #elseif canImport(Musl)
                    return Musl.getpid()
                #else
                    return 0
                #endif
            }

            /// Terminates the current process with `code` via `exit(3)` (flushes stdio and runs
            /// `atexit` handlers). Never returns.
            public static func exit(_ code: Int32) -> Never {
                #if canImport(Darwin)
                    Darwin.exit(code)
                #elseif canImport(Glibc)
                    Glibc.exit(code)
                #elseif canImport(Musl)
                    Musl.exit(code)
                #else
                    fatalError("ThisProcess.exit requires a hosted libc")
                #endif
            }
        }
    #endif

#endif
