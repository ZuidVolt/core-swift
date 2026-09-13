// Sources/Core/IO/FileError.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A typed, platform-neutral error representing an operating system I/O failure.
///
/// Decoupled from platform-specific integer errno values to prevent cross-platform
/// semantic collisions between Darwin and Linux (e.g., Linux EDEADLK vs Darwin EAGAIN).
/// In typed throws (`throws(FileError)`), this compiles with zero heap allocation.
public enum FileError: Error, Sendable, Equatable, Hashable {
    case notFound
    case interrupted
    case ioFailure
    case invalidDescriptor
    case permissionDenied
    case alreadyExists
    case notADirectory
    case isDirectory
    case invalidArgument
    case tooManyOpenFiles
    case noSpace
    case illegalSeek
    case brokenPipe
    case wouldBlock
    case connectionReset
    case timedOut
    case other(Int32)

    /// Converts an operating system `errno` value to a typed `FileError` under the specified platform rules.
    public static func fromErrno(_ code: Int32, platform: IOPlatform = .current) -> Self {
        switch platform {
        case .darwin:
            switch code {
            case 2: return .notFound  // ENOENT
            case 4: return .interrupted  // EINTR
            case 5: return .ioFailure  // EIO
            case 9: return .invalidDescriptor  // EBADF
            case 13, 1: return .permissionDenied  // EACCES, EPERM
            case 17: return .alreadyExists  // EEXIST
            case 20: return .notADirectory  // ENOTDIR
            case 21: return .isDirectory  // EISDIR
            case 22: return .invalidArgument  // EINVAL
            case 24: return .tooManyOpenFiles  // EMFILE
            case 28: return .noSpace  // ENOSPC
            case 29: return .illegalSeek  // ESPIPE
            case 32: return .brokenPipe  // EPIPE
            case 35: return .wouldBlock  // EAGAIN / EWOULDBLOCK
            case 54: return .connectionReset  // ECONNRESET
            case 60: return .timedOut  // ETIMEDOUT
            default: return .other(code)
            }
        case .linux:
            switch code {
            case 2: return .notFound  // ENOENT
            case 4: return .interrupted  // EINTR
            case 5: return .ioFailure  // EIO
            case 9: return .invalidDescriptor  // EBADF
            case 13, 1: return .permissionDenied  // EACCES, EPERM
            case 17: return .alreadyExists  // EEXIST
            case 20: return .notADirectory  // ENOTDIR
            case 21: return .isDirectory  // EISDIR
            case 22: return .invalidArgument  // EINVAL
            case 24: return .tooManyOpenFiles  // EMFILE
            case 28: return .noSpace  // ENOSPC
            case 29: return .illegalSeek  // ESPIPE
            case 32: return .brokenPipe  // EPIPE
            case 11: return .wouldBlock  // EAGAIN / EWOULDBLOCK
            case 104: return .connectionReset  // ECONNRESET
            case 110: return .timedOut  // ETIMEDOUT
            default: return .other(code)
            }
        case .freestanding:
            switch code {
            case 2: return .notFound
            case 4: return .interrupted
            case 5: return .ioFailure
            case 9: return .invalidDescriptor
            case 13: return .permissionDenied
            case 17: return .alreadyExists
            case 20: return .notADirectory
            case 21: return .isDirectory
            case 22: return .invalidArgument
            case 24: return .tooManyOpenFiles
            case 28: return .noSpace
            case 29: return .illegalSeek
            case 32: return .brokenPipe
            default: return .other(code)
            }
        }
    }

    /// Reads the current active backend's error and converts to a typed `FileError`.
    @inlinable
    public static func fromErrno() -> Self {
        FileDescriptor.backend.lastError()
    }
}
