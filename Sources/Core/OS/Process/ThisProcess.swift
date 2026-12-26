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

            /// This process's parent POSIX process ID (`getppid(2)`).
            public static var parentId: Int32 {
                #if canImport(Darwin)
                    return Darwin.getppid()
                #elseif canImport(Glibc)
                    return Glibc.getppid()
                #elseif canImport(Musl)
                    return Musl.getppid()
                #else
                    return 0
                #endif
            }

            /// Real user ID (`getuid(2)`).
            public static var uid: UInt32 {
                #if canImport(Darwin)
                    return UInt32(Darwin.getuid())
                #elseif canImport(Glibc)
                    return UInt32(Glibc.getuid())
                #elseif canImport(Musl)
                    return UInt32(Musl.getuid())
                #else
                    return 0
                #endif
            }

            /// Effective user ID (`geteuid(2)`).
            public static var effectiveUid: UInt32 {
                #if canImport(Darwin)
                    return UInt32(Darwin.geteuid())
                #elseif canImport(Glibc)
                    return UInt32(Glibc.geteuid())
                #elseif canImport(Musl)
                    return UInt32(Musl.geteuid())
                #else
                    return 0
                #endif
            }

            /// Real group ID (`getgid(2)`).
            public static var gid: UInt32 {
                #if canImport(Darwin)
                    return UInt32(Darwin.getgid())
                #elseif canImport(Glibc)
                    return UInt32(Glibc.getgid())
                #elseif canImport(Musl)
                    return UInt32(Musl.getgid())
                #else
                    return 0
                #endif
            }

            /// Effective group ID (`getegid(2)`).
            public static var effectiveGid: UInt32 {
                #if canImport(Darwin)
                    return UInt32(Darwin.getegid())
                #elseif canImport(Glibc)
                    return UInt32(Glibc.getegid())
                #elseif canImport(Musl)
                    return UInt32(Musl.getegid())
                #else
                    return 0
                #endif
            }

            /// Sets the process file-creation mode mask (`umask(2)`) and returns the previous mask.
            @discardableResult
            public static func setUmask(_ mask: UInt32) -> UInt32 {
                #if canImport(Darwin)
                    return UInt32(Darwin.umask(mode_t(mask)))
                #elseif canImport(Glibc)
                    return UInt32(Glibc.umask(mode_t(mask)))
                #elseif canImport(Musl)
                    return UInt32(Musl.umask(mode_t(mask)))
                #else
                    return 0
                #endif
            }

            #if FS
                /// Sets the process file-creation mode mask (`umask(2)`) and returns the previous mask.
                @discardableResult
                public static func setUmask(_ mask: FS.Permissions) -> FS.Permissions {
                    FS.Permissions(rawValue: setUmask(mask.rawValue))
                }
            #endif

            /// POSIX process resource categories for `getResourceLimit` / `setResourceLimit`.
            public enum Resource: Sendable, BitwiseCopyable, Equatable, Hashable {
                /// Maximum number of open file descriptors (`RLIMIT_NOFILE`).
                case openFiles
                /// Maximum core dump file size in bytes (`RLIMIT_CORE`).
                case coreDumpBytes
                /// Maximum virtual address space in bytes (`RLIMIT_AS`).
                case addressSpaceBytes
                /// Maximum size of files the process may create (`RLIMIT_FSIZE`).
                case fileSizeBytes
                /// Maximum process stack size in bytes (`RLIMIT_STACK`).
                case stackBytes
                /// Maximum CPU time in seconds (`RLIMIT_CPU`).
                case cpuSeconds
            }

            /// Soft and hard limits for a POSIX process resource (`struct rlimit`).
            ///
            /// `nil` represents `RLIM_INFINITY` (unlimited).
            public struct ResourceLimit: Sendable, BitwiseCopyable, Equatable, Hashable {
                public var soft: UInt64?
                public var hard: UInt64?

                public init(soft: UInt64?, hard: UInt64?) {
                    self.soft = soft
                    self.hard = hard
                }
            }

            /// Queries the current soft and hard limits for `resource` (`getrlimit(2)`).
            public static func getResourceLimit(_ resource: Resource) throws(IO.Error) -> ResourceLimit {
                #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
                    var lim = rlimit(rlim_cur: 0, rlim_max: 0)
                    let rc: Int32
                    #if canImport(Darwin)
                        rc = Darwin.getrlimit(posixResource(resource), &lim)
                    #elseif canImport(Glibc)
                        rc = Glibc.getrlimit(posixResource(resource), &lim)
                    #elseif canImport(Musl)
                        rc = Musl.getrlimit(posixResource(resource), &lim)
                    #endif
                    if rc != 0 {
                        throw IO.Backend.current.lastError()
                    }
                    return ResourceLimit(
                        soft: lim.rlim_cur == rlimInfinity ? nil : UInt64(lim.rlim_cur),
                        hard: lim.rlim_max == rlimInfinity ? nil : UInt64(lim.rlim_max)
                    )
                #else
                    throw .notSupported
                #endif
            }

            /// Updates the soft and hard limits for `resource` (`setrlimit(2)`).
            public static func setResourceLimit(
                _ resource: Resource,
                to limit: ResourceLimit
            ) throws(IO.Error) {
                #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
                    var lim = rlimit(
                        rlim_cur: limit.soft.map { rlim_t($0) } ?? rlimInfinity,
                        rlim_max: limit.hard.map { rlim_t($0) } ?? rlimInfinity
                    )
                    let rc: Int32
                    #if canImport(Darwin)
                        rc = Darwin.setrlimit(posixResource(resource), &lim)
                    #elseif canImport(Glibc)
                        rc = Glibc.setrlimit(posixResource(resource), &lim)
                    #elseif canImport(Musl)
                        rc = Musl.setrlimit(posixResource(resource), &lim)
                    #endif
                    if rc != 0 {
                        throw IO.Backend.current.lastError()
                    }
                #else
                    throw .notSupported
                #endif
            }

            #if canImport(Darwin)
                // Darwin's RLIM_INFINITY macro (`(((__uint64_t)1 << 63) - 1)`) is not imported by Swift.
                private static var rlimInfinity: rlim_t { (rlim_t(1) << 63) - 1 }
            #elseif canImport(Glibc) || canImport(Musl)
                private static var rlimInfinity: rlim_t { ~rlim_t(0) }
            #endif

            #if canImport(Darwin) || canImport(Musl)
                private static func posixResource(_ resource: Resource) -> Int32 {
                    switch resource {
                    case .openFiles: return RLIMIT_NOFILE
                    case .coreDumpBytes: return RLIMIT_CORE
                    case .addressSpaceBytes: return RLIMIT_AS
                    case .fileSizeBytes: return RLIMIT_FSIZE
                    case .stackBytes: return RLIMIT_STACK
                    case .cpuSeconds: return RLIMIT_CPU
                    }
                }
            #elseif canImport(Glibc)
                private static func posixResource(_ resource: Resource) -> __rlimit_resource_t {
                    switch resource {
                    case .openFiles: return __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
                    case .coreDumpBytes: return __rlimit_resource_t(RLIMIT_CORE.rawValue)
                    case .addressSpaceBytes: return __rlimit_resource_t(RLIMIT_AS.rawValue)
                    case .fileSizeBytes: return __rlimit_resource_t(RLIMIT_FSIZE.rawValue)
                    case .stackBytes: return __rlimit_resource_t(RLIMIT_STACK.rawValue)
                    case .cpuSeconds: return __rlimit_resource_t(RLIMIT_CPU.rawValue)
                    }
                }
            #endif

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
