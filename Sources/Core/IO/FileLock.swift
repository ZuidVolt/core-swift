// Sources/Core/IO/FileLock.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// A move-only, non-escapable RAII guard holding an advisory file lock.
///
/// Conforms to `~Escapable`, statically guaranteeing at compile time that the lock
/// cannot outlive the borrowed `FileDescriptor` that created it.
/// Automatically releases the lock on `deinit` when the guard exits scope.
/// Also supports explicit `.unlock()` for fine-grained lifetime control.
public struct FileLock: ~Copyable, ~Escapable {
    @usableFromInline
    internal var fd: CInt

    @inlinable
    @_lifetime(borrow owner)
    internal init(_ owner: borrowing BorrowedFileDescriptor) {
        self.fd = owner.rawFd
    }

    @inlinable
    @_lifetime(borrow owner)
    internal init(_ owner: borrowing FileDescriptor) {
        self.fd = owner.rawFd
    }

    /// Whether this lock guard currently holds an active lock.
    @inlinable
    public var isLocked: Bool {
        fd >= 0
    }

    /// Explicitly unlocks the file descriptor ahead of scope exit.
    public mutating func unlock() throws(FileError) {
        guard fd >= 0 else { return }
        let currentFd = fd
        fd = -1
        let unlockOp: CInt = LockOperation.unlock.rawValue
        if FileDescriptor.backend.flock(currentFd, unlockOp) != 0 {
            throw FileError.fromErrno()
        }
    }

    deinit {
        if fd >= 0 {
            let unlockOp: CInt = LockOperation.unlock.rawValue
            _ = FileDescriptor.backend.flock(fd, unlockOp)
        }
    }
}
