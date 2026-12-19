// Sources/Core/OS/IO.Error.swift

extension IO {
    /// The C-library and socket ABI a backend actually speaks.
    ///
    /// `IO.Platform` names the operating system, but four wire-level details
    /// come from the C library and network stack bundled with it, and they do
    /// not vary together:
    ///
    /// - `sockaddr` header layout (BSD length byte vs POSIX 16-bit family),
    /// - `errno` numbering (Darwin, Linux, picolibc/newlib, ...),
    /// - address-family numbers (`AF_INET6` is 30 on Darwin, 10 elsewhere),
    /// - socket-option numbers (`SOL_SOCKET`, `SO_ERROR`, `IP_TTL`, ...).
    ///
    /// ESP32 firmware is the motivating case: picolibc errno numbers plus lwIP
    /// sockets (BSD `sockaddr` layout, `AF_INET6` = 10, BSD option numbers with
    /// `IP_TTL` = 2) on a target where neither Darwin nor Linux is present.
    /// Backends select one of these with ``IO/Backend/socketABI``; `nil` there
    /// derives the ABI from ``IO/Backend/platform``, preserving the historical
    /// one-dimensional behavior.
    public enum SocketABI: Sendable, BitwiseCopyable, Equatable, Hashable {
        /// Darwin libc and BSD sockets.
        case darwin
        /// Linux glibc/musl and POSIX sockets.
        case linux
        /// Unknown freestanding C library: generic errno table, POSIX
        /// `sockaddr` layout, and Linux-shaped socket options (the historical
        /// behavior when neither Darwin nor Glibc is imported).
        case freestanding
        /// picolibc/newlib errno numbering and lwIP sockets: BSD `sockaddr`
        /// layout, `AF_INET6` = 10, BSD option numbers, `IP_TTL` = 2.
        case lwip

        /// `sockaddr` header style.
        @usableFromInline
        internal enum SockAddrLayout: Sendable, Equatable {
            /// `sa_len` byte, then `sa_family` byte (Darwin, lwIP).
            case bsd
            /// 16-bit `sa_family` at offset 0 (Linux, historical freestanding).
            case posix
        }

        @usableFromInline
        internal var sockAddrLayout: SockAddrLayout {
            switch self {
            case .darwin, .lwip: return .bsd
            case .linux, .freestanding: return .posix
            }
        }

        /// `AF_INET6` number for this stack.
        @usableFromInline
        internal var ipv6Family: Int32 {
            switch self {
            case .darwin: return 30
            case .linux, .freestanding, .lwip: return 10
            }
        }

        /// Usable `sun_path` bytes.
        @usableFromInline
        internal var unixPathLimit: Int {
            switch self {
            case .darwin, .lwip: return 103
            case .linux, .freestanding: return 107
            }
        }

        /// Full `sockaddr_un` size.
        @usableFromInline
        internal var unixSockAddrLimit: Int {
            switch self {
            case .darwin, .lwip: return 106
            case .linux, .freestanding: return 110
            }
        }

        // MARK: - errno numbering

        /// `true` when `code` means an asynchronous connect is still in
        /// progress: `EINPROGRESS`, `EALREADY`, or `EAGAIN`.
        internal func isConnectInProgress(_ code: Int32) -> Bool {
            switch self {
            case .darwin: return code == 35 || code == 36 || code == 37
            case .linux: return code == 11 || code == 114 || code == 115
            case .lwip: return code == 11 || code == 119 || code == 120
            case .freestanding: return false
            }
        }

        /// `true` when `code` means the socket is already connected (`EISCONN`).
        internal func isAlreadyConnected(_ code: Int32) -> Bool {
            switch self {
            case .darwin: return code == 56
            case .linux: return code == 106
            case .lwip: return code == 127
            case .freestanding: return false
            }
        }

        // MARK: - Socket option numbers

        internal var solSocket: Int32 {
            switch self {
            case .darwin: return 0xFFFF
            case .linux, .freestanding: return 1
            case .lwip: return 0xFFF
            }
        }

        internal var soError: Int32 {
            switch self {
            case .darwin, .lwip: return 0x1007
            case .linux, .freestanding: return 4
            }
        }

        internal var soReuseAddr: Int32 {
            switch self {
            case .darwin, .lwip: return 0x0004
            case .linux, .freestanding: return 2
            }
        }

        internal var soReusePort: Int32 {
            switch self {
            case .darwin, .lwip: return 0x0200
            case .linux, .freestanding: return 15
            }
        }

        internal var soBroadcast: Int32 {
            switch self {
            case .darwin, .lwip: return 0x0020
            case .linux, .freestanding: return 6
            }
        }

        internal var ipTTL: Int32 {
            switch self {
            case .darwin: return 4
            case .linux, .freestanding, .lwip: return 2
            }
        }

        internal var soSendBuf: Int32 {
            switch self {
            case .darwin, .lwip: return 0x1001
            case .linux, .freestanding: return 7
            }
        }

        internal var soRecvBuf: Int32 {
            switch self {
            case .darwin, .lwip: return 0x1002
            case .linux, .freestanding: return 8
            }
        }

        /// `SO_NOSIGPIPE` exists only on Darwin; lwIP has no per-fd equivalent.
        internal var supportsNoSigPipe: Bool {
            self == .darwin
        }
    }
}

extension IO.Platform {
    /// The socket ABI historically implied by this platform name.
    internal var socketABI: IO.SocketABI {
        switch self {
        case .darwin: return .darwin
        case .linux: return .linux
        case .freestanding: return .freestanding
        }
    }
}

