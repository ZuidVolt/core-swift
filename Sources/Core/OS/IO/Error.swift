// Sources/Core/OS/IO.Error.swift

extension IO {
    /// A typed, platform-neutral error representing an operating system I/O failure.
    ///
    /// Decoupled from platform-specific integer errno values to prevent cross-platform
    /// semantic collisions between Darwin and Linux (e.g., Linux EDEADLK vs Darwin EAGAIN).
    /// In typed throws (`throws(IO.Error)`), this compiles with zero heap allocation.
    public enum Error: Swift.Error, Sendable, Equatable, Hashable {
        case notFound
        case interrupted
        case ioFailure
        case invalidDescriptor
        case permissionDenied
        case alreadyExists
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

        /// Converts an operating system `errno` value to a typed `IO.Error` under the specified platform rules.
        public static func fromErrno(_ code: Int32, platform: IO.Platform = .current) -> Self {
            switch (code, platform) {
            case (35, .darwin), (11, .linux):
                return .wouldBlock
            case (54, .darwin), (104, .linux):
                return .connectionReset
            case (61, .darwin), (111, .linux):
                return .connectionRefused
            case (48, .darwin), (98, .linux):
                return .addressInUse
            case (60, .darwin), (110, .linux):
                return .timedOut
            case (57, .darwin), (107, .linux):
                return .notConnected
            case (66, .darwin), (39, .linux):
                return .directoryNotEmpty  // ENOTEMPTY
            default:
                switch code {
                case 2: return .notFound  // ENOENT
                case 4: return .interrupted  // EINTR
                case 5: return .ioFailure  // EIO
                case 9: return .invalidDescriptor  // EBADF
                case 13, 1: return .permissionDenied  // EACCES, EPERM
                case 16: return .busy  // EBUSY
                case 17: return .alreadyExists  // EEXIST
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
        }

        /// Reads the current active backend's error and converts to a typed `IO.Error`.
        @inlinable
        public static func fromErrno() -> Self {
            FS.File.backend.lastError()
        }
    }
}
