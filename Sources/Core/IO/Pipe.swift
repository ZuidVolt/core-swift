// Sources/Core/IO/Pipe.swift

/// A move-only pair of connected descriptors for unidirectional communication.
///
/// Models an operating system pipe where data written to `writeEnd` can be read from `readEnd`.
@frozen
public struct Pipe: ~Copyable {
    public var readEnd: FileDescriptor
    public var writeEnd: FileDescriptor

    @inlinable
    public init(read: consuming FileDescriptor, write: consuming FileDescriptor) {
        self.readEnd = read
        self.writeEnd = write
    }

    /// Creates a new operating system pipe.
    ///
    /// Always configures both ends with `O_CLOEXEC` to prevent descriptor leaks across child process spawns.
    /// If `nonBlocking` is true, also applies `O_NONBLOCK` for event loop / reactor integration.
    public static func make(nonBlocking: Bool = false) throws(FileError) -> Self {
        let flags: CInt = 1 | (nonBlocking ? 2 : 0)
        var readFd: CInt = -1
        var writeFd: CInt = -1
        let err: FileError? = withUnsafeTemporaryAllocation(of: CInt.self, capacity: 2) { fds in
            fds[0] = -1
            fds[1] = -1
            if FileDescriptor.backend.pipe(fds.baseAddress, flags) != 0 {
                return FileError.fromErrno()
            }
            readFd = fds[0]
            writeFd = fds[1]
            return nil
        }
        if let err {
            throw err
        }
        return Self(read: FileDescriptor(raw: readFd), write: FileDescriptor(raw: writeFd))
    }
}