extension IO {
    /// A typed, platform-neutral error representing an operating system I/O failure.
    ///
    /// Decoupled from platform-specific integer errno values to prevent cross-platform
    /// semantic collisions between Darwin and Linux (e.g., Linux EDEADLK vs Darwin EAGAIN).
    /// In typed throws (`throws(IO.Error)`), this compiles with zero heap allocation.
    public enum Error: Swift.Error, Sendable, Equatable, Hashable, CustomStringConvertible {
        case notFound
        case interrupted
        case ioFailure
        case invalidDescriptor
        case permissionDenied
        case alreadyExists
        case crossDevice
        case notADirectory
        case isDirectory
        case directoryNotEmpty
        case invalidArgument
        case tooManyOpenFiles
        case noSpace
        case illegalSeek
        case brokenPipe
        case unexpectedEOF
        case wouldBlock
        case connectionReset
        case connectionRefused
        case addressInUse
        case timedOut
        case busy
        case notConnected
        case other(Int32)

        /// Deterministic, locale-independent, thread-safe description.
        public var description: String {
            switch self {
            case .notFound: return "No such file or directory"
            case .interrupted: return "Interrupted system call"
            case .ioFailure: return "Input/output error"
            case .invalidDescriptor: return "Bad file descriptor"
            case .permissionDenied: return "Permission denied"
            case .alreadyExists: return "File exists"
            case .crossDevice: return "Cross-device link"
            case .notADirectory: return "Not a directory"
            case .isDirectory: return "Is a directory"
            case .directoryNotEmpty: return "Directory not empty"
            case .invalidArgument: return "Invalid argument"
            case .tooManyOpenFiles: return "Too many open files"
            case .noSpace: return "No space left on device"
            case .illegalSeek: return "Illegal seek"
            case .brokenPipe: return "Broken pipe"
            case .unexpectedEOF: return "Unexpected end of file"
            case .wouldBlock: return "Resource temporarily unavailable"
            case .connectionReset: return "Connection reset by peer"
            case .connectionRefused: return "Connection refused"
            case .addressInUse: return "Address already in use"
            case .timedOut: return "Operation timed out"
            case .busy: return "Resource busy"
            case .notConnected: return "Socket is not connected"
            #if Embedded
                case .other: return "I/O error"
            #else
                case .other(let code): return "I/O error (\(code))"
            #endif
            }
        }

        /// Converts an operating system `errno` value to a typed `IO.Error` under the specified platform rules.
        public static func fromErrno(_ code: Int32, platform: IO.Platform = .current) -> Self {
            fromErrno(code, abi: platform.socketABI)
        }

        /// Converts an operating system `errno` value to a typed `IO.Error` under the
        /// numbering rules of `abi`'s C library.
        ///
        /// The numbers are the C library's: the same integer means different things
        /// on Darwin, Linux, and picolibc (e.g. 104 is `ECONNRESET` on Linux and
        /// picolibc but `EBADSLT` on Darwin; `ENOTEMPTY` is 66, 39, and 90).
        public static func fromErrno(_ code: Int32, abi: IO.SocketABI) -> Self {
            switch abi {
            case .darwin:
                switch code {
                case 35: return .wouldBlock
                case 54: return .connectionReset
                case 61: return .connectionRefused
                case 48: return .addressInUse
                case 60: return .timedOut
                case 57: return .notConnected
                case 66: return .directoryNotEmpty
                default: break
                }
            case .linux:
                switch code {
                case 11: return .wouldBlock
                case 104: return .connectionReset
                case 111: return .connectionRefused
                case 98: return .addressInUse
                case 110: return .timedOut
                case 107: return .notConnected
                case 39: return .directoryNotEmpty
                default: break
                }
            case .lwip:
                // picolibc/newlib numbering, as shipped in the ESP-IDF RISC-V toolchain.
                switch code {
                case 11: return .wouldBlock  // EAGAIN / EWOULDBLOCK
                case 119, 120: return .wouldBlock  // EINPROGRESS, EALREADY
                case 104: return .connectionReset
                case 111: return .connectionRefused
                case 112: return .addressInUse
                case 116: return .timedOut
                case 128: return .notConnected
                case 90: return .directoryNotEmpty  // ENOTEMPTY
                default: break
                }
            case .freestanding:
                // Unknown libc: only the classic low POSIX numbers below.
                break
            }

            switch code {
            case 2: return .notFound  // ENOENT
            case 4: return .interrupted  // EINTR
            case 5: return .ioFailure  // EIO
            case 9: return .invalidDescriptor  // EBADF
            case 13, 1: return .permissionDenied  // EACCES, EPERM
            case 16: return .busy  // EBUSY
            case 17: return .alreadyExists  // EEXIST
            case 18: return .crossDevice  // EXDEV
            case 20: return .notADirectory  // ENOTDIR
            case 21: return .isDirectory  // EISDIR
            case 22: return .invalidArgument  // EINVAL
            case 24: return .tooManyOpenFiles  // EMFILE
            case 28: return .noSpace  // ENOSPC
            case 29: return .illegalSeek  // ESPIPE
            case 32: return .brokenPipe  // EPIPE
            default: return .other(code)
            }
        }

        /// Reads the current active backend's error and converts to a typed `IO.Error`.
        @inlinable
        public static func fromErrno() -> Self {
            IO.Backend.current.lastError()
        }
    }
}
