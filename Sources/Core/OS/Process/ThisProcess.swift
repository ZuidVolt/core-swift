#if Process
    // Sources/Core/OS/Process/ThisProcess.swift

    #if !Embedded
        import Synchronization

        #if canImport(Darwin)
            import Darwin
        #elseif canImport(Glibc)
            import Glibc
        #elseif canImport(Musl)
            import Musl
        #endif

        /// Current-process identity, liveness, signal-pipe, and termination primitives
        /// (distinct from `Subprocess`, which manages child processes). Hosted-only.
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

            /// Whether a process with `pid` currently exists (`kill(pid, 0)`).
            ///
            /// Routes through `IO.Backend.current.processKill` so it works identically
            /// on host POSIX kernels and in `VirtualIO` simulations. Returns `true` on
            /// `0` or `EPERM` (process exists under another UID), `false` on `ESRCH` or
            /// non-positive `pid`.
            public static func isProcessAlive(pid: Int32) -> Bool {
                guard pid > 0 else { return false }
                let backend = IO.Backend.current
                let rc = backend.processKill(pid, -1, 0, 0)
                if rc == 0 { return true }
                return backend.lastError() == .permissionDenied
            }

            /// Ignores `SIGPIPE` so writes to closed sockets/pipes return `EPIPE`
            /// instead of terminating the process. Standard daemon startup call.
            public static func ignoreBrokenPipe() {
                #if canImport(Darwin)
                    _ = Darwin.signal(SIGPIPE, SIG_IGN)
                #elseif canImport(Glibc)
                    _ = Glibc.signal(SIGPIPE, SIG_IGN)
                #elseif canImport(Musl)
                    _ = Musl.signal(SIGPIPE, SIG_IGN)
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

            /// Async-signal-safe self-pipe for graceful daemon shutdown (`SIGINT` / `SIGTERM`).
            ///
            /// Uses `IO.Pipe` (close-on-exec, non-blocking) so it works on macOS, Linux/Glibc,
            /// Linux/Musl, and `VirtualIO`. Call `installHandlers()` to hook `SIGINT`/`SIGTERM`,
            /// then poll or read `readDescriptor` in the daemon's event loop.
            public struct ShutdownSignalPipe: ~Copyable {
                private static let activeWriteFd = Atomic<Int32>(-1)

                private var pipe: IO.Pipe

                public init() throws(IO.Error) {
                    self.pipe = try IO.Pipe.make(nonBlocking: true)
                }

                /// Raw read-end file descriptor suitable for `IO.Reactor` or `poll`.
                public var readDescriptor: Int32 {
                    pipe.readEnd.rawFd
                }

                /// Installs async-signal-safe `SIGINT` and `SIGTERM` handlers that write
                /// the signal number as a single byte into this pipe.
                public func installHandlers() {
                    Self.activeWriteFd.store(pipe.writeEnd.rawFd, ordering: .releasing)
                    #if canImport(Darwin)
                        _ = Darwin.signal(SIGINT, coreSelfPipeSignalHandler)
                        _ = Darwin.signal(SIGTERM, coreSelfPipeSignalHandler)
                    #elseif canImport(Glibc)
                        _ = Glibc.signal(SIGINT, coreSelfPipeSignalHandler)
                        _ = Glibc.signal(SIGTERM, coreSelfPipeSignalHandler)
                    #elseif canImport(Musl)
                        _ = Musl.signal(SIGINT, coreSelfPipeSignalHandler)
                        _ = Musl.signal(SIGTERM, coreSelfPipeSignalHandler)
                    #endif
                }

                /// Manually injects a signal byte into the pipe (useful for deterministic
                /// tests and `VirtualIO` shutdown simulations without sending real OS signals).
                public func trigger(signal: Signal = .terminate) {
                    var byte = UInt8(truncatingIfNeeded: signal.rawValue)
                    _ = withUnsafeBytes(of: &byte) { raw in
                        IO.Backend.current.write(pipe.writeEnd.rawFd, raw.baseAddress, 1)
                    }
                }

                /// Drains the next pending signal number from the pipe, or returns `nil`
                /// if no signal has been delivered yet.
                public func drainSignal() -> Signal? {
                    var byte: UInt8 = 0
                    let n = withUnsafeMutableBytes(of: &byte) { raw in
                        IO.Backend.current.read(pipe.readEnd.rawFd, raw.baseAddress, 1)
                    }
                    guard n == 1 else { return nil }
                    return Signal(rawValue: Int32(byte))
                }

                deinit {
                    let fd = pipe.writeEnd.rawFd
                    _ = Self.activeWriteFd.compareExchange(
                        expected: fd,
                        desired: -1,
                        ordering: .acquiringAndReleasing
                    )
                }

                internal static func handleAsyncSignal(_ sig: Int32) {
                    let fd = activeWriteFd.load(ordering: .acquiring)
                    guard fd >= 0 else { return }
                    var byte = UInt8(truncatingIfNeeded: sig)
                    #if canImport(Darwin)
                        _ = Darwin.write(fd, &byte, 1)
                    #elseif canImport(Glibc)
                        _ = Glibc.write(fd, &byte, 1)
                    #elseif canImport(Musl)
                        _ = Musl.write(fd, &byte, 1)
                    #endif
                }
            }
        }

        private func coreSelfPipeSignalHandler(_ sig: Int32) {
            ThisProcess.ShutdownSignalPipe.handleAsyncSignal(sig)
        }
    #endif

#endif
